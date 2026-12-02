import AppKit
import Combine
import Foundation

@MainActor
final class ChannelPackStore: ObservableObject {
    private static let recentRecordsKey = "HTools.channelPack.recentRecords"
    private static let maxRecentCount = 15

    @Published private(set) var workspaceURL: URL?
    @Published private(set) var presets: [ChannelSigningPreset] = []
    @Published var selectedPresetID: String? {
        didSet {
            guard oldValue != selectedPresetID else { return }
            syncDefaultsFromSelectedPreset(preferDetectedTags: true)
        }
    }
    @Published private(set) var matchedPresetID: String?
    @Published private(set) var isPresetAutoMatched = false

    @Published var apkURL: URL?
    @Published private(set) var apkMetadata: APKMetadata?
    @Published private(set) var isInspectingAPK = false

    @Published var availableChannels: [String] = ChannelPackService.defaultChannels
    @Published var selectedChannels: Set<String> = Set(ChannelPackService.defaultChannels)
    @Published var modifyTagsText: String = "UMENG_CHANNEL, GT_INSTALL_CHANNEL"
    @Published var outputDirectoryURL: URL?
    @Published var customOutputDirectory = false

    @Published private(set) var isBuilding = false
    @Published private(set) var buildItems: [ChannelBuildItem] = []
    @Published private(set) var recentRecords: [ChannelPackRecord] = []
    @Published private(set) var installingChannel: String?

    @Published var toastMessage: String?
    @Published var errorMessage: String?

    private var inspectTask: Task<Void, Never>?
    private var buildTask: Task<Void, Never>?
    private var installTask: Task<Void, Never>?

    init() {
        loadRecentRecords()
        reloadWorkspace(initialAutoDetect: true)
    }

    var selectedPreset: ChannelSigningPreset? {
        guard let selectedPresetID else { return nil }
        return presets.first { $0.id == selectedPresetID }
    }

