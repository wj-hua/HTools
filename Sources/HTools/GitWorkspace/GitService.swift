import Foundation

enum GitServiceError: LocalizedError {
    case gitNotFound
    case commandFailed(String)

    var errorDescription: String? {
        switch self {
        case .gitNotFound:
            return "未在本机找到 git 命令，请先安装 Xcode Command Line Tools 或 Homebrew git。"
        case .commandFailed(let detail):
            return detail.isEmpty ? "Git 命令执行失败。" : detail
        }
    }
}

/// 封装多仓场景所需的非交互式 Git CLI 调用，无第三方依赖。
enum GitService {
    private static let networkTimeout: Duration = .seconds(120)
    private static let localTimeout: Duration = .seconds(20)
    private static let maxDiffBytes = 512 * 1024

    private static let ignoredDirectoryNames: Set<String> = [
        ".git", "node_modules", ".build", "build", "Pods",
        "DerivedData", "dist", "target", ".gradle", "vendor",
        ".venv", "venv", "__pycache__", ".idea", ".vscode"
    ]

    private static var nonInteractiveEnvironment: [String: String] {
        var env: [String: String] = [
            "GIT_TERMINAL_PROMPT": "0"
        ]
        if ProcessInfo.processInfo.environment["GIT_SSH_COMMAND"] == nil {
            env["GIT_SSH_COMMAND"] = "ssh -o BatchMode=yes"
        }
        return env
    }

    // MARK: - 仓库发现

    /// 扫描根目录下的 Git 仓库（支持深度 1～2 层；若根目录本身就是仓库则直接返回根目录）。
    static func discoverRepos(in rootPath: String) async -> [GitRepo] {
        let rootURL = URL(fileURLWithPath: rootPath).standardizedFileURL
        let repoURLs = await Task.detached(priority: .userInitiated) {
            scanGitRepositories(rootURL: rootURL, maxDepth: 2)
        }.value

        guard !repoURLs.isEmpty else { return [] }

        return await withTaskGroup(of: GitRepo.self) { group in
            for repoURL in repoURLs {
                group.addTask {
                    let path = repoURL.path
                    let relative = relativePath(of: repoURL, from: rootURL)
                    let platform = detectPlatform(at: repoURL)
                    let status = (try? await fetchStatus(repoPath: path)) ?? .empty
                    return GitRepo(
                        name: repoURL.lastPathComponent,
                        path: path,
                        relativePath: relative,
                        platform: platform,
                        status: status
                    )
                }
            }

            var collected: [GitRepo] = []
            for await repo in group {
                collected.append(repo)
            }
            return collected.sorted {
                $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
        }
    }

    private static func scanGitRepositories(rootURL: URL, maxDepth: Int) -> [URL] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: rootURL.path) else { return [] }

        var results: [URL] = []

        func walk(_ dir: URL, depth: Int) {
            if hasGitMarker(in: dir) {
                results.append(dir)
                return
            }
            guard depth < maxDepth else { return }

            guard let entries = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for entry in entries {
                let name = entry.lastPathComponent
                if ignoredDirectoryNames.contains(name) { continue }
                guard let values = try? entry.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                      values.isDirectory == true,
                      values.isSymbolicLink != true else {
                    continue
                }
                walk(entry, depth: depth + 1)
            }
        }

