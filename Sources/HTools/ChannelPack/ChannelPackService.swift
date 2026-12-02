import Foundation

/// 负责多渠道工程发现、APK 签名/标签解析与并发重打包的无状态服务。
enum ChannelPackService {
    static let workspacePathKey = "HTools.channelPack.workspacePath"
    static let defaultChannels = ["huawei", "honor", "xiaomi", "oppo", "vivo", "yingyongbao", "xinhuamm"]
    private static let fingerprintCache = KeystoreFingerprintCache()

    /// 去掉原 APK 文件名（不含扩展名）中的 `.`，例如 `中国保山_1.0.3.apk` -> `中国保山_103`。
    static func sanitizedAPKBaseName(for apkURL: URL) -> String {
        apkURL.deletingPathExtension()
            .lastPathComponent
            .replacingOccurrences(of: ".", with: "")
    }

    /// 默认渠道包输出目录：`<APK 同级目录>/<去点文件名>_渠道包`。
    static func defaultOutputDirectory(for apkURL: URL) -> URL {
        apkURL.deletingLastPathComponent()
            .appending(path: "\(sanitizedAPKBaseName(for: apkURL))_渠道包", directoryHint: .isDirectory)
    }

    // MARK: - 工程目录发现与校验

    static func isValidWorkspace(_ url: URL) -> Bool {
        let axml = url.appending(path: "common/AXMLEditor3.jar").path
        return FileManager.default.fileExists(atPath: axml)
    }

    static func resolveWorkspaceURL(overridePath: String? = nil) -> URL? {
        let fm = FileManager.default
        if let overridePath, !overridePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let expanded = (overridePath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            if isValidWorkspace(url) { return url }
        }
        if let saved = UserDefaults.standard.string(forKey: workspacePathKey), !saved.isEmpty {
            let url = URL(fileURLWithPath: saved)
            if isValidWorkspace(url) { return url }
        }
        if let detected = autoDetectWorkspaceURL() {
            UserDefaults.standard.set(detected.path, forKey: workspacePathKey)
            return detected
        }
        _ = fm
        return nil
    }

