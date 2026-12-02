import AppKit
import Combine
import Foundation

@MainActor
final class GitWorkspaceStore: ObservableObject {
    private struct PersistedConfig: Codable {
        var workspaces: [GitWorkspaceRoot]
        var selectedWorkspaceID: UUID?
    }

    private static let pullStrategyKey = "gitWorkspace.pullStrategy"
    private static let commitPageSize = 50
    private static let maxBatchConcurrency = 4

    @Published private(set) var workspaces: [GitWorkspaceRoot] = []
    @Published var selectedWorkspaceID: UUID?
    @Published private(set) var repos: [GitRepo] = []
    @Published var selectedRepoID: String?
    @Published private(set) var isScanning = false
    @Published private(set) var isBatchRunning = false
    @Published private(set) var batchProgressText: String?
    @Published private(set) var repoStates: [String: RepoOperationState] = [:]

    @Published var pullStrategy: GitPullStrategy {
        didSet {
            UserDefaults.standard.set(pullStrategy.rawValue, forKey: Self.pullStrategyKey)
        }
    }

    // 分支缓存
    @Published private(set) var branchesByRepo: [String: (local: [GitBranch], remote: [GitBranch])] = [:]
    @Published private(set) var loadingBranchesRepoID: String?
    @Published private(set) var discoveringRemoteBranchesRepoID: String?

    // 当前选中仓库的提交记录与详情
    @Published private(set) var commits: [GitCommit] = []
    @Published private(set) var isLoadingCommits = false
    @Published private(set) var hasMoreCommits = false
    @Published var selectedCommitID: String?
    @Published private(set) var commitDetail: GitCommitDetail?
    @Published private(set) var isLoadingCommitDetail = false
    /// 为 nil 表示当前 HEAD 分支，否则查看指定分支/引用的提交记录。
    @Published var logBranchRef: String?
    @Published var commitSearchQuery = ""

    // 反馈状态（状态 / 完成 / 确认 / 错误）
    @Published var toastMessage: String?
    @Published var errorMessage: String?
    @Published var pendingBranchSwitch: PendingBranchSwitch?

    private var scanTask: Task<Void, Never>?
    private var commitsTask: Task<Void, Never>?
    private var detailTask: Task<Void, Never>?
    private var hasLoadedOnce = false

