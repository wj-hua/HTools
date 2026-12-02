import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ChannelPackView: View {
    @ObservedObject var store: ChannelPackStore
    var onSendToPgyer: ((URL) -> Void)?
    @EnvironmentObject private var devices: DeviceController
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var isDropTargeted = false
    @State private var isHoveringFileZone = false
    @State private var customChannelInput = ""
    @State private var isEditingTags = false
    @State private var isConfirmingClearHistory = false

    var body: some View {
        Group {
            if store.workspaceURL != nil {
                mainContent
            } else {
                workspaceSetupView
            }
        }
        .navigationTitle("渠道打包")
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    chooseWorkspaceFolder()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "folder.badge.gearshape")
                            .foregroundStyle(store.workspaceURL == nil ? Color.orange : Color.accentColor)
                        Text(store.workspaceURL == nil ? "选择工程目录" : "工程目录")
                    }
                }
                .help(store.workspaceURL?.path ?? "选择 module_multi_channel 目录")
                .disabled(store.isBuilding)
            }
        }
        .toast($store.toastMessage)
        .alert("操作失败", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog("确定清空全部渠道打包历史记录？", isPresented: $isConfirmingClearHistory) {
            Button("清空历史记录", role: .destructive) {
                withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.standard) {
                    store.clearHistory()
                }
            }
        } message: {
            Text("历史记录仅保存在本机，不会删除已输出的 APK 文件。")
        }
        .onAppear {
            devices.startPolling(interval: DeviceController.foregroundPollInterval)
        }
        .onDisappear {
            devices.startPolling(interval: DeviceController.backgroundPollInterval)
        }
    }

    private var connectedAndroidDevices: [ADBDevice] {
        devices.devices.filter { $0.state == .device && $0.bridge == .adb }
    }

    private var subtitle: String {
        if store.isBuilding {
            return "正在并发生成渠道包（\(store.completedCount)/\(store.buildItems.count)）…"
        }
        if store.isInspectingAPK {
            return "正在解析安装包信息与签名指纹…"
        }
        if let ws = store.workspaceURL {
            return "已加载 \(store.presets.count) 个签名预设 · \(ws.deletingLastPathComponent().lastPathComponent)/\(ws.lastPathComponent)"
        }
        return "需绑定含 AXMLEditor3.jar 与签名配置的 module_multi_channel 目录"
    }

    // MARK: - 首次引导

    private var workspaceSetupView: some View {
        ScrollView {
            VStack(spacing: 18) {
                Card {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 12) {
                            IconTile(systemImage: "shippingbox.fill", tint: .accentColor, size: 42)
                            VStack(alignment: .leading, spacing: 3) {
                                Text("绑定多渠道打包目录")
                                    .font(.title3.weight(.semibold))
                                Text("请选择融媒体工程下的 module_multi_channel 文件夹，无需修改 param.properties 即可直接出包。")
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider()

                        HStack(spacing: 10) {
                            Button("选择 module_multi_channel 目录…") {
                                chooseWorkspaceFolder()
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.large)

                            Button("自动扫描多仓目录") {
                                store.reloadWorkspace(initialAutoDetect: true)
                                if store.workspaceURL == nil {
                                    store.errorMessage = "未在已配置的多仓目录中发现 module_multi_channel，请手动选择。"
                                }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                        }
                    }
                }
            }
            .padding(20)
            .frame(maxWidth: 680)
            .frame(maxWidth: .infinity)
        }
    }

    // MARK: - 主页面

    private var mainContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                packCard

                if !store.buildItems.isEmpty {
                    buildResultCard
                        .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                }

                if !store.recentRecords.isEmpty {
                    historyCard
                }
            }
            .padding(20)
            .frame(maxWidth: 960)
            .frame(maxWidth: .infinity)
            .adaptiveAnimation(Motion.standard, value: store.buildItems.isEmpty, reduceMotion: reduceMotion)
            .adaptiveAnimation(Motion.standard, value: store.recentRecords.count, reduceMotion: reduceMotion)
        }
        .overlay {
            if isDropTargeted {
                dropOverlay
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard !store.isBuilding,
                  let url = urls.first(where: { $0.pathExtension.lowercased() == "apk" }) else {
                return false
            }
            store.selectAPK(url)
            return true
        } isTargeted: { targeted in
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                isDropTargeted = targeted
            }
        }
    }

    // MARK: - 主打包卡片

    private var packCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 16) {
                CardHeader("输出渠道包", systemImage: "shippingbox.and.arrow.backward.fill") {
                    HStack(spacing: 6) {
                        Text("V1 + V2 签名")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundStyle(.green)

                        if let ws = store.workspaceURL {
                            Text(ws.deletingLastPathComponent().lastPathComponent)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(Color.secondary.opacity(0.12), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                apkSelectionSection

                Divider()

                signingConfigSection

                Divider()

                channelsSection

                Divider()

                outputDirectorySection

                Divider()

                actionSection
            }
        }
    }

    // MARK: - APK 选择区

    @ViewBuilder
    private var apkSelectionSection: some View {
        if let url = store.apkURL {
            HStack(spacing: 14) {
                IconTile(systemImage: "app.gift.fill", tint: .green, size: 44)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(url.lastPathComponent)
                            .font(.system(.headline, design: .rounded))
                            .lineLimit(1)
                            .truncationMode(.middle)

                        if let meta = store.apkMetadata {
                            if let ver = meta.versionName {
                                Text("v\(ver)\(meta.versionCode.map { " (\($0))" } ?? "")")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                                    .monospacedDigit()
                            }
                            if let appName = meta.appName, !appName.isEmpty {
                                Text(appName)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                        } else if store.isInspectingAPK {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }

                    if let meta = store.apkMetadata {
                        HStack(spacing: 8) {
                            if let pkg = meta.packageName {
                                Text(pkg)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                                Text("·").foregroundStyle(.tertiary)
                            }
                            Text(meta.formattedFileSize)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                            if let fp = meta.shortFingerprint {
                                Text("·").foregroundStyle(.tertiary)
                                Text("SHA256 \(fp)")
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    } else {
                        Text(url.deletingLastPathComponent().path)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }

                Spacer()

                HStack(spacing: 8) {
                    Button("更换…") { chooseAPKFile() }
                        .buttonStyle(.bordered)
                        .disabled(store.isBuilding)

                    Button {
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                            store.clearAPK()
                        }
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("取消选择此 APK")
                    .disabled(store.isBuilding)
                }
            }
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            )
        } else {
            Button {
                chooseAPKFile()
            } label: {
                VStack(spacing: 10) {
                    IconTile(systemImage: "arrow.down.doc.fill", tint: .accentColor, size: 44)
                    VStack(spacing: 4) {
                        Text("点击选择或将 APK 拖拽至此处")
                            .font(.headline)
                        Text("自动解析包名、证书指纹与渠道标签，不改写原工程 param.properties")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Button("浏览 APK…") { chooseAPKFile() }
                        .buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity, minHeight: 120)
                .padding(.vertical, 14)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(isHoveringFileZone ? Color.accentColor.opacity(0.04) : Color.secondary.opacity(0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(
                            isHoveringFileZone ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor),
                            style: StrokeStyle(lineWidth: 1.2, dash: [6, 4])
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(PressableButtonStyle(scale: 0.99))
            .onHover { isHoveringFileZone = $0 }
        }
    }

    // MARK: - 签名配置与渠道标签

    private var signingConfigSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Label("签名配置", systemImage: "signature")
                    .font(.subheadline.weight(.semibold))

                if store.isPresetAutoMatched {
                    Label("已按证书指纹自动匹配", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.green.opacity(0.14), in: Capsule())
                        .foregroundStyle(.green)
                } else if store.apkMetadata != nil && store.selectedPreset != nil {
                    Text("未找到完全一致的证书指纹，请核对签名")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }

                Spacer()

                Picker("", selection: $store.selectedPresetID) {
                    if store.selectedPresetID == nil {
                        Text("请选择签名预设…").tag(String?.none)
                    }
                    ForEach(store.presets) { preset in
                        Text("\(preset.name) (\(preset.keystoreFileName))")
                            .tag(Optional(preset.id))
                    }
                }
                .labelsHidden()
                .frame(maxWidth: 280)
                .disabled(store.isBuilding || store.presets.isEmpty)
            }

            if let preset = store.selectedPreset {
                HStack(spacing: 12) {
                    Label(preset.keystoreFileName, systemImage: preset.keystoreExists ? "key.fill" : "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(preset.keystoreExists ? Color.secondary : Color.red)

                    Text("Alias: \(preset.keyAlias)")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(isEditingTags ? "收起标签" : "修改标签 (\(store.parsedModifyTags.count))") {
                        withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                            isEditingTags.toggle()
                        }
                    }
                    .buttonStyle(.link)
                    .font(.caption)
                }
            }

            if isEditingTags || !(store.apkMetadata?.channelTags.isEmpty ?? true) {
                HStack(spacing: 8) {
                    Text("替换标签:")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if isEditingTags {
                        TextField("如 UMENG_CHANNEL, GT_INSTALL_CHANNEL", text: $store.modifyTagsText)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption.monospaced())
                            .disabled(store.isBuilding)
                    } else {
                        Text(store.modifyTagsText)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 渠道选择区

    private var channelsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("目标渠道 (\(store.orderedSelectedChannels.count)/\(store.availableChannels.count))", systemImage: "square.grid.2x2")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()

                Spacer()

                Button("全选") { store.selectAllChannels() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(store.isBuilding)

                Button("清空") { store.clearSelectedChannels() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(store.isBuilding)
            }

            LazyVGrid(columns: [GridItem(.adaptive(minimum: 112), spacing: 8)], spacing: 8) {
                ForEach(store.availableChannels, id: \.self) { channel in
                    let isSelected = store.selectedChannels.contains(channel)
                    Button {
                        store.toggleChannel(channel)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                                .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                            Text(channel)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(isSelected ? Color.accentColor.opacity(0.4) : Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(PressableButtonStyle(scale: 0.97))
                    .disabled(store.isBuilding)
                }
            }

            HStack(spacing: 8) {
                TextField("添加自定义渠道（支持逗号分隔，如 ali, baidu）", text: $customChannelInput)
                    .textFieldStyle(.roundedBorder)
                    .font(.callout)
                    .disabled(store.isBuilding)
                    .onSubmit { addCustomChannels() }

                Button("添加") { addCustomChannels() }
                    .buttonStyle(.bordered)
                    .disabled(store.isBuilding || customChannelInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    // MARK: - 输出目录与执行区

    private var outputDirectorySection: some View {
        HStack(spacing: 10) {
            Label("输出目录", systemImage: "folder")
                .font(.subheadline.weight(.semibold))

            Text(store.outputDirectoryURL?.path ?? "选择 APK 后自动生成在同级目录")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer()

            if store.customOutputDirectory {
                Button("恢复默认") { store.resetOutputDirectoryToAPKFolder() }
                    .buttonStyle(.borderless)
                    .font(.caption)
                    .disabled(store.isBuilding)
            }

            Button("更改…") { chooseOutputDirectory() }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(store.isBuilding)
        }
    }

    @ViewBuilder
    private var actionSection: some View {
        if store.isBuilding {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("正在并发输出渠道包…", systemImage: "gearshape.2.fill")
                        .font(.headline)
                        .foregroundStyle(Color.accentColor)
                    Spacer()
                    Text("\(store.completedCount)/\(store.buildItems.count)")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    Button("取消") { store.cancelBuild() }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                ProgressView(value: Double(store.completedCount), total: Double(max(1, store.buildItems.count)))
            }
        } else {
            HStack {
                if let url = store.outputDirectoryURL, FileManager.default.fileExists(atPath: url.path) {
                    Button {
                        store.openOutputDirectory()
                    } label: {
                        Label("打开输出目录", systemImage: "folder")
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button {
                    store.startBuild()
                } label: {
                    Label("一键输出 \(store.orderedSelectedChannels.count) 个渠道包", systemImage: "shippingbox.fill")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!store.canStartBuild)
            }
        }
    }

    // MARK: - 实时结果卡片

    private var buildResultCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader("本次输出结果", systemImage: "list.bullet.rectangle") {
                    HStack(spacing: 8) {
                        if let target = connectedAndroidDevices.first {
                            let label = connectedAndroidDevices.count == 1
                                ? target.displayName
                                : "\(connectedAndroidDevices.count) 台 Android 已连接"
                            Label(label, systemImage: "iphone.gen3")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.green.opacity(0.12), in: Capsule())
                                .foregroundStyle(.green)
                        }
                        if store.succeededCount > 0 {
                            Text("成功 \(store.succeededCount)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                                .monospacedDigit()
                        }
                        if store.failedCount > 0 {
                            Text("失败 \(store.failedCount)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .monospacedDigit()
                        }
                        if let dir = store.outputDirectoryURL, !store.isBuilding {
                            Button("打开文件夹") { store.openOutputDirectory(dir) }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                    }
                }

                ForEach(store.buildItems) { item in
                    buildItemRow(item)
                }
            }
        }
    }

    private func buildItemRow(_ item: ChannelBuildItem) -> some View {
        HStack(spacing: 10) {
            statusIcon(for: item.status)

            Text(item.channel)
                .font(.system(.callout, design: .rounded).weight(.semibold))
                .frame(minWidth: 92, alignment: .leading)

            switch item.status {
            case .pending:
                Text("等待中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
            case .running(let step):
                Text(step)
                    .font(.caption)
                    .foregroundStyle(Color.accentColor)
                Spacer()
                ProgressView().controlSize(.small)
            case let .succeeded(outputURL, sizeBytes, duration):
                let sizeText = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
                Text("\(outputURL.lastPathComponent) · \(sizeText) · \(String(format: "%.1fs", duration))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("定位") { store.revealInFinder(outputURL) }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                installButton(for: item.channel, outputURL: outputURL)
                if let onSendToPgyer {
                    Button("蒲公英") { onSendToPgyer(outputURL) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            case .failed(let message):
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(2)
                Spacer()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.05))
        )
    }

    @ViewBuilder
    private func installButton(for channel: String, outputURL: URL) -> some View {
        let targets = connectedAndroidDevices
        if store.installingChannel == channel {
            HStack(spacing: 4) {
                ProgressView().controlSize(.small)
                Text("安装中")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
        } else if targets.count > 1 {
            Menu("安装到手机") {
                ForEach(targets, id: \.identifier) { device in
                    Button(device.displayName) {
                        store.installAPK(outputURL, channel: channel, to: device, using: devices)
                    }
                }
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(store.installingChannel != nil)
        } else if let target = targets.first {
            Button("安装到手机") {
                store.installAPK(outputURL, channel: channel, to: target, using: devices)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help("安装并启动到 \(target.displayName)")
            .disabled(store.installingChannel != nil)
        } else {
            Button("安装到手机") {}
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("未检测到已连接的 Android 手机")
                .disabled(true)
        }
    }

    @ViewBuilder
    private func statusIcon(for status: ChannelBuildItem.Status) -> some View {
        switch status {
        case .pending:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
        case .running:
            Image(systemName: "arrow.triangle.2.circlepath")
                .foregroundStyle(Color.accentColor)
        case .succeeded:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }

    // MARK: - 历史记录卡片

    private var historyCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader("最近打包记录", systemImage: "clock.arrow.circlepath") {
                    Button("清空") { isConfirmingClearHistory = true }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }

                ForEach(store.recentRecords) { record in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(record.apkName)
                                    .font(.callout.weight(.semibold))
                                    .lineLimit(1)
                                Text(record.presetName)
                                    .font(.caption2.weight(.medium))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.12), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                            Text("\(record.succeededCount) 成功\(record.failedCount > 0 ? " · \(record.failedCount) 失败" : "") · \(String(format: "%.1fs", record.durationSeconds)) · \(record.createdAt.formatted(date: .abbreviated, time: .shortened))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        Spacer()
                        Button("打开目录") {
                            store.openOutputDirectory(record.outputDirectoryURL)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    private var dropOverlay: some View {
        RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 6]))
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(.regularMaterial)
                    .opacity(0.85)
            )
            .overlay {
                VStack(spacing: 10) {
                    Image(systemName: "arrow.down.doc.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(Color.accentColor)
                    Text("松开以加载 APK 并匹配签名")
                        .font(.headline)
                }
            }
            .padding(20)
    }

    // MARK: - 面板选择辅助

    private func addCustomChannels() {
        store.addCustomChannel(customChannelInput)
        customChannelInput = ""
    }

    private func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.message = "选择包含 AXMLEditor3.jar 与签名配置的 module_multi_channel 目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            store.setWorkspaceURL(url)
        }
    }

    private func chooseAPKFile() {
        let panel = NSOpenPanel()
        panel.message = "选择需要输出多渠道包的 APK 文件"
        panel.allowedContentTypes = [UTType(filenameExtension: "apk") ?? .data]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            store.selectAPK(url)
        }
    }

    private func chooseOutputDirectory() {
        let panel = NSOpenPanel()
        panel.message = "选择渠道包输出目录"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            store.setOutputDirectory(url)
        }
    }
}