    var parsedModifyTags: [String] {
        modifyTagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    var orderedSelectedChannels: [String] {
        let ordered = availableChannels.filter { selectedChannels.contains($0) }
        let extras = selectedChannels.subtracting(availableChannels).sorted()
        return ordered + extras
    }

    var completedCount: Int {
        buildItems.filter {
            switch $0.status {
            case .succeeded, .failed: return true
            case .pending, .running: return false
            }
        }.count
    }

    var succeededCount: Int {
        buildItems.filter {
            if case .succeeded = $0.status { return true }
            return false
        }.count
    }

    var failedCount: Int {
        buildItems.filter {
            if case .failed = $0.status { return true }
            return false
        }.count
    }

    var canStartBuild: Bool {
        workspaceURL != nil
            && apkURL != nil
            && selectedPreset != nil
            && (selectedPreset?.keystoreExists ?? false)
            && !orderedSelectedChannels.isEmpty
            && !parsedModifyTags.isEmpty
            && !isBuilding
            && !isInspectingAPK
    }

    // MARK: - 工程目录与预设加载

    func reloadWorkspace(initialAutoDetect: Bool = false) {
        let resolved: URL?
        if initialAutoDetect {
            resolved = ChannelPackService.resolveWorkspaceURL()
        } else if let current = workspaceURL, ChannelPackService.isValidWorkspace(current) {
            resolved = current
        } else {
            resolved = ChannelPackService.resolveWorkspaceURL()
        }

        workspaceURL = resolved
        guard let resolved else {
            presets = []
            return
        }

        do {
            presets = try ChannelPackService.loadPresets(in: resolved)
            if let selectedPresetID, !presets.contains(where: { $0.id == selectedPresetID }) {
                self.selectedPresetID = nil
            }
            if apkMetadata != nil {
                Task { await matchPresetForCurrentAPK() }
            }
        } catch {
            presets = []
            errorMessage = error.localizedDescription
        }
    }

    func setWorkspaceURL(_ url: URL) {
        let candidate: URL
        if ChannelPackService.isValidWorkspace(url) {
            candidate = url
        } else if ChannelPackService.isValidWorkspace(url.appending(path: "module_multi_channel")) {
            candidate = url.appending(path: "module_multi_channel")
        } else {
            errorMessage = ChannelPackError.invalidWorkspace(url.path).errorDescription
            return
        }

        UserDefaults.standard.set(candidate.path, forKey: ChannelPackService.workspacePathKey)
        workspaceURL = candidate
        reloadWorkspace()
        toastMessage = "已绑定多渠道工程目录"
    }

    // MARK: - 选择与解析 APK

    func selectAPK(_ url: URL) {
        guard url.pathExtension.lowercased() == "apk" else {
            errorMessage = ChannelPackError.invalidAPK("请选择 .apk 格式的安装包。").errorDescription
            return
        }

        inspectTask?.cancel()
        apkURL = url
        apkMetadata = nil
        matchedPresetID = nil
        isPresetAutoMatched = false
        buildItems = []

        if !customOutputDirectory || outputDirectoryURL == nil {
            let base = url.deletingPathExtension().lastPathComponent
            outputDirectoryURL = url.deletingLastPathComponent()
                .appending(path: "\(base)_channels", directoryHint: .isDirectory)
        }

        isInspectingAPK = true
        inspectTask = Task {
            do {
                let metadata = try await ChannelPackService.inspectAPK(at: url)
                guard !Task.isCancelled else { return }
                self.apkMetadata = metadata
                if !metadata.channelTags.isEmpty {
                    self.modifyTagsText = metadata.channelTags.joined(separator: ", ")
                }
                await matchPresetForCurrentAPK()
            } catch is CancellationError {
            } catch {
                self.errorMessage = error.localizedDescription
            }
            self.isInspectingAPK = false
        }
    }

    func clearAPK() {
        inspectTask?.cancel()
        apkURL = nil
        apkMetadata = nil
        matchedPresetID = nil
        isPresetAutoMatched = false
        isInspectingAPK = false
        buildItems = []
        if !customOutputDirectory {
            outputDirectoryURL = nil
        }
    }

    private func matchPresetForCurrentAPK() async {
        guard let apkMetadata, !presets.isEmpty else { return }
        if let matched = await ChannelPackService.matchPreset(for: apkMetadata, presets: presets) {
            matchedPresetID = matched.id
            isPresetAutoMatched = true
            selectedPresetID = matched.id
            syncDefaultsFromSelectedPreset(preferDetectedTags: true)
        } else {
            matchedPresetID = nil
            isPresetAutoMatched = false
            if selectedPresetID == nil {
                selectedPresetID = presets.first(where: { $0.name == "bontec" })?.id ?? presets.first?.id
            }
        }
    }

    private func syncDefaultsFromSelectedPreset(preferDetectedTags: Bool) {
        guard let preset = selectedPreset else { return }
        let presetChannels = preset.defaultChannels.isEmpty ? ChannelPackService.defaultChannels : preset.defaultChannels
        let customExtras = availableChannels.filter { !presetChannels.contains($0) && selectedChannels.contains($0) }
        availableChannels = presetChannels + customExtras
        selectedChannels = Set(presetChannels + customExtras)

        if preferDetectedTags, let detected = apkMetadata?.channelTags, !detected.isEmpty {
            modifyTagsText = detected.joined(separator: ", ")
        } else if !preset.modifyTags.isEmpty {
            modifyTagsText = preset.modifyTags.joined(separator: ", ")
        }
    }

    // MARK: - 渠道增删

    func toggleChannel(_ channel: String) {
        if selectedChannels.contains(channel) {
            selectedChannels.remove(channel)
        } else {
            selectedChannels.insert(channel)
        }
    }

    func selectAllChannels() {
        selectedChannels = Set(availableChannels)
    }

    func clearSelectedChannels() {
        selectedChannels.removeAll()
    }

    func addCustomChannel(_ raw: String) {
        let parts = raw
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !parts.isEmpty else { return }
        for ch in parts {
            if !availableChannels.contains(ch) {
                availableChannels.append(ch)
            }
            selectedChannels.insert(ch)
        }
    }

    func setOutputDirectory(_ url: URL) {
        outputDirectoryURL = url
        customOutputDirectory = true
    }

    func resetOutputDirectoryToAPKFolder() {
        customOutputDirectory = false
        if let apkURL {
            let base = apkURL.deletingPathExtension().lastPathComponent
            outputDirectoryURL = apkURL.deletingLastPathComponent()
                .appending(path: "\(base)_channels", directoryHint: .isDirectory)
        } else {
            outputDirectoryURL = nil
        }
    }

    // MARK: - 执行打包

    func startBuild() {
        guard canStartBuild,
              let apkURL,
              let workspaceURL,
              let preset = selectedPreset,
              let outputDir = outputDirectoryURL else {
            return
        }

        let channels = orderedSelectedChannels
        let tags = parsedModifyTags
        buildItems = channels.map { ChannelBuildItem(channel: $0, status: .pending) }
        isBuilding = true

        let startClock = ContinuousClock.now
        buildTask = Task {
            do {
                let results = try await ChannelPackService.buildChannels(
                    apkURL: apkURL,
                    workspaceURL: workspaceURL,
                    preset: preset,
                    channels: channels,
                    modifyTags: tags,
                    outputDirectory: outputDir
                ) { channel, status in
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        if let index = self.buildItems.firstIndex(where: { $0.channel == channel }) {
                            self.buildItems[index].status = status
                        }
                    }
                }

                let elapsed = ContinuousClock.now - startClock
                let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
                let okCount = results.filter {
                    if case .succeeded = $0.status { return true }
                    return false
                }.count
                let failCount = results.count - okCount

                let record = ChannelPackRecord(
                    id: UUID(),
                    apkName: apkURL.lastPathComponent,
                    packageName: self.apkMetadata?.packageName,
                    versionName: self.apkMetadata?.versionName,
                    presetName: preset.name,
                    outputDirectoryPath: outputDir.path,
                    channels: channels,
                    succeededCount: okCount,
                    failedCount: failCount,
                    durationSeconds: seconds,
                    createdAt: Date()
                )
                self.recordBuild(record)

                if failCount == 0 {
                    self.toastMessage = "已输出 \(okCount) 个渠道包"
                } else {
                    self.errorMessage = "完成 \(okCount) 个渠道，\(failCount) 个失败，请展开列表查看详情。"
                }
            } catch is CancellationError {
                self.toastMessage = "已取消渠道打包"
            } catch {
                self.errorMessage = error.localizedDescription
            }

            self.isBuilding = false
            self.buildTask = nil
        }
    }

