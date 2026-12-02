import AppKit
import FinderMenuKit
import SwiftUI

/// 多端工作区根目录。
struct GitWorkspaceRoot: Identifiable, Codable, Equatable, Hashable {
    var id: UUID
    var path: String

    init(id: UUID = UUID(), path: String) {
        self.id = id
        self.path = URL(fileURLWithPath: path).standardizedFileURL.path
    }

    var name: String {
        let last = URL(fileURLWithPath: path).lastPathComponent
        return last.isEmpty ? path : last
    }

    var displayPath: String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}

/// 根据仓库内项目文件推断的端类型，仅作视觉标识。
enum GitPlatformKind: String, Sendable, Equatable {
    case ios
    case android
    case harmony
    case web
    case swift
    case generic

    var label: String {
        switch self {
        case .ios: return "iOS"
        case .android: return "Android"
        case .harmony: return "鸿蒙"
        case .web: return "Web"
        case .swift: return "Swift"
        case .generic: return "Git"
        }
    }

    var systemImage: String {
        switch self {
        case .ios: return "apple.logo"
        case .android: return "smartphone"
        case .harmony: return "hexagon"
        case .web: return "globe"
        case .swift: return "swift"
        case .generic: return "folder"
        }
    }

    /// 自定义矢量图标（替代不够贴切的通用 SF Symbol）。
    var logoImage: Image? {
        switch self {
        case .android:
            return Image(nsImage: GitPlatformLogoCache.android)
                .renderingMode(.template)
                .resizable()
        case .ios, .harmony, .web, .swift, .generic:
            return nil
        }
    }

    var tint: Color {
        switch self {
        case .ios: return .blue
        case .android: return .green
        case .harmony: return .orange
        case .web: return .purple
        case .swift: return .orange
        case .generic: return .secondary
        }
    }
}

