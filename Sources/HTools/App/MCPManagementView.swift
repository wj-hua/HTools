import SwiftUI

/// GUI 和由客户端启动的 MCP 进程使用同一个固定的偏好设置域。
enum MCPSettings {
    private static let defaults = UserDefaults(suiteName: "com.mino.HTools.MCP")!
    private static let toolPrefix = "disabled."
    private static let groupPrefix = "groupDisabled."

    static func isGroupEnabled(_ group: MCPToolGroup) -> Bool {
        defaults.synchronize()
        return !defaults.bool(forKey: groupPrefix + group.rawValue)
    }

    static func setGroupEnabled(_ enabled: Bool, for group: MCPToolGroup) {
        defaults.set(!enabled, forKey: groupPrefix + group.rawValue)
        defaults.synchronize()
    }

    static func isSingleToolEnabled(_ name: String) -> Bool {
        let canonical = MCPToolGroup.canonicalToolName(name)
        defaults.synchronize()
        return !defaults.bool(forKey: toolPrefix + canonical)
    }

    static func isEnabled(_ name: String) -> Bool {
        let canonical = MCPToolGroup.canonicalToolName(name)
        if let group = MCPToolGroup.group(for: canonical), !isGroupEnabled(group) {
            return false
        }
        return isSingleToolEnabled(canonical)
    }

    static func setEnabled(_ enabled: Bool, for name: String) {
        let canonical = MCPToolGroup.canonicalToolName(name)
        defaults.set(!enabled, forKey: toolPrefix + canonical)
        defaults.synchronize()
    }
}

/// 工具元数据，包含展示名、图标、视觉色系与参数提示；分组统一来自 `MCPToolGroup`。
private struct ToolMeta {
    let name: String
    let displayName: String
    let icon: String
    let tint: Color
    let returnType: String
    let paramSummary: String?

    static func meta(for name: String) -> ToolMeta {
        switch name {
        case "get_token_usage":
            return ToolMeta(
                name: name,
                displayName: "Token 用量查询",
                icon: "chart.bar.xaxis",
                tint: .blue,
                returnType: "JSON 统计",
                paramSummary: "period: today | week | month | total (默认 today)"
            )
        case "list_ai_processes":
            return ToolMeta(
                name: name,
                displayName: "AI 进程监控",
                icon: "memorychip",
                tint: .purple,
                returnType: "JSON 列表",
                paramSummary: "无参数 (返回当前用户各 AI 进程及内存)"
            )
        case "list_tasks":
            return ToolMeta(
                name: name,
                displayName: "任务清单查询",
                icon: "checklist",
                tint: .green,
                returnType: "JSON 数组",
                paramSummary: "status: all | pending | completed (默认 all)"
            )
        case "list_devices":
            return ToolMeta(
                name: name,
                displayName: "调试设备列表",
                icon: "iphone.gen3",
                tint: .teal,
                returnType: "JSON 列表",
                paramSummary: "无参数 (列出 ADB 和 HDC 在线设备)"
            )
        case "get_device_info":
            return ToolMeta(
                name: name,
                displayName: "设备硬件信息",
                icon: "info.circle",
                tint: .cyan,
                returnType: "JSON 详情",
                paramSummary: "deviceId: 设备 ID (多设备时必填)"
            )
        case "get_foreground_app":
            return ToolMeta(
                name: name,
                displayName: "当前前台应用",
                icon: "app.badge",
                tint: .indigo,
                returnType: "JSON 包名",
                paramSummary: "deviceId: 设备 ID (多设备时必填)"
            )
        case "capture_device_screen":
            return ToolMeta(
                name: name,
                displayName: "手机屏幕截图",
                icon: "camera.viewfinder",
                tint: .pink,
                returnType: "图片或路径 JSON",
                paramSummary: "deviceId, outputPath, maxDimension (128-4096), format, quality, returnImage"
            )
        case "get_logcat":
            return ToolMeta(
                name: name,
                displayName: "设备日志",
                icon: "doc.text.magnifyingglass",
                tint: .orange,
                returnType: "日志文本",
                paramSummary: "packageName, level, keyword, lines (默认 200), crashOnly"
            )
        case "upload_to_pgyer":
            return ToolMeta(
                name: name,
                displayName: "蒲公英安装包上传",
                icon: "arrow.up.circle",
                tint: .orange,
                returnType: "JSON 构建信息",
                paramSummary: "filePath (必填), updateDescription, installType, password, apiKey"
            )
        case "build_channel_apks":
            return ToolMeta(
                name: name,
                displayName: "APK 多渠道打包",
                icon: "shippingbox",
                tint: .green,
                returnType: "JSON 渠道产物列表",
                paramSummary: "filePath (必填), preset, workspacePath, channels, modifyTags, outputDir"
            )
        case "list_stetho_targets":
            return ToolMeta(
                name: name,
                displayName: "Stetho 应用列表",
                icon: "network",
                tint: .blue,
                returnType: "JSON 列表",
                paramSummary: "deviceId: 设备 ID (多设备时必填)"
            )
        case "capture_stetho_requests":
            return ToolMeta(
                name: name,
                displayName: "即时抓包",
                icon: "record.circle",
                tint: .teal,
                returnType: "JSON 请求与正文",
                paramSummary: "processName, duration (默认 10s), includeBody, urlFilter"
            )
        case "start_stetho_capture":
            return ToolMeta(
                name: name,
                displayName: "启动后台抓包",
                icon: "play.circle",
                tint: .green,
                returnType: "JSON 会话状态",
                paramSummary: "processName, autoStopSeconds (默认 120s), deviceId"
            )
        case "get_stetho_requests":
            return ToolMeta(
                name: name,
                displayName: "查询抓包请求",
                icon: "magnifyingglass.circle",
                tint: .indigo,
                returnType: "JSON 摘要或详情",
                paramSummary: "requestId, urlFilter, statusFilter, includeBody, limit, clear"
            )
        case "stop_stetho_capture":
            return ToolMeta(
                name: name,
                displayName: "停止后台抓包",
                icon: "stop.circle",
                tint: .red,
                returnType: "JSON 统计",
                paramSummary: "无参数 (停止会话并释放资源)"
            )
        default:
            return ToolMeta(
                name: name,
                displayName: name,
                icon: "wrench.and.screwdriver",
                tint: .secondary,
                returnType: "JSON",
                paramSummary: nil
            )
        }
    }
}