    func cancelBuild() {
        buildTask?.cancel()
    }

    func openOutputDirectory(_ url: URL? = nil) {
        guard let target = url ?? outputDirectoryURL else { return }
        NSWorkspace.shared.open(target)
    }

    func revealInFinder(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func installAPK(_ apkURL: URL, channel: String, to device: ADBDevice, using devices: DeviceController) {
        guard installingChannel == nil else { return }
        guard let adb = devices.adb else {
            errorMessage = devices.setupError ?? "未找到可用的 ADB 工具，请先安装 Android Platform-Tools。"
            return
        }

        installingChannel = channel
        if devices.selectedDevice?.identifier != device.identifier {
            devices.select(device)
        }

        installTask = Task {
            do {
                let package = try await adb.installPackage(at: apkURL)
                if let package {
                    toastMessage = "已安装并启动 \(package)（\(device.displayName)）"
                } else {
                    toastMessage = "已安装到 \(device.displayName)"
                }
            } catch is CancellationError {
            } catch {
                errorMessage = error.localizedDescription
            }
            installingChannel = nil
            installTask = nil
        }
    }

    // MARK: - 历史记录

    func clearHistory() {
        recentRecords.removeAll()
        UserDefaults.standard.removeObject(forKey: Self.recentRecordsKey)
        toastMessage = "已清空历史记录"
    }

    private func recordBuild(_ record: ChannelPackRecord) {
        Self.recordToHistory(record)
        loadRecentRecords()
    }

    static func recordToHistory(_ record: ChannelPackRecord) {
        var list: [ChannelPackRecord] = []
        if let data = UserDefaults.standard.data(forKey: recentRecordsKey),
           let decoded = try? JSONDecoder().decode([ChannelPackRecord].self, from: data) {
            list = decoded
        }
        list.insert(record, at: 0)
        if list.count > maxRecentCount {
            list = Array(list.prefix(maxRecentCount))
        }
        if let data = try? JSONEncoder().encode(list) {
            UserDefaults.standard.set(data, forKey: recentRecordsKey)
        }
    }

    private func loadRecentRecords() {
        guard let data = UserDefaults.standard.data(forKey: Self.recentRecordsKey),
              let decoded = try? JSONDecoder().decode([ChannelPackRecord].self, from: data) else {
            return
        }
        recentRecords = decoded
    }
}