private enum GitPlatformLogoCache {
    static let android: NSImage = {
        let svg = #"""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" width="64" height="64" fill="black" fill-rule="evenodd">
          <g transform="translate(0, 0.25)">
            <path d="M3.5 8C2.67 8 2 8.67 2 9.5v6c0 .83.67 1.5 1.5 1.5S5 16.33 5 15.5v-6C5 8.67 4.33 8 3.5 8zm17 0c-.83 0-1.5.67-1.5 1.5v6c0 .83.67 1.5 1.5 1.5s1.5-.67 1.5-1.5v-6c0-.83-.67-1.5-1.5-1.5z"/>
            <path d="M6 17.5c0 .55.45 1 1 1h1v3c0 .83.67 1.5 1.5 1.5S11 22.33 11 21.5v-3h2v3c0 .83.67 1.5 1.5 1.5s1.5-.67 1.5-1.5v-3h1c.55 0 1-.45 1-1V8H6v9.5z"/>
            <path d="M15.53 2.16l1.3-1.3c.2-.2.2-.51 0-.71-.2-.2-.51-.2-.71 0l-1.48 1.48C13.85 1.23 12.95 1 12 1c-.96 0-1.86.23-2.66.63L7.85.15c-.2-.2-.51-.2-.71 0-.2.2-.2.51 0 .71l1.31 1.31C6.97 3.26 6 5.01 6 7h12c0-1.99-.97-3.75-2.47-4.84zM9.5 5.15a.75.75 0 110-1.5.75.75 0 010 1.5zm5 0a.75.75 0 110-1.5.75.75 0 010 1.5z"/>
          </g>
        </svg>
        """#
        let image = NSImage(data: Data(svg.utf8))
            ?? NSImage(systemSymbolName: "smartphone", accessibilityDescription: nil)!
        image.isTemplate = true
        return image
    }()
}

/// 单个仓库的工作区状态快照。
struct GitRepoStatus: Equatable, Sendable {
    var branch: String
    var isDetachedHead: Bool
    var upstream: String?
    var ahead: Int
    var behind: Int
    var stagedCount: Int
    var modifiedCount: Int
    var untrackedCount: Int
    var hasConflicts: Bool
    var isShallow: Bool
    var isSingleBranch: Bool
    var lastCommitHash: String?
    var lastCommitRelativeTime: String?
    var lastCommitSummary: String?

    var trackedChangeCount: Int { stagedCount + modifiedCount }
    var isCleanTracked: Bool { trackedChangeCount == 0 && !hasConflicts }

    static let empty = GitRepoStatus(
        branch: "HEAD",
        isDetachedHead: false,
        upstream: nil,
        ahead: 0,
        behind: 0,
        stagedCount: 0,
        modifiedCount: 0,
        untrackedCount: 0,
        hasConflicts: false,
        isShallow: false,
        isSingleBranch: false,
        lastCommitHash: nil,
        lastCommitRelativeTime: nil,
        lastCommitSummary: nil
    )
}

/// 工作区下发现的单个 Git 仓库。
struct GitRepo: Identifiable, Equatable, Sendable {
    var id: String { path }
    let name: String
    let path: String
    let relativePath: String
    let platform: GitPlatformKind
    var status: GitRepoStatus
}

/// 分支信息（本地或远程）。
struct GitBranch: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    /// 传给 git 或展示用的完整短名，例如 `feat/login` 或 `origin/feat/login`。
    let name: String
    /// 去掉远程前缀后的分支名，例如 `feat/login`。
    let shortName: String
    /// 远端名（如 `origin`）；本地分支为 nil。
    let remoteName: String?
    let isCurrent: Bool
    /// 来自 `git ls-remote`、尚未拉入本地 `refs/remotes` 的远端分支（常见于单分支浅克隆仓库）。
    let isRemoteOnlyFromLsRemote: Bool
    let commitDateRelative: String?

    var isRemote: Bool { remoteName != nil }
}

/// 提交记录摘要。
struct GitCommit: Identifiable, Equatable, Hashable, Sendable {
    var id: String { hash }
    let hash: String
    let shortHash: String
    let author: String
    let relativeDate: String
    let isoDate: String
    let subject: String
    let decorations: [String]
}

/// 提交中单个文件的变更统计。
struct GitCommitFileChange: Identifiable, Equatable, Sendable {
    var id: String { "\(status):\(path)" }
    let status: String
    let path: String
    let additions: Int?
    let deletions: Int?

    var statusColor: Color {
        switch status.prefix(1) {
        case "A": return .green
        case "D": return .red
        case "R", "C": return .purple
        default: return .orange
        }
    }

    var statusLabel: String {
        switch status.prefix(1) {
        case "A": return "A"
        case "D": return "D"
        case "R": return "R"
        case "C": return "C"
        default: return "M"
        }
    }
}

/// 单条提交的完整详情。
struct GitCommitDetail: Equatable, Sendable {
    let commit: GitCommit
    let body: String
    let files: [GitCommitFileChange]
    let diff: String
    let isDiffTruncated: Bool
}

/// 单个仓库的瞬时操作状态。
enum RepoOperationState: Equatable {
    case idle
    case fetching
    case pulling
    case switching(String)
    case deepening
    case error(String)

    var isBusy: Bool {
        switch self {
        case .fetching, .pulling, .switching, .deepening:
            return true
        case .idle, .error:
            return false
        }
    }

    var busyLabel: String? {
        switch self {
        case .fetching: return "正在 Fetch…"
        case .pulling: return "正在 Pull…"
        case .switching(let branch): return "正在切换到 \(branch)…"
        case .deepening: return "正在拉取更早历史…"
        case .idle, .error: return nil
        }
    }

    var errorMessage: String? {
        if case .error(let message) = self { return message }
        return nil
    }
}

/// 拉取策略。
enum GitPullStrategy: String, CaseIterable, Identifiable {
    case defaultConfig = "default"
    case ffOnly = "ff-only"
    case rebase = "rebase"
    case rebaseAutostash = "rebase-autostash"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .defaultConfig: return "默认（跟随 Git 配置）"
        case .ffOnly: return "仅快进（--ff-only）"
        case .rebase: return "变基（--rebase）"
        case .rebaseAutostash: return "变基并暂存（--rebase --autostash）"
        }
    }

    var gitArguments: [String] {
        switch self {
        case .defaultConfig: return ["pull"]
        case .ffOnly: return ["pull", "--ff-only"]
        case .rebase: return ["pull", "--rebase"]
        case .rebaseAutostash: return ["pull", "--rebase", "--autostash"]
        }
    }
}

/// 工作区有已跟踪修改时，切换分支前的确认请求。
struct PendingBranchSwitch: Identifiable, Equatable {
    let id = UUID()
    let repo: GitRepo
    let targetBranch: GitBranch
}

/// 仓库可打开的外部应用（整合常用 IDE 与终端）。
struct GitExternalApp: Identifiable, Equatable {
    var id: String { bundleID }
    let bundleID: String
    let name: String
    let url: URL

    static func installedApps() -> [GitExternalApp] {
        let candidates: [(bundleID: String, name: String)] = [
            ("com.apple.Terminal", "Terminal"),
            ("com.googlecode.iterm2", "iTerm2"),
            ("com.apple.dt.Xcode", "Xcode"),
            ("com.google.android.studio", "Android Studio"),
            ("com.huawei.deveco.studio", "DevEco Studio"),
            ("com.microsoft.VSCode", "VS Code"),
            ("com.todesktop.230313mzl4w4u92", "Cursor"),
            ("com.mino.hcode", "HCode"),
            ("com.sublimetext.4", "Sublime Text"),
        ]

        var result: [GitExternalApp] = []
        var seen = Set<String>()

        if let localHcodePath = FinderMenuConfigStore.load().localHcodePath,
           !localHcodePath.isEmpty,
           FileManager.default.fileExists(atPath: localHcodePath) {
            let localURL = URL(fileURLWithPath: localHcodePath)
            result.append(GitExternalApp(bundleID: "com.mino.hcode.local", name: "Local HCode", url: localURL))
            seen.insert("com.mino.hcode.local")
        }

        // 优先把默认列表按顺序匹配
        for item in candidates where !seen.contains(item.bundleID) {
            if let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.bundleID) {
                result.append(GitExternalApp(bundleID: item.bundleID, name: item.name, url: appURL))
                seen.insert(item.bundleID)
            }
        }
        return result
    }
}
