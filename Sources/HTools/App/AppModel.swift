import AppKit
import Combine
import FinderMenuKit

/// 整个 App 共享的服务实例。三个工具原本各自是独立的菜单栏 App，
/// 现在由这里统一创建，主窗口和 ⌥Space 快速粘贴面板共用同一份数据。
@MainActor
final class AppModel: ObservableObject {
    // Token 用量 / 进程
    let usageStore = UsageStore()
    let processMonitor = ProcessMonitor()

    // Google 账号（antigravity CLI 多账号切换）
    let antigravityAccounts = AntigravityAccountStore()

    // 常用文本
    let pasteStore = PasteItemStore()
    let pasteService = SystemPasteService()
    let clipboardViewModel: ClipboardViewModel
    private var panelController: PanelController?
    private var hotKeyController: GlobalHotKeyController?
    @Published private(set) var isHotKeyRegistered = false
    @Published private(set) var isAccessibilityTrusted = false

    // 任务清单
    let taskStore = TaskStore()
    let cloudClipboard = CloudClipboardStore()

    // 设备
    let devices = DeviceController()
    let pgyerUploader = PgyerUploader()
    let channelPacker = ChannelPackStore()
    let cooler = CoolerController()

    // 截图与贴图
    let snip = SnipController()

    // 翻译
    let translator = TranslateController()

    // 多仓 Git 管理
    let gitWorkspace = GitWorkspaceStore()

    /// 由主窗口注入；关闭主窗口后仍可用来重新打开它。
    var openMainWindow: (() -> Void)?

    init() {
        clipboardViewModel = ClipboardViewModel(store: pasteStore, pasteService: pasteService)
        snip.onTranslate = { [weak self] image in self?.translate(image) }
        antigravityAccounts.onAgyProcessesTerminated = { [weak self] in
            self?.processMonitor.refresh()
        }
    }

    /// 切换到指定页面并把主窗口带到前台。
    private func activateSection(_ section: AppSection) {
        UserDefaults.standard.set(section.rawValue, forKey: "selectedSection")
        NSApp.unhide(nil)
        openMainWindow?()
        NSApp.activate()
    }

    /// 截图翻译：切到翻译页并带到前台，识别结果和译文直接显示在页面上。
    func translate(_ image: CGImage) {
        activateSection(.translate)
        translator.recognize(image)
    }

    /// 渠道打包：切到渠道打包页并载入指定 APK。
    func openChannelPack(apkURL: URL) {
        activateSection(.channelPack)
        if channelPacker.apkURL != apkURL {
            channelPacker.selectAPK(apkURL)
        }
    }

    /// 蒲公英分发：切到蒲公英分发页并载入指定安装包（APK / IPA / HAP）。
    func openPgyerUpload(fileURL: URL) {
        activateSection(.distribution)
        guard !pgyerUploader.isUploading else {
            pgyerUploader.errorMessage = "当前正在上传安装包，请等待完成后再更换文件。"
            return
        }
        guard PgyerService.supportedExtensions.contains(fileURL.pathExtension.lowercased()) else {
            pgyerUploader.errorMessage = PgyerError.unsupportedFile(fileURL.lastPathComponent).errorDescription
            return
        }
        pgyerUploader.fileURL = fileURL
    }

    /// 处理外部打开的 URL（`htools-app://finder/...` 或直接拖入/打开的 `.apk` 文件）。
    @discardableResult
    func handleOpenURL(_ url: URL) -> Bool {
        if let request = FinderMenuRequest(url: url) {
            switch request {
            case .channelPack(let apkURL):
                openChannelPack(apkURL: apkURL)
                return true
            case .pgyerUpload(let fileURL):
                openPgyerUpload(fileURL: fileURL)
                return true
            case .newFile, .openApp:
                return false
            }
        }
        if url.isFileURL && url.pathExtension.lowercased() == "apk" {
            openChannelPack(apkURL: url)
            return true
        }
        return false
    }

    func start() {
        panelController = PanelController(viewModel: clipboardViewModel)

        let hotKey = GlobalHotKeyController()
        hotKey.onHotKey = { [weak self] in
            self?.panelController?.toggle()
        }
        isHotKeyRegistered = hotKey.register()
        hotKeyController = hotKey

        snip.start()

        refreshAccessibilityStatus()
        cloudClipboard.start()
        usageStore.refresh()
        processMonitor.startMonitoring(interval: ProcessMonitor.backgroundInterval)
    }

    func showQuickPastePanel() {
        panelController?.show()
    }

    func refreshAccessibilityStatus() {
        isAccessibilityTrusted = pasteService.isAccessibilityTrusted()
    }

    func requestAccessibilityPermission() {
        pasteService.requestAccessibilityPermission()
        pasteService.openAccessibilitySettings()
    }
}
