import FinderMenuKit
import SwiftUI

enum AppSection: String, CaseIterable, Identifiable {
    case tokens
    case processes
    case mcp
    case accounts
    case snippets
    case cloudClipboard
    case snip
    case translate
    case tasks
    case gitWorkspace
    case finderMenu
    case devices
    case cooler
    case channelPack
    case distribution
    case sleep

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tokens: return "Token 用量"
        case .processes: return "进程与内存"
        case .mcp: return "MCP 管理"
        case .accounts: return "Google 账号"
        case .snippets: return "常用文本"
        case .cloudClipboard: return "跨设备粘贴板"
        case .snip: return "截图"
        case .translate: return "翻译"
        case .tasks: return "任务清单"
        case .gitWorkspace: return "多仓 Git"
        case .finderMenu: return "右键菜单"
        case .devices: return "手机调试"
        case .cooler: return "散热背夹"
        case .channelPack: return "渠道打包"
        case .distribution: return "蒲公英分发"
        case .sleep: return "防止休眠"
        }
    }

    var systemImage: String {
        switch self {
        case .tokens: return "chart.bar.xaxis"
        case .processes: return "memorychip"
        case .mcp: return "point.3.connected.trianglepath.dotted"
        case .accounts: return "person.crop.circle.badge.checkmark"
        case .snippets: return "text.quote"
        case .cloudClipboard: return "doc.on.clipboard"
        case .snip: return "camera.viewfinder"
        case .translate: return "translate"
        case .tasks: return "checklist"
        case .gitWorkspace: return "arrow.triangle.branch"
        case .finderMenu: return "cursorarrow.click.2"
        case .devices: return "iphone.gen3"
        case .cooler: return "fan"
        case .channelPack: return "shippingbox"
        case .distribution: return "paperplane"
        case .sleep: return "moon.zzz"
        }
    }
}

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("selectedSection") private var selection: AppSection = .tokens
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        NavigationSplitView {
            SidebarView(
                selection: $selection,
                processMonitor: model.processMonitor,
                taskStore: model.taskStore,
                gitWorkspace: model.gitWorkspace,
                snip: model.snip,
                devices: model.devices
            )
            .navigationSplitViewColumnWidth(min: 190, ideal: 210, max: 260)
        } detail: {
            detail
                .frame(minWidth: 640, minHeight: 480)
        }
        .onAppear {
            model.openMainWindow = { openWindow(id: "main") }
        }
        .onOpenURL { url in
            if let request = FinderMenuRequest(url: url), case .channelPack(let apkURL) = request {
                model.openChannelPack(apkURL: apkURL)
            } else if url.isFileURL && url.pathExtension.lowercased() == "apk" {
                model.openChannelPack(apkURL: url)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch selection {
        case .tokens:
            TokenUsageView(store: model.usageStore)
        case .processes:
            ProcessesView(monitor: model.processMonitor)
        case .mcp:
            MCPManagementView()
        case .accounts:
            AccountsView(store: model.antigravityAccounts)
        case .snippets:
            SnippetsView(store: model.pasteStore)
        case .cloudClipboard:
            CloudClipboardView(store: model.cloudClipboard)
        case .snip:
            SnipView(snip: model.snip)
        case .translate:
            TranslateView(translator: model.translator, snip: model.snip)
        case .tasks:
            TasksView(store: model.taskStore)
        case .gitWorkspace:
            GitWorkspaceView(store: model.gitWorkspace)
        case .finderMenu:
            FinderMenuView()
        case .devices:
            DevicesView()
        case .cooler:
            CoolerView(cooler: model.cooler)
        case .channelPack:
            ChannelPackView(store: model.channelPacker) { apkURL in
                model.pgyerUploader.fileURL = apkURL
                selection = .distribution
            }
        case .distribution:
            DistributionView(uploader: model.pgyerUploader)
        case .sleep:
            SleepView()
        }
    }
}

private struct SidebarView: View {
    @Binding var selection: AppSection
    @ObservedObject var processMonitor: ProcessMonitor
    @ObservedObject var taskStore: TaskStore
    @ObservedObject var gitWorkspace: GitWorkspaceStore
    @ObservedObject var snip: SnipController
    @ObservedObject var devices: DeviceController

    var body: some View {
        List(selection: Binding(get: { selection }, set: { if let value = $0 { selection = value } })) {
            Section("AI 编码") {
                row(.tokens)
                row(.processes, badge: processMonitor.totalProcessCount)
                row(.mcp)
                row(.accounts)
            }
            Section("效率") {
                row(.snippets)
                row(.cloudClipboard)
                row(.snip, badge: snip.pins.count)
                row(.translate)
                row(.tasks, badge: taskStore.pendingCount)
                row(.gitWorkspace, badge: gitWorkspace.totalBehindCount)
                row(.finderMenu)
                row(.sleep)
            }
            Section("移动设备") {
                row(.devices, badge: devices.connectedCount)
                row(.cooler)
                row(.channelPack)
                row(.distribution)
            }
        }
    }

    /// `.tag` 必须是行视图最外层的修饰符：若在它外面再套 `.badge`，
    /// List 找不到选中值，点击该行不会切换页面。
    private func row(_ section: AppSection, badge: Int = 0) -> some View {
        Label(section.title, systemImage: section.systemImage)
            .badge(badge)
            .tag(section)
    }
}
