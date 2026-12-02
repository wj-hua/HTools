import Foundation

/// 对应 `module_multi_channel/param_*.properties` 的一条签名与渠道预设。
struct ChannelSigningPreset: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    let name: String
    let fileURL: URL
    let keystoreURL: URL
    let keystorePassword: String
    let keyAlias: String
    let keyPassword: String
    let channelPlaceholder: String
    let modifyTags: [String]
    let defaultChannels: [String]
    let sampleAPKHint: String?

    var keystoreExists: Bool {
        FileManager.default.fileExists(atPath: keystoreURL.path)
    }

    var keystoreFileName: String {
        keystoreURL.lastPathComponent
    }
}

/// 从输入 APK 中自动解析出的包信息、签名指纹和渠道标签。
struct APKMetadata: Equatable, Sendable {
    let fileURL: URL
    let fileName: String
    let fileSizeBytes: Int64
    let appName: String?
    let packageName: String?
    let versionName: String?
    let versionCode: String?
    let certSHA256: String?
    let certDN: String?
    let channelTags: [String]
    let detectedPlaceholder: String?

    var baseName: String {
        fileURL.deletingPathExtension().lastPathComponent
    }

    var formattedFileSize: String {
        ByteCountFormatter.string(fromByteCount: fileSizeBytes, countStyle: .file)
    }

    var shortFingerprint: String? {
        guard let certSHA256, certSHA256.count >= 16 else { return certSHA256 }
        return "\(certSHA256.prefix(8))…\(certSHA256.suffix(8))"
    }
}

/// 单个渠道包的构建状态。
struct ChannelBuildItem: Identifiable, Equatable, Sendable {
    enum Status: Equatable, Sendable {
        case pending
        case running(step: String)
        case succeeded(outputURL: URL, sizeBytes: Int64, duration: TimeInterval)
        case failed(message: String)
    }

    var id: String { channel }
    let channel: String
    var status: Status = .pending
}

/// 最近一次批量渠道打包记录。
struct ChannelPackRecord: Identifiable, Codable, Equatable {
    let id: UUID
    let apkName: String
    let packageName: String?
    let versionName: String?
    let presetName: String
    let outputDirectoryPath: String
    let channels: [String]
    let succeededCount: Int
    let failedCount: Int
    let durationSeconds: TimeInterval
    let createdAt: Date

    var outputDirectoryURL: URL {
        URL(fileURLWithPath: outputDirectoryPath)
    }
}

enum ChannelPackError: LocalizedError {
    case workspaceNotConfigured
    case invalidWorkspace(String)
    case missingTool(String)
    case invalidAPK(String)
    case missingPreset
    case missingKeystore(String)
    case emptyChannels
    case emptyModifyTags
    case commandFailed(tool: String, detail: String)

    var errorDescription: String? {
        switch self {
        case .workspaceNotConfigured:
            return "请先选择包含 AXMLEditor3.jar 与签名配置的 module_multi_channel 目录。"
        case .invalidWorkspace(let path):
            return "目录无效：未在 \(path) 中找到 common/AXMLEditor3.jar。"
        case .missingTool(let name):
            return "未找到必要工具：\(name)。请确认已安装 Android SDK build-tools 与 JDK。"
        case .invalidAPK(let message):
            return message
        case .missingPreset:
            return "请先选择或匹配签名配置。"
        case .missingKeystore(let path):
            return "找不到签名文件：\(path)"
        case .emptyChannels:
            return "请至少选择一个要输出的渠道。"
        case .emptyModifyTags:
            return "未指定需要替换的渠道 meta-data 标签（如 UMENG_CHANNEL）。"
        case .commandFailed(let tool, let detail):
            return detail.isEmpty ? "\(tool) 执行失败" : "\(tool) 失败：\(detail)"
        }
    }
}