    private static var configURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/HTools/git-workspaces.json")
    }

    init() {
        let savedStrategy = UserDefaults.standard.string(forKey: Self.pullStrategyKey)
            .flatMap(GitPullStrategy.init(rawValue:)) ?? .defaultConfig
        self.pullStrategy = savedStrategy
        loadConfig()
    }

    var selectedWorkspace: GitWorkspaceRoot? {
        guard let selectedWorkspaceID else { return workspaces.first }
        return workspaces.first { $0.id == selectedWorkspaceID } ?? workspaces.first
    }

    var selectedRepo: GitRepo? {
        guard let selectedRepoID else { return nil }
        return repos.first { $0.id == selectedRepoID }
    }

    var selectedCommit: GitCommit? {
        guard let selectedCommitID else { return nil }
        return commits.first { $0.id == selectedCommitID }
    }

    var totalBehindCount: Int {
        repos.reduce(0) { $0 + $1.status.behind }
    }

    var totalModifiedRepoCount: Int {
        repos.filter { !$0.status.isCleanTracked }.count
    }

    // MARK: - 生命周期与工作区管理

    func loadIfNeeded() {
        guard !hasLoadedOnce else { return }
        hasLoadedOnce = true
        if selectedWorkspace != nil {
            refreshWorkspace()
        }
    }

    func addWorkspace(url: URL) {
        let standardized = url.standardizedFileURL.path
        if let existing = workspaces.first(where: { $0.path == standardized }) {
            selectWorkspace(existing.id)
            return
        }
        let workspace = GitWorkspaceRoot(path: standardized)
        workspaces.append(workspace)
        selectedWorkspaceID = workspace.id
        saveConfig()
        refreshWorkspace()
    }

    func removeWorkspace(_ workspace: GitWorkspaceRoot) {
        workspaces.removeAll { $0.id == workspace.id }
        if selectedWorkspaceID == workspace.id {
            selectedWorkspaceID = workspaces.first?.id
        }
        saveConfig()
        if selectedWorkspace != nil {
            refreshWorkspace()
        } else {
            clearWorkspaceState()
        }
    }

    func selectWorkspace(_ id: UUID) {
        guard selectedWorkspaceID != id else { return }
        selectedWorkspaceID = id
        saveConfig()
        clearWorkspaceState()
        refreshWorkspace()
    }

    private func clearWorkspaceState() {
        scanTask?.cancel()
        commitsTask?.cancel()
        detailTask?.cancel()
        repos = []
        selectedRepoID = nil
        repoStates = [:]
        branchesByRepo = [:]
        commits = []
        selectedCommitID = nil
        commitDetail = nil
        logBranchRef = nil
        commitSearchQuery = ""
    }

    func refreshWorkspace() {
        guard let workspace = selectedWorkspace else {
            clearWorkspaceState()
            return
        }
        scanTask?.cancel()
        isScanning = true
        let previousRepoID = selectedRepoID

        scanTask = Task {
            let discovered = await GitService.discoverRepos(in: workspace.path)
            guard !Task.isCancelled else { return }
            self.repos = discovered
            self.isScanning = false

            if let previousRepoID, discovered.contains(where: { $0.id == previousRepoID }) {
                self.selectedRepoID = previousRepoID
            } else {
                self.selectedRepoID = discovered.first?.id
                self.logBranchRef = nil
                self.commitSearchQuery = ""
            }

            if let repo = self.selectedRepo {
                self.loadCommits(for: repo, reset: true)
                self.loadBranches(for: repo, discoverRemoteHeads: false)
            } else {
                self.commits = []
                self.selectedCommitID = nil
                self.commitDetail = nil
            }
        }
    }

    func selectRepo(_ repo: GitRepo) {
        guard selectedRepoID != repo.id else { return }
        selectedRepoID = repo.id
        logBranchRef = nil
        commitSearchQuery = ""
        selectedCommitID = nil
        commitDetail = nil
        loadCommits(for: repo, reset: true)
        loadBranches(for: repo, discoverRemoteHeads: false)
    }

    func clearRepoError(for repoID: String) {
        if case .error = repoStates[repoID] {
            repoStates[repoID] = .idle
        }
    }

    // MARK: - 批量 Fetch / Pull

    func fetchAll() {
        guard !repos.isEmpty, !isBatchRunning else { return }
        let targets = repos
        isBatchRunning = true
        batchProgressText = "正在全部 Fetch (0/\(targets.count))…"

        Task {
            var succeeded = 0
            var failed = 0
            var completed = 0

            await withTaskGroup(of: (String, Result<GitRepoStatus, Error>).self) { group in
                var iterator = targets.makeIterator()
                for _ in 0..<min(Self.maxBatchConcurrency, targets.count) {
                    if let repo = iterator.next() {
                        self.repoStates[repo.id] = .fetching
                        group.addTask {
                            do {
                                _ = try await GitService.fetch(repoPath: repo.path)
                                let status = try await GitService.fetchStatus(repoPath: repo.path)
                                return (repo.id, .success(status))
                            } catch {
                                return (repo.id, .failure(error))
                            }
                        }
                    }
                }

                for await (repoID, result) in group {
                    completed += 1
                    switch result {
                    case .success(let status):
                        succeeded += 1
                        self.updateRepoStatus(repoID: repoID, status: status)
                        self.repoStates[repoID] = .idle
                    case .failure(let error):
                        failed += 1
                        self.repoStates[repoID] = .error(error.localizedDescription)
                    }
                    self.batchProgressText = "正在全部 Fetch (\(completed)/\(targets.count))…"

                    if let nextRepo = iterator.next() {
                        self.repoStates[nextRepo.id] = .fetching
                        group.addTask {
                            do {
                                _ = try await GitService.fetch(repoPath: nextRepo.path)
                                let status = try await GitService.fetchStatus(repoPath: nextRepo.path)
                                return (nextRepo.id, .success(status))
                            } catch {
                                return (nextRepo.id, .failure(error))
                            }
                        }
                    }
                }
            }

            self.isBatchRunning = false
            self.batchProgressText = nil
            if let current = self.selectedRepo {
                self.loadBranches(for: current, discoverRemoteHeads: false)
                self.loadCommits(for: current, reset: true)
            }
            if failed == 0 {
                self.toastMessage = "已 Fetch 全部 \(succeeded) 个仓库"
            } else {
                self.toastMessage = "Fetch 完成：\(succeeded) 成功，\(failed) 失败"
            }
        }
    }

    func pullAll() {
        guard !repos.isEmpty, !isBatchRunning else { return }
        let targets = repos
        let strategy = pullStrategy
        isBatchRunning = true
        batchProgressText = "正在全部 Pull (0/\(targets.count))…"

        Task {
            var succeeded = 0
            var failed = 0
            var completed = 0

            await withTaskGroup(of: (String, Result<GitRepoStatus, Error>).self) { group in
                var iterator = targets.makeIterator()
                for _ in 0..<min(Self.maxBatchConcurrency, targets.count) {
                    if let repo = iterator.next() {
                        self.repoStates[repo.id] = .pulling
                        group.addTask {
                            do {
                                _ = try await GitService.pull(repoPath: repo.path, strategy: strategy)
                                let status = try await GitService.fetchStatus(repoPath: repo.path)
                                return (repo.id, .success(status))
                            } catch {
                                return (repo.id, .failure(error))
                            }
                        }
                    }
                }

                for await (repoID, result) in group {
                    completed += 1
                    switch result {
                    case .success(let status):
                        succeeded += 1
                        self.updateRepoStatus(repoID: repoID, status: status)
                        self.repoStates[repoID] = .idle
                    case .failure(let error):
                        failed += 1
                        self.repoStates[repoID] = .error(error.localizedDescription)
                    }
                    self.batchProgressText = "正在全部 Pull (\(completed)/\(targets.count))…"

                    if let nextRepo = iterator.next() {
                        self.repoStates[nextRepo.id] = .pulling
                        group.addTask {
                            do {
                                _ = try await GitService.pull(repoPath: nextRepo.path, strategy: strategy)
                                let status = try await GitService.fetchStatus(repoPath: nextRepo.path)
                                return (nextRepo.id, .success(status))
                            } catch {
                                return (nextRepo.id, .failure(error))
                            }
                        }
                    }
                }
            }

            self.isBatchRunning = false
            self.batchProgressText = nil
            if let current = self.selectedRepo {
                self.loadBranches(for: current, discoverRemoteHeads: false)
                self.loadCommits(for: current, reset: true)
            }
            if failed == 0 {
                self.toastMessage = "已 Pull 全部 \(succeeded) 个仓库"
            } else {
                self.toastMessage = "Pull 完成：\(succeeded) 成功，\(failed) 失败"
            }
        }
    }

    // MARK: - 单仓操作

    func fetchRepo(_ repo: GitRepo) {
        guard repoStates[repo.id]?.isBusy != true else { return }
        repoStates[repo.id] = .fetching
        Task {
            do {
                _ = try await GitService.fetch(repoPath: repo.path)
                let status = try await GitService.fetchStatus(repoPath: repo.path)
                self.updateRepoStatus(repoID: repo.id, status: status)
                self.repoStates[repo.id] = .idle
                if self.selectedRepoID == repo.id {
                    self.loadBranches(for: repo, discoverRemoteHeads: false)
                }
                self.toastMessage = "\(repo.name) Fetch 完成"
            } catch {
                self.repoStates[repo.id] = .error(error.localizedDescription)
                self.errorMessage = "\(repo.name) Fetch 失败：\n\(error.localizedDescription)"
            }
        }
    }

    func pullRepo(_ repo: GitRepo) {
        guard repoStates[repo.id]?.isBusy != true else { return }
        let strategy = pullStrategy
        repoStates[repo.id] = .pulling
        Task {
            do {
                let output = try await GitService.pull(repoPath: repo.path, strategy: strategy)
                let status = try await GitService.fetchStatus(repoPath: repo.path)
                self.updateRepoStatus(repoID: repo.id, status: status)
                self.repoStates[repo.id] = .idle
                if self.selectedRepoID == repo.id {
                    self.loadBranches(for: repo, discoverRemoteHeads: false)
                    self.loadCommits(for: repo, reset: true)
                }
                let alreadyUpToDate = output.localizedCaseInsensitiveContains("Already up to date")
                    || output.contains("已经是最新的")
                self.toastMessage = alreadyUpToDate ? "\(repo.name) 已是最新" : "\(repo.name) 拉取完成"
            } catch {
                self.repoStates[repo.id] = .error(error.localizedDescription)
                self.errorMessage = "\(repo.name) 拉取失败：\n\(error.localizedDescription)"
            }
        }
    }

    func deepenShallowRepo(_ repo: GitRepo) {
        guard repoStates[repo.id]?.isBusy != true else { return }
        repoStates[repo.id] = .deepening
        Task {
            do {
                try await GitService.deepenShallow(repoPath: repo.path, depth: 50)
                let status = try await GitService.fetchStatus(repoPath: repo.path)
                self.updateRepoStatus(repoID: repo.id, status: status)
                self.repoStates[repo.id] = .idle
                if self.selectedRepoID == repo.id {
                    self.loadCommits(for: repo, reset: true)
                }
                self.toastMessage = "\(repo.name) 已加载更早提交"
            } catch {
                self.repoStates[repo.id] = .error(error.localizedDescription)
                self.errorMessage = "\(repo.name) 加载更早提交失败：\n\(error.localizedDescription)"
            }
        }
    }

    func expandSingleBranchRepo(_ repo: GitRepo) {
        guard repoStates[repo.id]?.isBusy != true else { return }
        repoStates[repo.id] = .fetching
        Task {
            do {
                try await GitService.expandSingleBranch(repoPath: repo.path)
                let status = try await GitService.fetchStatus(repoPath: repo.path)
                self.updateRepoStatus(repoID: repo.id, status: status)
                self.repoStates[repo.id] = .idle
                self.loadBranches(for: repo, discoverRemoteHeads: false)
                self.toastMessage = "\(repo.name) 已展开跟踪全部分支"
            } catch {
                self.repoStates[repo.id] = .error(error.localizedDescription)
                self.errorMessage = "\(repo.name) 展开全部分支失败：\n\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 分支加载与切换

    func loadBranches(for repo: GitRepo, discoverRemoteHeads: Bool) {
        if discoverRemoteHeads {
            discoveringRemoteBranchesRepoID = repo.id
        } else {
            loadingBranchesRepoID = repo.id
        }

        Task {
            defer {
                if discoverRemoteHeads {
                    if self.discoveringRemoteBranchesRepoID == repo.id {
                        self.discoveringRemoteBranchesRepoID = nil
                    }
                } else {
                    if self.loadingBranchesRepoID == repo.id {
                        self.loadingBranchesRepoID = nil
                    }
                }
            }
            do {
                let branches = try await GitService.listBranches(
                    repoPath: repo.path,
                    discoverRemoteHeads: discoverRemoteHeads
                )
                self.branchesByRepo[repo.id] = branches
            } catch {
                if discoverRemoteHeads {
                    self.errorMessage = "获取 \(repo.name) 远端分支失败：\n\(error.localizedDescription)"
                }
            }
        }
    }

    func requestSwitchBranch(repo: GitRepo, to branch: GitBranch) {
        guard repoStates[repo.id]?.isBusy != true else { return }
        if !branch.isRemote && branch.isCurrent { return }
        if !repo.status.isCleanTracked {
            pendingBranchSwitch = PendingBranchSwitch(repo: repo, targetBranch: branch)
            return
        }
        performSwitchBranch(repo: repo, to: branch, stashBeforeSwitch: false)
    }

    func confirmPendingBranchSwitch(stash: Bool) {
        guard let pending = pendingBranchSwitch else { return }
        pendingBranchSwitch = nil
        performSwitchBranch(repo: pending.repo, to: pending.targetBranch, stashBeforeSwitch: stash)
    }

    private func performSwitchBranch(repo: GitRepo, to branch: GitBranch, stashBeforeSwitch: Bool) {
        repoStates[repo.id] = .switching(branch.shortName)
        Task {
            do {
                try await GitService.switchBranch(
                    repoPath: repo.path,
                    branch: branch,
                    stashBeforeSwitch: stashBeforeSwitch
                )
                let status = try await GitService.fetchStatus(repoPath: repo.path)
                self.updateRepoStatus(repoID: repo.id, status: status)
                self.repoStates[repo.id] = .idle
                self.loadBranches(for: repo, discoverRemoteHeads: false)
                if self.selectedRepoID == repo.id {
                    self.logBranchRef = nil
                    self.loadCommits(for: repo, reset: true)
                }
                self.toastMessage = stashBeforeSwitch
                    ? "\(repo.name) 已暂存并切到 \(branch.shortName)"
                    : "\(repo.name) 已切到 \(branch.shortName)"
            } catch {
                self.repoStates[repo.id] = .error(error.localizedDescription)
                self.errorMessage = "\(repo.name) 切换分支失败：\n\(error.localizedDescription)"
            }
        }
    }

    // MARK: - 提交记录与详情

    func loadCommits(for repo: GitRepo, reset: Bool) {
        commitsTask?.cancel()
        if reset {
            commits = []
            hasMoreCommits = false
            selectedCommitID = nil
            commitDetail = nil
        }
        isLoadingCommits = true

        let targetRepoID = repo.id
        let branchRef = logBranchRef
        let query = commitSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let skip = reset ? 0 : commits.count

        commitsTask = Task {
            do {
                let page = try await GitService.listCommits(
                    repoPath: repo.path,
                    branch: branchRef,
                    limit: Self.commitPageSize,
                    skip: skip,
                    search: query.isEmpty ? nil : query
                )
                guard !Task.isCancelled, self.selectedRepoID == targetRepoID else { return }
                if reset {
                    self.commits = page.commits
                } else {
                    let existingIDs = Set(self.commits.map(\.id))
                    let newItems = page.commits.filter { !existingIDs.contains($0.id) }
                    self.commits.append(contentsOf: newItems)
                }
                self.hasMoreCommits = page.hasMore
                self.isLoadingCommits = false
            } catch {
                guard !Task.isCancelled, self.selectedRepoID == targetRepoID else { return }
                self.isLoadingCommits = false
                if reset {
                    self.commits = []
                    self.hasMoreCommits = false
                }
            }
        }
    }

    func loadMoreCommits() {
        guard let repo = selectedRepo, !isLoadingCommits, hasMoreCommits else { return }
        loadCommits(for: repo, reset: false)
    }

    func selectCommit(_ commit: GitCommit) {
        guard let repo = selectedRepo else { return }
        if selectedCommitID == commit.id, commitDetail?.commit.id == commit.id {
            return
        }
        selectedCommitID = commit.id
        commitDetail = nil
        isLoadingCommitDetail = true
        detailTask?.cancel()

        let targetRepoID = repo.id
        let targetHash = commit.hash

        detailTask = Task {
            do {
                let detail = try await GitService.commitDetail(repoPath: repo.path, commit: commit)
                guard !Task.isCancelled,
                      self.selectedRepoID == targetRepoID,
                      self.selectedCommitID == targetHash else { return }
                self.commitDetail = detail
                self.isLoadingCommitDetail = false
            } catch {
                guard !Task.isCancelled, self.selectedCommitID == targetHash else { return }
                self.isLoadingCommitDetail = false
            }
        }
    }

    // MARK: - 外部应用打开

    func openInFinder(_ repo: GitRepo) {
        NSWorkspace.shared.open(URL(fileURLWithPath: repo.path))
    }

    func openInApp(_ app: GitExternalApp, repo: GitRepo) {
        let dirURL = URL(fileURLWithPath: repo.path)
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([dirURL], withApplicationAt: app.url, configuration: config)
    }

    func copyPath(_ repo: GitRepo) {
        if Pasteboard.copy(repo.path) {
            toastMessage = "已复制路径"
        }
    }

    func copyCommitHash(_ commit: GitCommit) {
        if Pasteboard.copy(commit.hash) {
            toastMessage = "已复制提交哈希 \(commit.shortHash)"
        }
    }

    // MARK: - 内部工具与持久化

    private func updateRepoStatus(repoID: String, status: GitRepoStatus) {
        guard let idx = repos.firstIndex(where: { $0.id == repoID }) else { return }
        repos[idx].status = status
    }

    private func loadConfig() {
        guard let data = try? Data(contentsOf: Self.configURL),
              let config = try? JSONDecoder().decode(PersistedConfig.self, from: data)
        else { return }
        workspaces = config.workspaces
        selectedWorkspaceID = config.selectedWorkspaceID ?? config.workspaces.first?.id
    }

    private func saveConfig() {
        let config = PersistedConfig(workspaces: workspaces, selectedWorkspaceID: selectedWorkspaceID)
        guard let data = try? JSONEncoder().encode(config) else { return }
        let dir = Self.configURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: Self.configURL, options: .atomic)
    }
}