        walk(rootURL, depth: 0)
        return results
    }

    private static func hasGitMarker(in directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path)
    }

    private static func relativePath(of url: URL, from root: URL) -> String {
        let rootPrefix = root.path.hasSuffix("/") ? root.path : root.path + "/"
        if url.path.hasPrefix(rootPrefix) {
            return String(url.path.dropFirst(rootPrefix.count))
        }
        return url.lastPathComponent
    }

    private static func detectPlatform(at repoURL: URL) -> GitPlatformKind {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: repoURL.path) else {
            return .generic
        }
        let nameSet = Set(entries)

        if nameSet.contains("oh-package.json5") || nameSet.contains("build-profile.json5") {
            return .harmony
        }
        if nameSet.contains("build.gradle") || nameSet.contains("build.gradle.kts") || nameSet.contains("gradlew") {
            return .android
        }
        if entries.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") })
            || nameSet.contains("Podfile") {
            return .ios
        }
        // 部分 iOS 仓库把 .xcodeproj 放在一级子目录中（如 ios/App/）。
        for entry in entries where !entry.hasPrefix(".") && !ignoredDirectoryNames.contains(entry) {
            let subURL = repoURL.appendingPathComponent(entry)
            if let subEntries = try? fm.contentsOfDirectory(atPath: subURL.path),
               subEntries.contains(where: { $0.hasSuffix(".xcodeproj") || $0.hasSuffix(".xcworkspace") }) {
                return .ios
            }
        }
        if nameSet.contains("package.json") {
            return .web
        }
        if nameSet.contains("Package.swift") {
            return .swift
        }
        if repoURL.lastPathComponent.lowercased().contains("ios") {
            return .ios
        }
        return .generic
    }

    // MARK: - 状态查询

    static func fetchStatus(repoPath: String) async throws -> GitRepoStatus {
        async let statusOutput = runGit(
            repoPath: repoPath,
            arguments: ["status", "--porcelain=v2", "--branch"],
            timeout: localTimeout
        )
        async let shallowOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["rev-parse", "--is-shallow-repository"],
            timeout: localTimeout
        )
        async let fetchRefspecsOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["config", "--get-all", "remote.origin.fetch"],
            timeout: localTimeout
        )
        async let lastCommitOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["log", "-n", "1", "--pretty=format:%h%x1f%ar%x1f%s"],
            timeout: localTimeout
        )

        let rawStatus = try await statusOutput
        var status = parsePorcelainV2Status(rawStatus)

        if let shallow = await shallowOutput {
            status.isShallow = shallow.trimmingCharacters(in: .whitespacesAndNewlines) == "true"
        }

        if let refspecs = await fetchRefspecsOutput {
            let lines = refspecs
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            if !lines.isEmpty && !lines.contains(where: { $0.contains("*") }) {
                status.isSingleBranch = true
            }
        }

        if let lastCommit = await lastCommitOutput {
            let parts = lastCommit
                .trimmingCharacters(in: .newlines)
                .components(separatedBy: "\u{1f}")
            if parts.count >= 3 {
                status.lastCommitHash = parts[0]
                status.lastCommitRelativeTime = parts[1]
                status.lastCommitSummary = parts[2]
            }
        }

        return status
    }

    private static func parsePorcelainV2Status(_ raw: String) -> GitRepoStatus {
        var status = GitRepoStatus.empty
        var oid: String?

        for line in raw.components(separatedBy: .newlines) {
            if line.hasPrefix("# branch.oid ") {
                oid = String(line.dropFirst("# branch.oid ".count))
            } else if line.hasPrefix("# branch.head ") {
                let head = String(line.dropFirst("# branch.head ".count))
                if head == "(detached)" {
                    status.isDetachedHead = true
                    status.branch = oid.map { String($0.prefix(7)) } ?? "HEAD"
                } else {
                    status.isDetachedHead = false
                    status.branch = head
                }
            } else if line.hasPrefix("# branch.upstream ") {
                status.upstream = String(line.dropFirst("# branch.upstream ".count))
            } else if line.hasPrefix("# branch.ab ") {
                let rest = String(line.dropFirst("# branch.ab ".count))
                let parts = rest.split(separator: " ")
                if parts.count >= 2 {
                    status.ahead = Int(parts[0].replacingOccurrences(of: "+", with: "")) ?? 0
                    status.behind = abs(Int(parts[1]) ?? 0)
                }
            } else if line.hasPrefix("1 ") || line.hasPrefix("2 ") {
                let fields = line.split(separator: " ", maxSplits: 3)
                if fields.count >= 2, fields[1].count == 2 {
                    let xy = Array(fields[1])
                    if xy[0] != "." { status.stagedCount += 1 }
                    if xy[1] != "." { status.modifiedCount += 1 }
                }
            } else if line.hasPrefix("u ") {
                status.hasConflicts = true
                status.modifiedCount += 1
            } else if line.hasPrefix("? ") {
                status.untrackedCount += 1
            }
        }

        return status
    }

    // MARK: - 分支查询与切换

    static func listBranches(
        repoPath: String,
        discoverRemoteHeads: Bool = false
    ) async throws -> (local: [GitBranch], remote: [GitBranch]) {
        let format = "%(HEAD)%x1f%(refname)%x1f%(refname:short)%x1f%(committerdate:relative)"
        let raw = try await runGit(
            repoPath: repoPath,
            arguments: ["for-each-ref", "--sort=-committerdate", "--format=\(format)", "refs/heads", "refs/remotes"],
            timeout: localTimeout
        )

        var local: [GitBranch] = []
        var remote: [GitBranch] = []
        var knownRemoteShortNames = Set<String>()

        for line in raw.components(separatedBy: .newlines) where !line.isEmpty {
            let parts = line.components(separatedBy: "\u{1f}")
            guard parts.count >= 4 else { continue }
            let isCurrent = parts[0] == "*"
            let fullRef = parts[1]
            let shortRef = parts[2]
            let dateRel = parts[3].isEmpty ? nil : parts[3]

            if fullRef.hasPrefix("refs/heads/") {
                local.append(GitBranch(
                    id: "local:\(shortRef)",
                    name: shortRef,
                    shortName: shortRef,
                    remoteName: nil,
                    isCurrent: isCurrent,
                    isRemoteOnlyFromLsRemote: false,
                    commitDateRelative: dateRel
                ))
            } else if fullRef.hasPrefix("refs/remotes/") {
                if shortRef.hasSuffix("/HEAD") || fullRef.hasSuffix("/HEAD") { continue }
                let comps = shortRef.split(separator: "/", maxSplits: 1)
                guard comps.count == 2 else { continue }
                let remoteName = String(comps[0])
                let branchShort = String(comps[1])
                knownRemoteShortNames.insert("\(remoteName)/\(branchShort)")
                remote.append(GitBranch(
                    id: "remote:\(shortRef)",
                    name: shortRef,
                    shortName: branchShort,
                    remoteName: remoteName,
                    isCurrent: false,
                    isRemoteOnlyFromLsRemote: false,
                    commitDateRelative: dateRel
                ))
            }
        }

        if discoverRemoteHeads {
            let lsRaw = try await runGit(
                repoPath: repoPath,
                arguments: ["ls-remote", "--heads", "origin"],
                timeout: networkTimeout
            )
            var discovered: [GitBranch] = []
            for line in lsRaw.components(separatedBy: .newlines) where !line.isEmpty {
                let cols = line.split(separator: "\t")
                guard cols.count >= 2 else { continue }
                let ref = String(cols[1])
                guard ref.hasPrefix("refs/heads/") else { continue }
                let branchShort = String(ref.dropFirst("refs/heads/".count))
                let key = "origin/\(branchShort)"
                if knownRemoteShortNames.contains(key) { continue }
                knownRemoteShortNames.insert(key)
                discovered.append(GitBranch(
                    id: "lsremote:\(key)",
                    name: key,
                    shortName: branchShort,
                    remoteName: "origin",
                    isCurrent: false,
                    isRemoteOnlyFromLsRemote: true,
                    commitDateRelative: nil
                ))
            }
            discovered.sort { $0.shortName.localizedCaseInsensitiveCompare($1.shortName) == .orderedAscending }
            remote.append(contentsOf: discovered)
        }

        return (local, remote)
    }

    static func switchBranch(
        repoPath: String,
        branch: GitBranch,
        stashBeforeSwitch: Bool
    ) async throws {
        if stashBeforeSwitch {
            _ = try await runGit(
                repoPath: repoPath,
                arguments: ["stash", "push", "-u", "-m", "HTools: 切换分支前自动暂存"],
                timeout: localTimeout
            )
        }

        if !branch.isRemote {
            _ = try await runGit(
                repoPath: repoPath,
                arguments: ["switch", branch.name],
                timeout: localTimeout
            )
            return
        }

        let remoteName = branch.remoteName ?? "origin"
        if branch.isRemoteOnlyFromLsRemote {
            // 单分支浅克隆仓库按需拉取目标远端分支
            _ = try await runGit(
                repoPath: repoPath,
                arguments: [
                    "fetch",
                    remoteName,
                    "refs/heads/\(branch.shortName):refs/remotes/\(remoteName)/\(branch.shortName)"
                ],
                timeout: networkTimeout
            )
        }

        let localExists = await refExists(repoPath: repoPath, ref: "refs/heads/\(branch.shortName)")
        if localExists {
            _ = try await runGit(
                repoPath: repoPath,
                arguments: ["switch", branch.shortName],
                timeout: localTimeout
            )
        } else {
            _ = try await runGit(
                repoPath: repoPath,
                arguments: ["switch", "-c", branch.shortName, "--track", "\(remoteName)/\(branch.shortName)"],
                timeout: localTimeout
            )
        }
    }

    private static func refExists(repoPath: String, ref: String) async -> Bool {
        guard let gitURL = ToolLocator.git() else { return false }
        let result = await CommandRunner.run(
            executable: gitURL,
            arguments: ["-C", repoPath, "show-ref", "--verify", "--quiet", ref],
            environment: nonInteractiveEnvironment,
            timeout: localTimeout
        )
        return result.status == 0
    }

    // MARK: - Fetch / Pull / 浅克隆处理

    @discardableResult
    static func fetch(repoPath: String) async throws -> String {
        try await runGit(
            repoPath: repoPath,
            arguments: ["fetch", "--prune"],
            timeout: networkTimeout
        )
    }

    @discardableResult
    static func pull(repoPath: String, strategy: GitPullStrategy) async throws -> String {
        try await runGit(
            repoPath: repoPath,
            arguments: strategy.gitArguments,
            timeout: networkTimeout
        )
    }

    static func deepenShallow(repoPath: String, depth: Int = 50) async throws {
        _ = try await runGit(
            repoPath: repoPath,
            arguments: ["fetch", "--deepen=\(depth)"],
            timeout: networkTimeout
        )
    }

    static func expandSingleBranch(repoPath: String) async throws {
        _ = try await runGit(
            repoPath: repoPath,
            arguments: ["remote", "set-branches", "origin", "*"],
            timeout: localTimeout
        )
        _ = try await runGit(
            repoPath: repoPath,
            arguments: ["fetch", "--prune"],
            timeout: networkTimeout
        )
    }

    // MARK: - 提交记录与详情

    static func listCommits(
        repoPath: String,
        branch: String?,
        limit: Int = 50,
        skip: Int = 0,
        search: String? = nil
    ) async throws -> (commits: [GitCommit], hasMore: Bool) {
        let fetchCount = limit + 1
        var args = [
            "log",
            "-n", "\(fetchCount)",
            "--skip=\(skip)",
            "--pretty=format:%H%x1f%h%x1f%an%x1f%ar%x1f%ci%x1f%D%x1f%s%x1e"
        ]
        if let search, !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let trimmed = search.trimmingCharacters(in: .whitespacesAndNewlines)
            args.append("--regexp-ignore-case")
            args.append("--grep=\(trimmed)")
        }
        if let branch, !branch.isEmpty {
            args.append(branch)
        }

        let raw = try await runGit(repoPath: repoPath, arguments: args, timeout: localTimeout)
        let records = raw.components(separatedBy: "\u{1e}")
        var commits: [GitCommit] = []
        commits.reserveCapacity(limit)

        for record in records {
            let trimmed = record.trimmingCharacters(in: .newlines)
            if trimmed.isEmpty { continue }
            let fields = trimmed.components(separatedBy: "\u{1f}")
            guard fields.count >= 7 else { continue }
            let decorations = fields[5]
                .split(separator: ",")
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            commits.append(GitCommit(
                hash: fields[0],
                shortHash: fields[1],
                author: fields[2],
                relativeDate: fields[3],
                isoDate: fields[4],
                subject: fields[6],
                decorations: decorations
            ))
        }

        let hasMore = commits.count > limit
        if hasMore {
            commits.removeLast(commits.count - limit)
        }
        return (commits, hasMore)
    }

    static func commitDetail(repoPath: String, commit: GitCommit) async throws -> GitCommitDetail {
        async let bodyOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["show", "--no-patch", "--pretty=format:%b", commit.hash],
            timeout: localTimeout
        )
        async let nameStatusOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["show", "--format=", "--name-status", "-M", commit.hash],
            timeout: localTimeout
        )
        async let numstatOutput = try? runGit(
            repoPath: repoPath,
            arguments: ["show", "--format=", "--numstat", "-M", commit.hash],
            timeout: localTimeout
        )
        async let patchOutput = try? runGitRawData(
            repoPath: repoPath,
            arguments: ["show", "--format=", "--patch", "--no-color", commit.hash],
            timeout: localTimeout
        )

        let body = (await bodyOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let files = parseChangedFiles(
            nameStatus: await nameStatusOutput ?? "",
            numstat: await numstatOutput ?? ""
        )

        let rawDiffData = await patchOutput ?? Data()
        let isTruncated = rawDiffData.count > maxDiffBytes
        let displayData = isTruncated ? rawDiffData.prefix(maxDiffBytes) : rawDiffData
        var diffText = String(decoding: displayData, as: UTF8.self)
            .trimmingCharacters(in: .newlines)
        if isTruncated {
            diffText += "\n\n...（Diff 超过 512 KB，已截断；可在终端或 IDE 中查看完整变更）"
        }

        return GitCommitDetail(
            commit: commit,
            body: body,
            files: files,
            diff: diffText,
            isDiffTruncated: isTruncated
        )
    }

    private static func parseChangedFiles(nameStatus: String, numstat: String) -> [GitCommitFileChange] {
        var statsByPath: [String: (Int?, Int?)] = [:]
        for line in numstat.components(separatedBy: .newlines) where !line.isEmpty {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 3 else { continue }
            let additions = Int(cols[0])
            let deletions = Int(cols[1])
            let path = cols.dropFirst(2).joined(separator: "\t")
            statsByPath[path] = (additions, deletions)
        }

        var files: [GitCommitFileChange] = []
        for line in nameStatus.components(separatedBy: .newlines) where !line.isEmpty {
            let cols = line.split(separator: "\t", omittingEmptySubsequences: false)
            guard cols.count >= 2 else { continue }
            let status = String(cols[0])
            let path: String
            let statKey: String
            if cols.count >= 3 && (status.hasPrefix("R") || status.hasPrefix("C")) {
                path = "\(cols[1]) → \(cols[2])"
                statKey = String(cols[2])
            } else {
                path = String(cols[1])
                statKey = path
            }
            let counts = statsByPath[statKey] ?? statsByPath[path]
            files.append(GitCommitFileChange(
                status: status,
                path: path,
                additions: counts?.0,
                deletions: counts?.1
            ))
        }
        return files
    }

    // MARK: - 底层执行

    private static func runGit(
        repoPath: String,
        arguments: [String],
        timeout: Duration
    ) async throws -> String {
        let data = try await runGitRawData(repoPath: repoPath, arguments: arguments, timeout: timeout)
        return String(decoding: data, as: UTF8.self)
    }

    private static func runGitRawData(
        repoPath: String,
        arguments: [String],
        timeout: Duration
    ) async throws -> Data {
        guard let gitURL = ToolLocator.git() else {
            throw GitServiceError.gitNotFound
        }
        let fullArgs = ["-C", repoPath, "-c", "core.quotepath=false"] + arguments
        let result = await CommandRunner.run(
            executable: gitURL,
            arguments: fullArgs,
            environment: nonInteractiveEnvironment,
            timeout: timeout
        )
        guard result.status == 0 else {
            let message = result.stderrText.isEmpty ? result.stdoutText : result.stderrText
            throw GitServiceError.commandFailed(message)
        }
        return result.stdout
    }
}