    /// 尝试从「多仓 Git」已配置的根目录中自动发现包含 `module_multi_channel` 的工程目录。
    static func autoDetectWorkspaceURL() -> URL? {
        let fm = FileManager.default
        let gitConfigURL = fm.homeDirectoryForCurrentUser
            .appending(path: "Library/Application Support/HTools/git-workspaces.json")
        guard let data = try? Data(contentsOf: gitConfigURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let workspaces = json["workspaces"] as? [[String: Any]] else {
            return nil
        }

        for ws in workspaces {
            guard let rawPath = ws["path"] as? String else { continue }
            let rootURL = URL(fileURLWithPath: rawPath)
            let direct = rootURL.appending(path: "module_multi_channel")
            if isValidWorkspace(direct) { return direct }

            guard let children = try? fm.contentsOfDirectory(
                at: rootURL,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for child in children {
                let candidate = child.appending(path: "module_multi_channel")
                if isValidWorkspace(candidate) { return candidate }
            }
        }
        return nil
    }

    // MARK: - 读取签名预设 (param_*.properties)

    static func loadPresets(in workspaceURL: URL) throws -> [ChannelSigningPreset] {
        guard isValidWorkspace(workspaceURL) else {
            throw ChannelPackError.invalidWorkspace(workspaceURL.path)
        }
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(
            at: workspaceURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        let namedFiles = files
            .filter { url in
                let name = url.lastPathComponent
                return name.hasPrefix("param_") && name.hasSuffix(".properties")
            }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }

        let targetFiles: [URL]
        if !namedFiles.isEmpty {
            targetFiles = namedFiles
        } else {
            let fallback = workspaceURL.appending(path: "param.properties")
            targetFiles = fm.fileExists(atPath: fallback.path) ? [fallback] : []
        }

        return targetFiles.compactMap { parsePreset(fileURL: $0, workspaceURL: workspaceURL) }
    }

    private static func parsePreset(fileURL: URL, workspaceURL: URL) -> ChannelSigningPreset? {
        guard let content = try? String(contentsOf: fileURL, encoding: .utf8) else { return nil }
        let dict = parseJavaProperties(content)
        guard let rawKeystore = dict["keystore_path"], !rawKeystore.isEmpty,
              let keystorePassword = dict["keystore_pw"],
              let keyAlias = dict["key_alias"], !keyAlias.isEmpty,
              let keyPassword = dict["key_pw"] else {
            return nil
        }

        let keystoreURL: URL
        if rawKeystore.hasPrefix("/") {
            keystoreURL = URL(fileURLWithPath: rawKeystore)
        } else {
            keystoreURL = URL(fileURLWithPath: rawKeystore, relativeTo: workspaceURL).standardizedFileURL
        }

        let fileStem = fileURL.deletingPathExtension().lastPathComponent
        let displayName = fileStem.hasPrefix("param_")
            ? String(fileStem.dropFirst("param_".count))
            : fileStem

        let placeholder = (dict["channel_placeholder"]?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? "xinhuamm"
        let modifyTags = (dict["modify_tags"] ?? "UMENG_CHANNEL,GT_INSTALL_CHANNEL")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let channels = (dict["channels"] ?? defaultChannels.joined(separator: ","))
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let apkHint = dict["apk_path"]?.trimmingCharacters(in: .whitespacesAndNewlines)

        return ChannelSigningPreset(
            id: fileStem,
            name: displayName,
            fileURL: fileURL,
            keystoreURL: keystoreURL,
            keystorePassword: keystorePassword,
            keyAlias: keyAlias,
            keyPassword: keyPassword,
            channelPlaceholder: placeholder,
            modifyTags: modifyTags,
            defaultChannels: channels,
            sampleAPKHint: apkHint?.isEmpty == true ? nil : apkHint
        )
    }

    static func parseJavaProperties(_ text: String) -> [String: String] {
        var result: [String: String] = [:]
        let rawLines = text.components(separatedBy: .newlines)
        var logicalLines: [String] = []
        var buffer = ""
        for raw in rawLines {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if buffer.isEmpty {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.isEmpty || trimmed.hasPrefix("#") || trimmed.hasPrefix("!") {
                    continue
                }
            }
            if line.hasSuffix("\\") && !line.hasSuffix("\\\\") {
                buffer += String(line.dropLast())
            } else {
                buffer += line
                logicalLines.append(buffer)
                buffer = ""
            }
        }
        if !buffer.isEmpty { logicalLines.append(buffer) }

        for line in logicalLines {
            guard let eqIndex = line.firstIndex(of: "=") ?? line.firstIndex(of: ":") else { continue }
            let key = String(line[..<eqIndex]).trimmingCharacters(in: .whitespaces)
            let rawValue = String(line[line.index(after: eqIndex)...]).trimmingCharacters(in: .whitespaces)
            result[key] = decodeJavaEscapes(rawValue)
        }
        return result
    }

    private static func decodeJavaEscapes(_ text: String) -> String {
        var output = ""
        var i = text.startIndex
        while i < text.endIndex {
            let ch = text[i]
            if ch == "\\" {
                let next = text.index(after: i)
                guard next < text.endIndex else {
                    output.append(ch)
                    break
                }
                let esc = text[next]
                switch esc {
                case "u":
                    let hexStart = text.index(after: next)
                    if let hexEnd = text.index(hexStart, offsetBy: 4, limitedBy: text.endIndex),
                       let code = UInt32(text[hexStart..<hexEnd], radix: 16),
                       let scalar = UnicodeScalar(code) {
                        output.append(Character(scalar))
                        i = hexEnd
                        continue
                    }
                    output.append("\\u")
                    i = text.index(after: next)
                case "n":
                    output.append("\n")
                    i = text.index(after: next)
                case "r":
                    output.append("\r")
                    i = text.index(after: next)
                case "t":
                    output.append("\t")
                    i = text.index(after: next)
                default:
                    output.append(esc)
                    i = text.index(after: next)
                }
            } else {
                output.append(ch)
                i = text.index(after: i)
            }
        }
        return output
    }

    // MARK: - 解析 APK 元数据与自动匹配签名

    static func inspectAPK(at fileURL: URL) async throws -> APKMetadata {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
            throw ChannelPackError.invalidAPK("找不到指定的 APK 文件：\(fileURL.path)")
        }
        guard fileURL.pathExtension.lowercased() == "apk" else {
            throw ChannelPackError.invalidAPK("请选择 .apk 格式的安装包。")
        }

        let fileSize = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
        let aaptTool = ToolLocator.aapt2()
        let apksignerTool = ToolLocator.apksigner()
        let env = toolEnvironment(extraToolURLs: [aaptTool, apksignerTool].compactMap { $0 })

        async let badgingTask: CommandResult? = {
            guard let aaptTool else { return nil }
            return await CommandRunner.run(
                executable: aaptTool,
                arguments: ["dump", "badging", fileURL.path],
                environment: env
            )
        }()

        async let xmlTreeTask: CommandResult? = {
            guard let aaptTool else { return nil }
            return await CommandRunner.run(
                executable: aaptTool,
                arguments: ["dump", "xmltree", fileURL.path, "--file", "AndroidManifest.xml"],
                environment: env
            )
        }()

        async let certTask: CommandResult? = {
            guard let apksignerTool else { return nil }
            return await CommandRunner.run(
                executable: apksignerTool,
                arguments: ["verify", "--print-certs", fileURL.path],
                environment: env
            )
        }()

        let badging = await badgingTask
        let xmlTree = await xmlTreeTask
        let cert = await certTask

        let badgingInfo = parseBadging(badging?.stdoutText ?? "")
        let manifestChannels = parseChannelMetaData(xmlTree?.stdoutText ?? "")
        let certInfo = parseApksignerCerts(cert?.combinedText ?? "")

        return APKMetadata(
            fileURL: fileURL,
            fileName: fileURL.lastPathComponent,
            fileSizeBytes: fileSize,
            appName: badgingInfo.appName,
            packageName: badgingInfo.packageName,
            versionName: badgingInfo.versionName,
            versionCode: badgingInfo.versionCode,
            certSHA256: certInfo.sha256,
            certDN: certInfo.dn,
            channelTags: manifestChannels.tags,
            detectedPlaceholder: manifestChannels.placeholder
        )
    }

    static func matchPreset(for apk: APKMetadata, presets: [ChannelSigningPreset]) async -> ChannelSigningPreset? {
        guard !presets.isEmpty else { return nil }
        guard let targetSHA256 = apk.certSHA256, !targetSHA256.isEmpty else {
            return nil
        }

        var matched: [ChannelSigningPreset] = []
        await withTaskGroup(of: (ChannelSigningPreset, String?).self) { group in
            for preset in presets where preset.keystoreExists {
                group.addTask {
                    let fp = await keystoreSHA256(for: preset)
                    return (preset, fp)
                }
            }
            for await (preset, fp) in group {
                if fp == targetSHA256 {
                    matched.append(preset)
                }
            }
        }

        guard !matched.isEmpty else { return nil }
        if matched.count == 1 { return matched[0] }

        // 多个预设共用同一个 keystore（如 bontec.keystore）时，优先按标签、应用名或 bontec 默认配置打分。
        return matched.max { lhs, rhs in
            matchScore(preset: lhs, apk: apk) < matchScore(preset: rhs, apk: apk)
        }
    }

    private static func matchScore(preset: ChannelSigningPreset, apk: APKMetadata) -> Int {
        var score = 0
        if !apk.channelTags.isEmpty {
            let apkSet = Set(apk.channelTags)
            let presetSet = Set(preset.modifyTags)
            if apkSet == presetSet {
                score += 20
            } else {
                score += apkSet.intersection(presetSet).count * 5
            }
        }
        if let appName = apk.appName, !appName.isEmpty,
           let hint = preset.sampleAPKHint, hint.localizedCaseInsensitiveContains(appName) {
            score += 30
        }
        if let pkg = apk.packageName, !pkg.isEmpty {
            let suffix = pkg.split(separator: ".").last.map(String.init) ?? ""
            if !suffix.isEmpty && preset.name.localizedCaseInsensitiveContains(suffix) {
                score += 25
            }
        }
        if preset.name == "bontec" {
            score += 10
        }
        return score
    }

    static func keystoreSHA256(for preset: ChannelSigningPreset) async -> String? {
        let cacheKey = "\(preset.keystoreURL.path)|\(preset.keyAlias)"
        if let cached = await fingerprintCache.get(cacheKey) {
            return cached
        }
        guard preset.keystoreExists, let keytool = ToolLocator.keytool() else { return nil }
        let env = toolEnvironment(extraToolURLs: [keytool])
        let result = await CommandRunner.run(
            executable: keytool,
            arguments: [
                "-list", "-v",
                "-keystore", preset.keystoreURL.path,
                "-storepass", preset.keystorePassword,
                "-alias", preset.keyAlias
            ],
            environment: env
        )
        guard result.status == 0 else { return nil }
        let fp = parseKeytoolSHA256(result.combinedText)
        if let fp {
            await fingerprintCache.set(fp, for: cacheKey)
        }
        return fp
    }

    // MARK: - 并发渠道打包

    static func buildChannels(
        apkURL: URL,
        workspaceURL: URL,
        preset: ChannelSigningPreset,
        channels: [String],
        modifyTags: [String],
        outputDirectory: URL,
        onProgress: @escaping @Sendable (String, ChannelBuildItem.Status) async -> Void
    ) async throws -> [ChannelBuildItem] {
        guard isValidWorkspace(workspaceURL) else {
            throw ChannelPackError.invalidWorkspace(workspaceURL.path)
        }
        guard preset.keystoreExists else {
            throw ChannelPackError.missingKeystore(preset.keystoreURL.path)
        }
        let cleanedChannels = channels.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedChannels.isEmpty else {
            throw ChannelPackError.emptyChannels
        }
        let cleanedTags = modifyTags.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !cleanedTags.isEmpty else {
            throw ChannelPackError.emptyModifyTags
        }

        let axmlEditorURL = workspaceURL.appending(path: "common/AXMLEditor3.jar")
        guard FileManager.default.fileExists(atPath: axmlEditorURL.path) else {
            throw ChannelPackError.invalidWorkspace(workspaceURL.path)
        }
        let sevenZipURL = locateSevenZip(in: workspaceURL)
        guard let sevenZipURL else { throw ChannelPackError.missingTool("7zz") }
        guard let javaURL = ToolLocator.java() else { throw ChannelPackError.missingTool("java") }
        guard let zipalignURL = ToolLocator.zipalign() else { throw ChannelPackError.missingTool("zipalign") }
        guard let apksignerURL = ToolLocator.apksigner() else { throw ChannelPackError.missingTool("apksigner") }

        let env = toolEnvironment(extraToolURLs: [javaURL, zipalignURL, apksignerURL, sevenZipURL])
        let fm = FileManager.default
        try fm.createDirectory(at: outputDirectory, withIntermediateDirectories: true)

        let tempRoot = fm.temporaryDirectory
            .appending(path: "HToolsChannelPack", directoryHint: .isDirectory)
            .appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let baseExtractDir = tempRoot.appending(path: "base_manifest", directoryHint: .isDirectory)
        try fm.createDirectory(at: baseExtractDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        // 仅提取 AndroidManifest.xml，保留原 APK 内 STORED 资源与大小写冲突文件不被破坏。
        let extractResult = await CommandRunner.run(
            executable: sevenZipURL,
            arguments: ["x", "-y", "-o\(baseExtractDir.path)", apkURL.path, "AndroidManifest.xml"],
            environment: env,
            timeout: CommandRunner.longTimeout
        )
        let baseManifestURL = baseExtractDir.appending(path: "AndroidManifest.xml")
        guard extractResult.status == 0, fm.fileExists(atPath: baseManifestURL.path) else {
            throw ChannelPackError.commandFailed(tool: "7zz 解压 Manifest", detail: extractResult.combinedText)
        }

        let apkBaseName = sanitizedAPKBaseName(for: apkURL)
        let maxConcurrency = min(cleanedChannels.count, max(2, ProcessInfo.processInfo.activeProcessorCount / 2))

        var resultsByChannel: [String: ChannelBuildItem] = [:]
        var nextIndex = 0

        try await withThrowingTaskGroup(of: ChannelBuildItem.self) { group in
            let launchCount = min(maxConcurrency, cleanedChannels.count)
            for _ in 0..<launchCount {
                let channel = cleanedChannels[nextIndex]
                nextIndex += 1
                group.addTask {
                    await buildSingleChannel(
                        channel: channel,
                        apkURL: apkURL,
                        apkBaseName: apkBaseName,
                        baseManifestURL: baseManifestURL,
                        tempRoot: tempRoot,
                        outputDirectory: outputDirectory,
                        preset: preset,
                        modifyTags: cleanedTags,
                        axmlEditorURL: axmlEditorURL,
                        sevenZipURL: sevenZipURL,
                        javaURL: javaURL,
                        zipalignURL: zipalignURL,
                        apksignerURL: apksignerURL,
                        env: env,
                        onProgress: onProgress
                    )
                }
            }

            while let item = try await group.next() {
                resultsByChannel[item.channel] = item
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                if nextIndex < cleanedChannels.count {
                    let channel = cleanedChannels[nextIndex]
                    nextIndex += 1
                    group.addTask {
                        await buildSingleChannel(
                            channel: channel,
                            apkURL: apkURL,
                            apkBaseName: apkBaseName,
                            baseManifestURL: baseManifestURL,
                            tempRoot: tempRoot,
                            outputDirectory: outputDirectory,
                            preset: preset,
                            modifyTags: cleanedTags,
                            axmlEditorURL: axmlEditorURL,
                            sevenZipURL: sevenZipURL,
                            javaURL: javaURL,
                            zipalignURL: zipalignURL,
                            apksignerURL: apksignerURL,
                            env: env,
                            onProgress: onProgress
                        )
                    }
                }
            }
        }

        return cleanedChannels.compactMap { resultsByChannel[$0] }
    }

    private static func buildSingleChannel(
        channel: String,
        apkURL: URL,
        apkBaseName: String,
        baseManifestURL: URL,
        tempRoot: URL,
        outputDirectory: URL,
        preset: ChannelSigningPreset,
        modifyTags: [String],
        axmlEditorURL: URL,
        sevenZipURL: URL,
        javaURL: URL,
        zipalignURL: URL,
        apksignerURL: URL,
        env: [String: String],
        onProgress: @escaping @Sendable (String, ChannelBuildItem.Status) async -> Void
    ) async -> ChannelBuildItem {
        let start = ContinuousClock.now
        let fm = FileManager.default
        let channelDir = tempRoot.appending(path: "channel_\(sanitizeFileComponent(channel))", directoryHint: .isDirectory)
        let manifestDir = channelDir.appending(path: "manifest", directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: channelDir) }

        do {
            try Task.checkCancellation()
            try fm.createDirectory(at: manifestDir, withIntermediateDirectories: true)

            // 1. 修改 AndroidManifest.xml
            await onProgress(channel, .running(step: "修改 Manifest"))
            let finalManifestURL = manifestDir.appending(path: "AndroidManifest.xml")
            try fm.copyItem(at: baseManifestURL, to: finalManifestURL)

            var currentIn = finalManifestURL
            for (index, tag) in modifyTags.enumerated() {
                try Task.checkCancellation()
                let isLast = index == modifyTags.count - 1
                let nextOut = isLast
                    ? finalManifestURL
                    : channelDir.appending(path: "AndroidManifest.\(index).tmp")
                let axmlResult = await CommandRunner.run(
                    executable: javaURL,
                    arguments: [
                        "-jar", axmlEditorURL.path,
                        "-attr", "-m", "meta-data", tag, "value", channel,
                        currentIn.path, nextOut.path
                    ],
                    environment: env,
                    timeout: CommandRunner.longTimeout
                )
                guard axmlResult.status == 0, fm.fileExists(atPath: nextOut.path) else {
                    throw ChannelPackError.commandFailed(tool: "AXMLEditor(\(tag))", detail: axmlResult.combinedText)
                }
                currentIn = nextOut
            }

            // 2. 更新 APK 内的 AndroidManifest.xml
            try Task.checkCancellation()
            await onProgress(channel, .running(step: "更新压缩包"))
            let zippedAPK = channelDir.appending(path: "zipped.apk")
            try fm.copyItem(at: apkURL, to: zippedAPK)

            let zipResult = await CommandRunner.run(
                executable: sevenZipURL,
                arguments: ["a", "-tzip", zippedAPK.path, "AndroidManifest.xml", "-mx9", "-ssc"],
                currentDirectory: manifestDir,
                environment: env,
                timeout: CommandRunner.longTimeout
            )
            guard zipResult.status == 0 else {
                throw ChannelPackError.commandFailed(tool: "7zz", detail: zipResult.combinedText)
            }

            // 3. Zipalign 对齐
            try Task.checkCancellation()
            await onProgress(channel, .running(step: "Zipalign 对齐"))
            let alignedAPK = channelDir.appending(path: "aligned.apk")
            let alignResult = await CommandRunner.run(
                executable: zipalignURL,
                arguments: ["-p", "-f", "4", zippedAPK.path, alignedAPK.path],
                environment: env,
                timeout: CommandRunner.longTimeout
            )
            guard alignResult.status == 0, fm.fileExists(atPath: alignedAPK.path) else {
                throw ChannelPackError.commandFailed(tool: "zipalign", detail: alignResult.combinedText)
            }

            // 4. Apksigner 签名 (保留与原项目一致的 V1+V2 签名)
            try Task.checkCancellation()
            await onProgress(channel, .running(step: "签名中"))
            let finalOutputURL = outputDirectory.appending(path: "\(apkBaseName)_\(channel).apk")
            if fm.fileExists(atPath: finalOutputURL.path) {
                try fm.removeItem(at: finalOutputURL)
            }
            let signResult = await CommandRunner.run(
                executable: apksignerURL,
                arguments: [
                    "sign",
                    "--v1-signing-enabled", "true",
                    "--v2-signing-enabled", "true",
                    "--v3-signing-enabled", "false",
                    "--v4-signing-enabled", "false",
                    "--ks", preset.keystoreURL.path,
                    "--ks-pass", "pass:\(preset.keystorePassword)",
                    "--ks-key-alias", preset.keyAlias,
                    "--key-pass", "pass:\(preset.keyPassword)",
                    "--out", finalOutputURL.path,
                    alignedAPK.path
                ],
                environment: env,
                timeout: CommandRunner.longTimeout
            )
            guard signResult.status == 0, fm.fileExists(atPath: finalOutputURL.path) else {
                throw ChannelPackError.commandFailed(tool: "apksigner", detail: signResult.combinedText)
            }

            let size = (try? finalOutputURL.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init) ?? 0
            let elapsed = ContinuousClock.now - start
            let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            let status: ChannelBuildItem.Status = .succeeded(outputURL: finalOutputURL, sizeBytes: size, duration: seconds)
            await onProgress(channel, status)
            return ChannelBuildItem(channel: channel, status: status)
        } catch is CancellationError {
            let status: ChannelBuildItem.Status = .failed(message: "已取消")
            await onProgress(channel, status)
            return ChannelBuildItem(channel: channel, status: status)
        } catch {
            let status: ChannelBuildItem.Status = .failed(message: error.localizedDescription)
            await onProgress(channel, status)
            return ChannelBuildItem(channel: channel, status: status)
        }
    }

    // MARK: - 辅助解析

    private static func locateSevenZip(in workspaceURL: URL) -> URL? {
        let local = workspaceURL.appending(path: "macosx/7zz")
        if FileManager.default.fileExists(atPath: local.path) {
            if !FileManager.default.isExecutableFile(atPath: local.path) {
                try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: local.path)
            }
            return local
        }
        return ToolLocator.sevenZip()
    }

    private static func toolEnvironment(extraToolURLs: [URL]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extraDirs = extraToolURLs.map { $0.deletingLastPathComponent().path }
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        let mergedPath = (extraDirs + [existingPath]).joined(separator: ":")
        env["PATH"] = mergedPath
        env["JAVA_TOOL_OPTIONS"] = "-Dfile.encoding=UTF-8"
        if let javaURL = ToolLocator.java(), javaURL.path != "/usr/bin/java" {
            // .../Contents/Home/bin/java -> .../Contents/Home
            env["JAVA_HOME"] = javaURL.deletingLastPathComponent().deletingLastPathComponent().path
        }
        return env
    }

    private static func parseBadging(_ text: String) -> (appName: String?, packageName: String?, versionName: String?, versionCode: String?) {
        var packageName: String?
        var versionCode: String?
        var versionName: String?
        var appNameCN: String?
        var appNameDefault: String?

        for line in text.components(separatedBy: .newlines) {
            if line.hasPrefix("package:") {
                packageName = firstRegexMatch(in: line, pattern: #"name='([^']*)'"#)
                versionCode = firstRegexMatch(in: line, pattern: #"versionCode='([^']*)'"#)
                versionName = firstRegexMatch(in: line, pattern: #"versionName='([^']*)'"#)
            } else if line.hasPrefix("application-label-zh-CN:") {
                appNameCN = firstRegexMatch(in: line, pattern: #"application-label-zh-CN:'([^']*)'"#)
            } else if line.hasPrefix("application-label:") {
                appNameDefault = firstRegexMatch(in: line, pattern: #"application-label:'([^']*)'"#)
            }
        }
        return (appNameCN ?? appNameDefault, packageName, versionName, versionCode)
    }

    private static func parseChannelMetaData(_ text: String) -> (tags: [String], placeholder: String?) {
        var tags: [String] = []
        var detectedPlaceholder: String?
        var inMetaData = false
        var currentName: String?
        var currentValue: String?

        func flush() {
            guard let name = currentName else { return }
            if let value = currentValue, (value == "xinhuamm" || (name.hasSuffix("_CHANNEL") && !value.isEmpty)) {
                if !tags.contains(name) {
                    tags.append(name)
                }
                if detectedPlaceholder == nil && !value.isEmpty {
                    detectedPlaceholder = value
                }
            }
            currentName = nil
            currentValue = nil
        }

        for rawLine in text.components(separatedBy: .newlines) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("E: meta-data") {
                flush()
                inMetaData = true
            } else if trimmed.hasPrefix("E: ") {
                flush()
                inMetaData = false
            } else if inMetaData && trimmed.hasPrefix("A: ") {
                if trimmed.contains(":name(") {
                    currentName = firstRegexMatch(in: trimmed, pattern: #"=\"([^\"]*)\""#)
                } else if trimmed.contains(":value(") {
                    currentValue = firstRegexMatch(in: trimmed, pattern: #"=\"([^\"]*)\""#)
                }
            }
        }
        flush()
        return (tags, detectedPlaceholder)
    }

    private static func parseApksignerCerts(_ text: String) -> (sha256: String?, dn: String?) {
        var sha256: String?
        var dn: String?
        for line in text.components(separatedBy: .newlines) {
            if sha256 == nil, line.contains("certificate SHA-256 digest:") {
                if let hex = line.components(separatedBy: ":").last {
                    sha256 = hex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                }
            } else if dn == nil, line.contains("certificate DN:") {
                if let range = line.range(of: "certificate DN:") {
                    dn = line[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
        return (sha256, dn)
    }

    private static func parseKeytoolSHA256(_ text: String) -> String? {
        for line in text.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("SHA256:") || trimmed.hasPrefix("SHA-256:") {
                guard let colon = trimmed.firstIndex(of: ":") else { continue }
                let rawHex = trimmed[trimmed.index(after: colon)...]
                    .replacingOccurrences(of: ":", with: "")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .lowercased()
                if rawHex.count == 64 {
                    return rawHex
                }
            }
        }
        return nil
    }

    private static func firstRegexMatch(in text: String, pattern: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              match.numberOfRanges > 1,
              let swiftRange = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[swiftRange])
    }

    private static func sanitizeFileComponent(_ value: String) -> String {
        value.replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: ":", with: "_")
    }
}

private actor KeystoreFingerprintCache {
    private var storage: [String: String] = [:]

    func get(_ key: String) -> String? {
        storage[key]
    }

    func set(_ value: String, for key: String) {
        storage[key] = value
    }
}