private enum ClientGroupPreset: String, CaseIterable, Identifiable {
    case followGUI = "跟随开关"
    case debug = "仅设备调试"
    case local = "仅本机/打包"

    var id: String { rawValue }

    var groupArgument: String? {
        switch self {
        case .followGUI: return nil
        case .debug: return "--mcp-groups=debug"
        case .local: return "--mcp-groups=local"
        }
    }

    var cliArgs: [String] {
        if let groupArgument {
            return ["--mcp", groupArgument]
        }
        return ["--mcp"]
    }
}

private enum ConfigFormat: String, CaseIterable, Identifiable {
    case fields = "参数字段"
    case json = "JSON 配置"

    var id: String { rawValue }
}

struct MCPManagementView: View {
    @State private var enabled: [String: Bool] = [:]
    @State private var groupEnabled: [MCPToolGroup: Bool] = [:]
    @State private var toastMessage: String?
    @State private var configFormat: ConfigFormat = .fields
    @State private var groupPreset: ClientGroupPreset = .followGUI
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var executablePath: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    }

    private func isGroupOn(_ group: MCPToolGroup) -> Bool {
        groupEnabled[group] ?? MCPSettings.isGroupEnabled(group)
    }

    private func isToolOn(_ name: String) -> Bool {
        enabled[name] ?? MCPSettings.isSingleToolEnabled(name)
    }

    private func isToolEffective(_ name: String) -> Bool {
        if let group = MCPToolGroup.group(for: name), !isGroupOn(group) {
            return false
        }
        return isToolOn(name)
    }

    private var enabledCount: Int {
        HToolsMCP.definitions.filter { def in
            guard let name = def["name"] as? String else { return false }
            return isToolEffective(name)
        }.count
    }

    private var jsonConfig: String {
        let escapedPath = executablePath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let argsJSON = groupPreset.cliArgs.map { "        \"\($0)\"" }.joined(separator: ",\n")
        return """
        {
          "mcpServers": {
            "htools": {
              "command": "\(escapedPath)",
              "args": [
        \(argsJSON)
              ]
            }
          }
        }
        """
    }

    private var groupedDefinitions: [(group: MCPToolGroup, tools: [[String: Any]])] {
        var groups: [MCPToolGroup: [[String: Any]]] = [:]
        for def in HToolsMCP.definitions {
            guard let name = def["name"] as? String,
                  let group = MCPToolGroup.group(for: name) else { continue }
            groups[group, default: []].append(def)
        }
        return MCPToolGroup.allCases.compactMap { group in
            guard let list = groups[group], !list.isEmpty else { return nil }
            return (group: group, tools: list)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                metricsOverview

                connectionCard

                toolsCard
            }
            .padding(20)
            .frame(maxWidth: 760, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("MCP 管理")
        .navigationSubtitle("已开放 \(enabledCount) / \(HToolsMCP.definitions.count) 项工具 · stdio 本机服务")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button {
                        if Pasteboard.copy(jsonConfig) { toastMessage = "已复制 JSON 配置" }
                    } label: {
                        Label("复制完整 JSON 配置", systemImage: "doc.on.doc")
                    }
                    Button {
                        let cmd = "\"\(executablePath)\" \(groupPreset.cliArgs.joined(separator: " "))"
                        if Pasteboard.copy(cmd) { toastMessage = "已复制完整命令行" }
                    } label: {
                        Label("复制完整命令行", systemImage: "terminal")
                    }
                    Divider()
                    Button {
                        if Pasteboard.copy(executablePath) { toastMessage = "已复制可执行文件路径" }
                    } label: {
                        Label("复制可执行文件路径", systemImage: "folder")
                    }
                } label: {
                    Label("复制配置", systemImage: "square.and.arrow.up")
                }
                .help("复制 MCP 客户端配置")
            }
        }
        .onAppear { refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .toast($toastMessage)
    }

    // MARK: - 概览指标

    private var metricsOverview: some View {
        Card {
            HStack(spacing: 0) {
                MetricCell(label: "通讯协议", value: "JSON-RPC 2.0", tint: .blue)
                Divider().frame(height: 30).padding(.horizontal, 14)
                MetricCell(label: "传输通道", value: "stdio 进程", tint: .indigo)
                Divider().frame(height: 30).padding(.horizontal, 14)
                MetricCell(label: "安全权限", value: "严格只读", tint: .green)
                Divider().frame(height: 30).padding(.horizontal, 14)
                MetricCell(
                    label: "开放工具",
                    value: "\(enabledCount) / \(HToolsMCP.definitions.count)",
                    tint: enabledCount > 0 ? .green : .secondary
                )
            }
        }
    }

    // MARK: - 连接配置卡片

    private var connectionCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 12) {
                CardHeader("接入客户端", systemImage: "link") {
                    Picker("格式", selection: $configFormat) {
                        ForEach(ConfigFormat.allCases) { format in
                            Text(format.rawValue).tag(format)
                        }
                    }
                    .pickerStyle(.segmented)
                    .fixedSize()
                }

                Text("在 HCode、Claude Desktop 或 Cursor 等 MCP 客户端中配置服务。支持用 --mcp-groups 按会话覆盖开放分组（如 debug / local / device,network）。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Text("会话分组")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Picker("会话分组", selection: $groupPreset) {
                        ForEach(ClientGroupPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }

                if configFormat == .fields {
                    VStack(alignment: .leading, spacing: 10) {
                        connectionRow(title: "服务名称", value: "htools")
                        connectionRow(title: "执行命令", value: executablePath)
                        connectionRow(title: "启动参数", value: groupPreset.cliArgs.joined(separator: " "))
                    }
                    .padding(.vertical, 2)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("可直接粘贴到 claude_desktop_config.json 或客户端 MCP 配置中：")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                if Pasteboard.copy(jsonConfig) {
                                    toastMessage = "已复制 JSON 配置"
                                }
                            } label: {
                                Label("复制 JSON", systemImage: "doc.on.doc")
                                    .font(.caption.weight(.medium))
                            }
                            .buttonStyle(PressableButtonStyle())
                        }

                        Text(jsonConfig)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                            )
                    }
                    .padding(.vertical, 2)
                }

                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .font(.caption)
                        .padding(.top, 1)
                    Text("首次配置后需新建或重启 AI 会话。若重新构建或清理目录导致路径变动，请更新路径并重启会话。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func connectionRow(title: String, value: String) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(width: 68, alignment: .leading)

            Text(value)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(Color(nsColor: .textBackgroundColor).opacity(0.6))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(Color(nsColor: .separatorColor).opacity(0.4), lineWidth: 0.5)
                )

            Spacer(minLength: 8)

            Button {
                if Pasteboard.copy(value) {
                    toastMessage = "已复制\(title)"
                }
            } label: {
                Label("复制", systemImage: "doc.on.doc")
                    .labelStyle(.iconOnly)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PressableButtonStyle())
            .help("复制\(title)")
        }
    }

    // MARK: - 工具管理卡片

    private var toolsCard: some View {
        Card {
            VStack(alignment: .leading, spacing: 14) {
                CardHeader("开放的工具", systemImage: "wrench.and.screwdriver") {
                    HStack(spacing: 8) {
                        Button("仅开调试") {
                            applyGroupPreset(MCPToolGroup.debugPreset)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)

                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Button("全部开启") {
                            setAllTools(enabled: true)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(enabledCount == HToolsMCP.definitions.count ? Color.secondary : Color.accentColor)
                        .disabled(enabledCount == HToolsMCP.definitions.count)

                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.tertiary)

                        Button("全部关闭") {
                            setAllTools(enabled: false)
                        }
                        .buttonStyle(.plain)
                        .font(.caption)
                        .foregroundStyle(enabledCount == 0 ? Color.secondary : Color.red)
                        .disabled(enabledCount == 0)
                    }
                }

                Text("关闭分组可一键隐藏并停用整组工具，同时保留组内各个工具的独立开关状态；重新连接客户端可刷新工具列表。")
                    .font(.callout)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(groupedDefinitions.enumerated()), id: \.element.group.id) { catIndex, item in
                        if catIndex > 0 {
                            Divider()
                        }

                        let group = item.group
                        let groupOn = isGroupOn(group)
                        let activeInGroup = item.tools.filter { def in
                            guard let name = def["name"] as? String else { return false }
                            return groupOn && isToolOn(name)
                        }.count
                        let anim = reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy

                        VStack(alignment: .leading, spacing: 10) {
                            HStack(alignment: .center, spacing: 8) {
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(group.title)
                                            .font(.callout.weight(.semibold))
                                            .foregroundStyle(groupOn ? .primary : .secondary)

                                        Text(group.rawValue)
                                            .font(.system(size: 10, design: .monospaced))
                                            .foregroundStyle(.tertiary)

                                        Text("\(activeInGroup) / \(item.tools.count)")
                                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                                            .foregroundStyle(groupOn ? Color.accentColor : Color.secondary)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(
                                                Capsule()
                                                    .fill((groupOn ? Color.accentColor : Color.secondary).opacity(0.12))
                                            )
                                    }

                                    Text(group.summary)
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }

                                Spacer(minLength: 8)

                                Toggle("", isOn: Binding(
                                    get: { isGroupOn(group) },
                                    set: { value in
                                        withAnimation(anim) {
                                            groupEnabled[group] = value
                                            MCPSettings.setGroupEnabled(value, for: group)
                                        }
                                    }
                                ))
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .labelsHidden()
                            }
                            .padding(.top, catIndex > 0 ? 2 : 0)

                            VStack(spacing: 8) {
                                ForEach(Array(item.tools.enumerated()), id: \.offset) { _, def in
                                    toolRow(def, groupOn: groupOn)
                                }
                            }
                            .opacity(groupOn ? 1.0 : 0.55)
                        }
                    }
                }

                Divider()
                    .padding(.top, 2)

                HStack(alignment: .center, spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text("安全保障：MCP 服务运行于本机且仅暴露只读查询接口，不修改系统设置或文件。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func toolRow(_ definition: [String: Any], groupOn: Bool) -> some View {
        if let name = definition["name"] as? String,
           let description = definition["description"] as? String {
            let meta = ToolMeta.meta(for: name)
            let isEffectiveOn = groupOn && isToolOn(name)
            let anim = reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy

            HStack(alignment: .top, spacing: 12) {
                IconTile(
                    systemImage: meta.icon,
                    tint: meta.tint,
                    size: 32,
                    isActive: isEffectiveOn
                )

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(meta.displayName)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(isEffectiveOn ? .primary : .secondary)

                        Text(name)
                            .font(.system(size: 11, weight: .regular, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(Color.secondary.opacity(0.1))
                            )

                        Text(meta.returnType)
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(isEffectiveOn ? meta.tint : .secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill((isEffectiveOn ? meta.tint : Color.secondary).opacity(0.12))
                            )
                    }

                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if let params = meta.paramSummary {
                        HStack(spacing: 4) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 9))
                            Text(params)
                                .font(.system(size: 11))
                        }
                        .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 12)

                Toggle("", isOn: Binding(
                    get: { isToolOn(name) },
                    set: { value in
                        withAnimation(anim) {
                            enabled[name] = value
                            MCPSettings.setEnabled(value, for: name)
                        }
                    }
                ))
                .toggleStyle(.switch)
                .labelsHidden()
                .disabled(!groupOn)
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - 操作

    private func applyGroupPreset(_ groups: Set<MCPToolGroup>) {
        let anim = reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy
        withAnimation(anim) {
            for group in MCPToolGroup.allCases {
                let on = groups.contains(group)
                groupEnabled[group] = on
                MCPSettings.setGroupEnabled(on, for: group)
            }
        }
        toastMessage = "已切换为仅设备调试与抓包"
    }

    private func setAllTools(enabled isEnabled: Bool) {
        let anim = reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy
        withAnimation(anim) {
            for group in MCPToolGroup.allCases {
                groupEnabled[group] = isEnabled
                MCPSettings.setGroupEnabled(isEnabled, for: group)
            }
            for definition in HToolsMCP.definitions {
                if let name = definition["name"] as? String {
                    enabled[name] = isEnabled
                    MCPSettings.setEnabled(isEnabled, for: name)
                }
            }
        }
        toastMessage = isEnabled ? "已全部开启" : "已全部关闭"
    }

    private func refresh() {
        for group in MCPToolGroup.allCases {
            groupEnabled[group] = MCPSettings.isGroupEnabled(group)
        }
        for definition in HToolsMCP.definitions {
            if let name = definition["name"] as? String {
                enabled[name] = MCPSettings.isSingleToolEnabled(name)
            }
        }
    }
}
