import Foundation

/// 智能选号策略（参考 Antigravity Manager 的 Smart Pick）。
enum SmartPickStrategy: String, CaseIterable, Identifiable, Codable, Hashable {
    case maxQuota
    case expiringSoon
    case leastUsed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .maxQuota: "余量最高"
        case .expiringSoon: "临近重置"
        case .leastUsed: "最久未用"
        }
    }

    var systemImage: String {
        switch self {
        case .maxQuota: "battery.100percent"
        case .expiringSoon: "clock.arrow.circlepath"
        case .leastUsed: "arrow.triangle.2.circlepath"
        }
    }

    var summary: String {
        switch self {
        case .maxQuota: "优先切换到当前配额最充足的账号"
        case .expiringSoon: "有余量且最快刷新的优先，最大化利用即将重置的额度"
        case .leastUsed: "按最近使用时间轮换，均衡消耗多个账号"
        }
    }
}

/// 单个时间窗口（5 小时或每周）的剩余配额快照。
struct QuotaBucket: Codable, Hashable, Sendable {
    let id: String
    let window: String
    let remainingFraction: Double
    let resetTime: Date?

    var percentage: Int {
        Int((min(max(remainingFraction, 0), 1) * 100).rounded())
    }

    var isExhausted: Bool {
        percentage <= 0
    }

    /// 距离重置的简洁中文倒计时；未消耗或已过期时返回 nil。
    func resetCountdownText(relativeTo now: Date = Date()) -> String? {
        guard let resetTime else { return nil }
        let remaining = resetTime.timeIntervalSince(now)
        guard remaining > 60 else { return nil }

        let totalMinutes = Int(remaining / 60)
        let days = totalMinutes / (24 * 60)
        let hours = (totalMinutes % (24 * 60)) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)天\(hours)小时后重置" : "\(days)天后重置"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)小时\(minutes)分后重置" : "\(hours)小时后重置"
        }
        return "\(minutes)分钟后重置"
    }
}

/// 单个账号通过 `agy usage --json` 拉取的 Gemini 双窗口（5h / weekly）配额快照。
struct AccountQuotaSnapshot: Codable, Hashable, Sendable {
    let fetchedAt: Date
    let fiveHour: QuotaBucket?
    let weekly: QuotaBucket?

    enum CodingKeys: String, CodingKey {
        case fetchedAt
        case fiveHour = "geminiFiveHour"
        case weekly = "geminiWeekly"
    }

    var hasAnyData: Bool {
        fiveHour != nil || weekly != nil
    }

    /// 有效可用余量：取 5h 和 weekly 中的短板（任一归零即无法继续调用）。
    var effectivePercentage: Int? {
        switch (fiveHour, weekly) {
        case let (f?, w?): return min(f.percentage, w.percentage)
        case let (f?, nil): return f.percentage
        case let (nil, w?): return w.percentage
        case (nil, nil): return nil
        }
    }

    var weeklyPercentage: Int? {
        weekly?.percentage
    }

    /// 最早的未来重置时间（用于“临近重置优先”策略）。
    func earliestResetDate(relativeTo now: Date = Date()) -> Date? {
        [fiveHour?.resetTime, weekly?.resetTime]
            .compactMap { $0 }
            .filter { $0 > now }
            .min()
    }

    var isExhausted: Bool {
        (effectivePercentage ?? 100) <= 0
    }

    func isStale(threshold: TimeInterval = 5 * 60, relativeTo now: Date = Date()) -> Bool {
        now.timeIntervalSince(fetchedAt) >= threshold
    }

    func updatedText(relativeTo now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(fetchedAt)))
        if elapsed < 60 { return "刚刚更新" }
        if elapsed < 3600 { return "\(elapsed / 60) 分钟前更新" }
        if elapsed < 86400 { return "\(elapsed / 3600) 小时前更新" }
        return "\(elapsed / 86400) 天前更新"
    }
}

/// 独立存放于 `~/.agy/accounts/metadata.json` 的扩展元数据，不影响 `.kc` 快照与 `agy-acct` 互通。
struct AccountMetadata: Codable, Hashable, Sendable {
    var quota: AccountQuotaSnapshot?
    var lastUsedAt: Date?
    var lastError: String?
}

/// 一条 agy 账号快照的展示信息。凭据本体是 `~/.agy/accounts/<名称>.kc`，
/// 内容与 macOS 钥匙串 `gemini/antigravity` 里的值完全一致（go-keyring-base64 编码）。
struct AntigravityAccount: Identifiable, Hashable {
    let name: String
    let email: String
    let expiry: Date?
    let hasRefreshToken: Bool
    let quota: AccountQuotaSnapshot?
    let lastUsedAt: Date?
    let lastError: String?

    var id: String { name }

    var expiryText: String {
        guard let expiry else { return "有效期未知" }
        return expiry.formatted(date: .abbreviated, time: .shortened)
    }

    /// access_token 过期不代表掉线：agy 会用 refresh_token 自动续期。
    var isExpired: Bool {
        guard let expiry else { return false }
        return expiry < Date()
    }

    /// 缺少 refresh_token 且 access_token 已过期，才是真正需要重新登录。
    var needsRelogin: Bool {
        isExpired && !hasRefreshToken
    }

    var effectivePercentage: Int? {
        quota?.effectivePercentage
    }
}
