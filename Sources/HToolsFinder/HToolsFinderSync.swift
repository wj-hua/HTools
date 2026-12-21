import AppKit
import FinderMenuKit
import FinderSync

/// Finder 右键菜单扩展：新建文件、拷贝路径、在指定应用中打开。
/// 菜单内容由主 App 的“右键菜单”页配置，每次右键时重新读取。
///
/// 注意：菜单项的 representedObject 不会跨进程保留（Finder 持有菜单副本），
/// 所以点击时重新获取选中项，并用 tag（菜单项的索引）识别应用和模板。
/// 文件操作交给主 App 执行（见 FinderMenuRequest）。
@objc(HToolsFinderSync)
final class HToolsFinderSync: FIFinderSync {
    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = [URL(fileURLWithPath: "/")]
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        let config = FinderMenuConfigStore.load()
        guard !Self.selectedTargets.isEmpty else { return nil }

        let menu = NSMenu(title: "")

        if menuKind == .contextualMenuForContainer, config.showNewFile, !config.templates.isEmpty {
            let submenu = NSMenu(title: "新建文件")
            for (index, template) in config.templates.enumerated() {
                submenu.addItem(makeItem(template.fileName, action: #selector(newFile(_:)), tag: index))
            }
            let parent = NSMenuItem(title: "新建文件", action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: "doc.badge.plus", accessibilityDescription: nil)
            parent.submenu = submenu
            menu.addItem(parent)
        }

        if config.showCopyPath {
            let item = makeItem("拷贝路径", action: #selector(copyPath(_:)))
            item.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
            menu.addItem(item)
        }

        if config.showChannelPack, Self.selectedAPKURL != nil {
            let item = makeItem("用 HTools 输出渠道包", action: #selector(channelPackAPK(_:)))
            item.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
            menu.addItem(item)
        }

        if config.showPgyerUpload, Self.selectedPgyerPackageURL != nil {
            let item = makeItem("用 HTools 上传蒲公英", action: #selector(uploadToPgyer(_:)))
            item.image = NSImage(systemSymbolName: "paperplane", accessibilityDescription: nil)
            menu.addItem(item)
        }

        for (index, app) in OpenWithApp.all.enumerated() where config.openApps.contains(app.bundleID) {
            guard let appURL = OpenWithApp.url(of: app) else { continue }
            let item = makeItem("在 \(app.name) 打开", action: #selector(openInApp(_:)), tag: index)
            item.image = NSWorkspace.shared.icon(forFile: appURL.path)
            item.image?.size = NSSize(width: 16, height: 16)
            menu.addItem(item)
        }

        return menu.items.isEmpty ? nil : menu
    }

    private func makeItem(_ title: String, action: Selector, tag: Int = 0) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.tag = tag
        return item
    }

    /// 当前选中的项目；没有选中时为右键所在的文件夹。
    private static var selectedTargets: [URL] {
        let controller = FIFinderSyncController.default()
        let selected = controller.selectedItemURLs() ?? []
        return selected.isEmpty ? [controller.targetedURL()].compactMap { $0 } : selected
    }

    private static var selectedAPKURL: URL? {
        (FIFinderSyncController.default().selectedItemURLs() ?? [])
            .first { $0.pathExtension.lowercased() == "apk" }
    }

    private static var selectedPgyerPackageURL: URL? {
        (FIFinderSyncController.default().selectedItemURLs() ?? [])
            .first { FinderMenuRequest.pgyerSupportedExtensions.contains($0.pathExtension.lowercased()) }
    }

    /// 扩展位于 HTools.app/Contents/PlugIns，助手位于 HTools.app/Contents/Library，主 App 位于上三级目录。
    /// 普通文件操作交给助手（无界面）；渠道打包和蒲公英上传直接打开主 App。
    private static let helperURL = Bundle.main.bundleURL
        .deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "Library/HToolsFinderHelper.app")

    private static let mainAppURL = Bundle.main.bundleURL
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func send(_ request: FinderMenuRequest) {
        guard let url = request.url else { return }
        NSWorkspace.shared.open([url], withApplicationAt: Self.helperURL, configuration: NSWorkspace.OpenConfiguration())
    }

    private func sendToMainApp(_ request: FinderMenuRequest) {
        guard let url = request.url else { return }
        NSWorkspace.shared.open([url], withApplicationAt: Self.mainAppURL, configuration: NSWorkspace.OpenConfiguration())
    }

    @objc private func copyPath(_ sender: NSMenuItem) {
        let paths = Self.selectedTargets.map(\.path)
        guard !paths.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(paths.joined(separator: "\n"), forType: .string)
    }

    @objc private func channelPackAPK(_ sender: NSMenuItem) {
        guard let apkURL = Self.selectedAPKURL else { return }
        sendToMainApp(.channelPack(apkURL: apkURL))
    }

    @objc private func uploadToPgyer(_ sender: NSMenuItem) {
        guard let fileURL = Self.selectedPgyerPackageURL else { return }
        sendToMainApp(.pgyerUpload(fileURL: fileURL))
    }

    @objc private func openInApp(_ sender: NSMenuItem) {
        let apps = OpenWithApp.all
        guard apps.indices.contains(sender.tag) else { return }
        send(.openApp(bundleID: apps[sender.tag].bundleID, urls: Self.selectedTargets))
    }

    @objc private func newFile(_ sender: NSMenuItem) {
        let templates = FinderMenuConfigStore.load().templates
        guard templates.indices.contains(sender.tag),
              let directory = FIFinderSyncController.default().targetedURL()
        else { return }
        send(.newFile(directory: directory, template: templates[sender.tag]))
    }
}
