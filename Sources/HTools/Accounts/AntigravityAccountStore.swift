import Foundation

@MainActor
final class AntigravityAccountStore: ObservableObject {
    enum BusyAction: Equatable {
        case saving
        case terminatingAgyProcesses
        case switching(String)
        case refreshingCurrentQuota
        case refreshingAllQuotas(current: Int, total: Int, accountName: String)
    }

    enum PendingActionKind: Equatable {
        case switchAccount(name: String)
        case refreshAllQuotas
    }

    struct PendingActionConfirmation: Identifiable, Equatable {
        let id = UUID()
        let action: PendingActionKind
        let sessionCount: Int
        let totalProcessCount: Int

        private var processSummary: String {
            if sessionCount > 0 {
                return "\(sessionCount) 个运行中的 agy 会话"
            }
            return "\(totalProcessCount) 个运行中的 agy 进程"
        }

        var title: String {
            "检测到 \(processSummary)"
        }

        var terminateAndContinueLabel: String {
            switch action {
            case .switchAccount: "结束旧会话并切换"
            case .refreshAllQuotas: "结束旧会话并刷新"
            }
        }

        var message: String {
            switch action {
            case .switchAccount(let name):
                return "切换至「\(name)」前，建议先结束旧 agy 进程。旧进程每小时自动续期时会将原账号写回钥匙串，导致账号被意外切回。"
            case .refreshAllQuotas:
                return "刷新全部配额会依次将各账号临时写入钥匙串。建议先结束旧 agy 进程，避免续期或并发读取时互相覆盖账号。"
            }
        }
    }

    @Published private(set) var accounts: [AntigravityAccount] = []
    @Published private(set) var currentEmail: String?
    @Published private(set) var currentExpiry: Date?
    @Published private(set) var currentHasRefreshToken = false
    @Published private(set) var currentQuota: AccountQuotaSnapshot?
    @Published private(set) var currentQuotaError: String?
    @Published private(set) var runningAgySessionCount = 0
    @Published private(set) var busyAction: BusyAction?
    @Published private(set) var pendingConfirmation: PendingActionConfirmation?
    @Published private(set) var isRefreshing = false
    @Published var smartStrategy: SmartPickStrategy = .maxQuota
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    /// 结束旧 agy 进程后的回调，用于同步刷新侧边栏进程监控角标。
    var onAgyProcessesTerminated: (() -> Void)?

    var isBusy: Bool { busyAction != nil }

    var isAgyAvailable: Bool {
        Self.locateAgyExecutable() != nil
    }

    /// 钥匙串条目的服务名与账号名，由 antigravity CLI 固定使用。
    private static let keychainService = "gemini"
    private static let keychainAccount = "antigravity"
    private static let keyringPrefix = "go-keyring-base64:"

    private static var securityURL: URL { URL(fileURLWithPath: "/usr/bin/security") }
    private static var homeURL: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// 与命令行工具 agy-acct 共用的快照目录，两边可以互相切换。
    static var storeURL: URL {
        homeURL.appendingPathComponent(".agy/accounts", isDirectory: true)
    }

    /// 扩展元数据（配额缓存、最近使用时间），独立存放以避免破坏 `.kc` 原格式。
    private static var metadataURL: URL {
        storeURL.appendingPathComponent("metadata.json")
    }

    private static var fallbackTokenURL: URL {
        homeURL.appendingPathComponent(".gemini/jetski-standalone-oauth-token")
    }

    private static var cliTokenURL: URL {
        homeURL.appendingPathComponent(".gemini/antigravity-cli/antigravity-oauth-token")
    }

    private var lastStateRefreshAt: Date?

    var currentAccountName: String? {
        guard let currentEmail else { return nil }
        return accounts.first { $0.email == currentEmail }?.name
    }

    var currentAccount: AntigravityAccount? {
        guard let currentEmail else { return nil }
        return accounts.first { $0.email == currentEmail }
    }

    /// 供菜单栏与前台恢复调用：短时间内不重复扫钥匙串，需要时顺便静默刷新过期的当前账号配额。
    func refreshIfStale(autoFetchQuota: Bool = true) {
        if let last = lastStateRefreshAt, Date().timeIntervalSince(last) < 15, currentEmail != nil {
            if autoFetchQuota, !isBusy, pendingConfirmation == nil, shouldAutoFetchCurrentQuota {
                Task { await refreshCurrentQuota(silent: true) }
            }
            return
        }
        Task { await refresh(autoFetchQuota: autoFetchQuota) }
    }

    private var shouldAutoFetchCurrentQuota: Bool {
        guard currentEmail != nil, isAgyAvailable else { return false }
        guard let quota = currentQuota else { return true }
        return quota.isStale(threshold: 5 * 60)
    }

    func refresh(autoFetchQuota: Bool = false) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let metadata = Self.loadMetadata()
        let blob = await Self.readBlob()
        if let blob, let credential = Self.decode(blob) {
            currentEmail = credential.email
            currentExpiry = credential.expiry
            currentHasRefreshToken = credential.hasRefreshToken
            if let email = credential.email {
                currentQuota = metadata[email]?.quota
                currentQuotaError = metadata[email]?.lastError
            } else {
                currentQuota = nil
                currentQuotaError = nil
            }
            errorMessage = nil
        } else {
            currentEmail = nil
            currentExpiry = nil
            currentHasRefreshToken = false
            currentQuota = nil
            currentQuotaError = nil
        }
        accounts = Self.loadSnapshots(metadata: metadata)
        runningAgySessionCount = await Self.countRunningAgySessions()
        lastStateRefreshAt = Date()

        if autoFetchQuota, !isBusy, pendingConfirmation == nil, shouldAutoFetchCurrentQuota {
            await refreshCurrentQuota(silent: true)
        }
    }

    /// 把当前登录的账号保存成快照，快照名自动取邮箱前缀（如 example）。
    /// 同一邮箱重复保存会更新已有快照，不会产生重复项。
    func saveCurrent() async {
        guard !isBusy else { return }
        guard let blob = await Self.readBlob() else {
            errorMessage = "钥匙串里没有 agy 的登录凭据，请先在 agy 里登录。"
            return
        }
        guard let credential = Self.decode(blob) else {
            errorMessage = "无法解析当前凭据。"
            return
        }
        let existing = Self.loadSnapshots(metadata: Self.loadMetadata())
        guard let email = credential.email, let name = Self.snapshotName(for: email, existing: existing) else {
            errorMessage = "当前凭据缺少邮箱信息，无法自动命名，请在 agy 里重新登录。"
            return
        }

        busyAction = .saving
        defer { busyAction = nil }
        do {
            try Self.saveSnapshot(blob: blob, named: name)
            var metadata = Self.loadMetadata()
            var entry = metadata[email] ?? AccountMetadata()
            entry.lastUsedAt = Date()
            metadata[email] = entry
            Self.saveMetadata(metadata)

            statusMessage = "已保存 \(name)（\(email)）"
            errorMessage = nil
            await refresh(autoFetchQuota: true)
        } catch {
            errorMessage = "保存失败：\(error.localizedDescription)"
        }
    }

    /// 请求切号：若检测到旧 agy 进程运行中则弹出确认，返回 true 表示已弹出确认弹窗。
    @discardableResult
    func requestSwitchAccount(to name: String) async -> Bool {
        guard !isBusy, pendingConfirmation == nil else { return false }
        let url = Self.storeURL.appendingPathComponent("\(name).kc")
        guard let blob = try? String(contentsOf: url, encoding: .utf8) else {
            errorMessage = "找不到快照 \(name)。"
            return false
        }
        guard Self.decode(blob) != nil else {
            errorMessage = "快照 \(name) 已损坏。"
            return false
        }
        return await runOrConfirm(.switchAccount(name: name))
    }

    /// 请求轮换到列表中的下一个账号（与 `agy-acct next` 行为一致）。
    @discardableResult
    func requestSwitchToNext() async -> Bool {
        guard !isBusy, pendingConfirmation == nil, accounts.count > 1 else { return false }
        let nextIndex: Int
        if let currentIndex = accounts.firstIndex(where: { $0.email == currentEmail }) {
            nextIndex = (currentIndex + 1) % accounts.count
        } else {
            nextIndex = 0
        }
        return await requestSwitchAccount(to: accounts[nextIndex].name)
    }

    /// 请求按智能选号策略切换到最优账号。
    @discardableResult
    func requestSmartSwitch(strategy: SmartPickStrategy? = nil) async -> Bool {
        guard !isBusy, pendingConfirmation == nil else { return false }
        let activeStrategy = strategy ?? smartStrategy

        guard let target = recommendedAccount(strategy: activeStrategy) else {
            statusMessage = accounts.count <= 1 ? "至少保存 2 个账号才能智能切换" : "没有可切换的可用账号"
            return false
        }
        return await requestSwitchAccount(to: target.name)
    }

    /// 请求刷新全部账号配额：若有已保存快照且检测到旧 agy 进程运行中，先弹窗确认。
    @discardableResult
    func requestRefreshAllQuotas() async -> Bool {
        guard !isBusy, pendingConfirmation == nil else { return false }
        guard Self.locateAgyExecutable() != nil else {
            errorMessage = "未找到 agy 命令（已检查 ~/.local/bin/agy 与 PATH）。"
            return false
        }
        let snapshotList = Self.loadSnapshots(metadata: Self.loadMetadata())
        guard !snapshotList.isEmpty else {
            await refreshCurrentQuota(silent: false)
            return false
        }
        return await runOrConfirm(.refreshAllQuotas)
    }

    private func runOrConfirm(_ action: PendingActionKind) async -> Bool {
        let counts = await Self.scanAgyProcessCounts()
        runningAgySessionCount = counts.sessions
        guard !isBusy, pendingConfirmation == nil else { return false }

        if counts.total > 0 {
            pendingConfirmation = PendingActionConfirmation(
                action: action,
                sessionCount: counts.sessions,
                totalProcessCount: counts.total
            )
            return true
        }

        await perform(action)
        return false
    }

    func execute(_ confirmation: PendingActionConfirmation, terminateOldProcesses: Bool) async {
        if pendingConfirmation?.id == confirmation.id {
            pendingConfirmation = nil
        }
        guard !isBusy else { return }

        if terminateOldProcesses {
            busyAction = .terminatingAgyProcesses
            let terminationError = await Task.detached(priority: .userInitiated) {
                await ProcessMonitor.terminateAllProcesses(for: .agy)
            }.value
            runningAgySessionCount = await Self.countRunningAgySessions()
            onAgyProcessesTerminated?()
            busyAction = nil

            if let terminationError {
                errorMessage = "结束旧 agy 进程失败，已取消操作：\n\(terminationError)"
                return
            }
        }

        await perform(confirmation.action)
    }

    func cancelPendingConfirmation() {
        pendingConfirmation = nil
    }

    private func perform(_ action: PendingActionKind) async {
        switch action {
        case .switchAccount(let name):
            await switchAccount(to: name)
        case .refreshAllQuotas:
            await refreshAllQuotas()
        }
    }

    private func switchAccount(to name: String) async {
        guard !isBusy else { return }
        let url = Self.storeURL.appendingPathComponent("\(name).kc")
        guard let blob = try? String(contentsOf: url, encoding: .utf8) else {
            errorMessage = "找不到快照 \(name)。"
            return
        }
        guard let credential = Self.decode(blob) else {
            errorMessage = "快照 \(name) 已损坏。"
            return
        }

        busyAction = .switching(name)
        defer { busyAction = nil }
        // 切走之前先把当前账号刷新过的 token 写回它自己的快照，避免续期丢失。
        await Self.syncCurrentBack()
        let written = await Self.writeBlob(blob)
        guard written else {
            errorMessage = "写入钥匙串失败，可能需要在弹出的授权里允许 security 访问。"
            return
        }
        Self.writeFileCredentials(credential)

        if let email = credential.email {
            var metadata = Self.loadMetadata()
            var entry = metadata[email] ?? AccountMetadata()
            entry.lastUsedAt = Date()
            metadata[email] = entry
            Self.saveMetadata(metadata)
        }

        let sessions = await Self.countRunningAgySessions()
        runningAgySessionCount = sessions
        let suffix = sessions > 0 ? "（\(sessions) 个运行中会话需重开生效）" : ""
        statusMessage = "已切到 \(name)（\(credential.email ?? "未知邮箱")）\(suffix)"
        errorMessage = nil

        await refresh(autoFetchQuota: false)
        // 切过去后顺手拉一次新账号的实时配额并回写可能续期过的 token。
        if isAgyAvailable {
            busyAction = nil
            await refreshCurrentQuota(silent: true)
        }
    }

    /// 根据指定策略挑选最佳目标账号（排除当前正在使用的账号）。
    func recommendedAccount(strategy: SmartPickStrategy? = nil) -> AntigravityAccount? {
        let strategy = strategy ?? smartStrategy
        let candidates = accounts.filter { $0.email != currentEmail && !$0.needsRelogin }
        guard !candidates.isEmpty else { return nil }
        let now = Date()

        switch strategy {
        case .maxQuota:
            return candidates.max { lhs, rhs in
                let lEff = lhs.effectivePercentage ?? -1
                let rEff = rhs.effectivePercentage ?? -1
                if lEff != rEff { return lEff < rEff }

                let lWeekly = lhs.quota?.weeklyPercentage ?? -1
                let rWeekly = rhs.quota?.weeklyPercentage ?? -1
                if lWeekly != rWeekly { return lWeekly < rWeekly }

                let lUsed = lhs.lastUsedAt ?? .distantPast
                let rUsed = rhs.lastUsedAt ?? .distantPast
                return lUsed > rUsed
            }

        case .expiringSoon:
            let usable = candidates.filter { ($0.effectivePercentage ?? 1) > 5 }
            let poolCandidates = usable.isEmpty ? candidates : usable
            return poolCandidates.min { lhs, rhs in
                let lReset = lhs.quota?.earliestResetDate(relativeTo: now) ?? .distantFuture
                let rReset = rhs.quota?.earliestResetDate(relativeTo: now) ?? .distantFuture
                if lReset != rReset { return lReset < rReset }

                let lEff = lhs.effectivePercentage ?? -1
                let rEff = rhs.effectivePercentage ?? -1
                return lEff > rEff
            }

        case .leastUsed:
            return candidates.min { lhs, rhs in
                let lUsed = lhs.lastUsedAt ?? .distantPast
                let rUsed = rhs.lastUsedAt ?? .distantPast
                if lUsed != rUsed { return lUsed < rUsed }

                let lEff = lhs.effectivePercentage ?? -1
                let rEff = rhs.effectivePercentage ?? -1
                return lEff > rEff
            }
        }
    }

    /// 查询当前活跃账号的实时配额（调用官方 `agy usage --json`）。
    func refreshCurrentQuota(silent: Bool = false) async {
        guard !isBusy else { return }
        guard let email = currentEmail else {
            if !silent { errorMessage = "当前未检测到登录凭据。" }
            return
        }
        guard let agyURL = Self.locateAgyExecutable() else {
            if !silent { errorMessage = "未找到 agy 命令（已检查 ~/.local/bin/agy 与 PATH）。" }
            return
        }

        busyAction = .refreshingCurrentQuota
        defer { busyAction = nil }

        var metadata = Self.loadMetadata()
        var entry = metadata[email] ?? AccountMetadata()

        switch await Self.fetchUsageSnapshot(agyURL: agyURL) {
        case .success(let snapshot):
            entry.quota = snapshot
            entry.lastError = nil
            metadata[email] = entry
            Self.saveMetadata(metadata)
            // agy usage 可能顺手续期了 access_token，同步回写快照。
            await Self.syncCurrentBack()
            currentQuota = snapshot
            currentQuotaError = nil
            if !silent {
                statusMessage = "已更新当前账号配额"
            }
        case .failure(let error):
            entry.lastError = error.localizedDescription
            metadata[email] = entry
            Self.saveMetadata(metadata)
            currentQuotaError = error.localizedDescription
            if !silent {
                errorMessage = "配额查询失败：\(error.localizedDescription)"
            }
        }

        let updatedBlob = await Self.readBlob()
        if let updatedBlob, let cred = Self.decode(updatedBlob) {
            currentExpiry = cred.expiry
            currentHasRefreshToken = cred.hasRefreshToken
        }
        accounts = Self.loadSnapshots(metadata: metadata)
        runningAgySessionCount = await Self.countRunningAgySessions()
    }

    /// 串行遍历所有已保存快照查询实时配额：
    /// 逐个临时写入钥匙串 -> 跑 `agy usage --json`（顺便续期过期 token 并写回 `.kc`）-> 结束后恢复原当前账号。
    private func refreshAllQuotas() async {
        guard !isBusy else { return }
        guard let agyURL = Self.locateAgyExecutable() else {
            errorMessage = "未找到 agy 命令（已检查 ~/.local/bin/agy 与 PATH）。"
            return
        }

        let metadataAtStart = Self.loadMetadata()
        let snapshotList = Self.loadSnapshots(metadata: metadataAtStart)
        guard !snapshotList.isEmpty else {
            await refreshCurrentQuota(silent: false)
            return
        }

        let originalBlob = await Self.readBlob()
        let originalCredential = originalBlob.flatMap(Self.decode)
        let originalEmail = originalCredential?.email

        // 先把当前活跃账号的最新 token 同步回快照。
        await Self.syncCurrentBack()

        // 当前账号排第一位，减少一次无谓的钥匙串切换。
        let ordered = snapshotList.sorted { lhs, rhs in
            let lhsIsCurrent = lhs.email == originalEmail
            let rhsIsCurrent = rhs.email == originalEmail
            if lhsIsCurrent != rhsIsCurrent { return lhsIsCurrent }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }

        var metadata = metadataAtStart
        var updatedOriginalBlob: String?
        var successCount = 0
        var failureCount = 0

        defer {
            busyAction = nil
        }

        for (index, account) in ordered.enumerated() {
            busyAction = .refreshingAllQuotas(
                current: index + 1,
                total: ordered.count,
                accountName: account.name
            )

            let url = Self.storeURL.appendingPathComponent("\(account.name).kc")
            guard let blob = try? String(contentsOf: url, encoding: .utf8),
                  let credential = Self.decode(blob)
            else {
                failureCount += 1
                continue
            }

            // 若不是当前已在钥匙串里的账号，则临时切入该账号。
            let needsSwap = !(index == 0 && account.email == originalEmail)
            if needsSwap {
                guard await Self.writeBlob(blob) else {
                    failureCount += 1
                    continue
                }
                Self.writeFileCredentials(credential)
            }

            var entry = metadata[account.email] ?? AccountMetadata()
            switch await Self.fetchUsageSnapshot(agyURL: agyURL) {
            case .success(let snapshot):
                entry.quota = snapshot
                entry.lastError = nil
                successCount += 1
            case .failure(let error):
                entry.lastError = error.localizedDescription
                failureCount += 1
            }
            metadata[account.email] = entry
            Self.saveMetadata(metadata)

            // 若 agy 在查询配额时续期了 access_token，把最新凭据安全写回对应快照。
            if let latestBlob = await Self.readBlob(),
               let latestCred = Self.decode(latestBlob),
               latestCred.email == account.email
            {
                try? Self.saveSnapshot(blob: latestBlob, named: account.name)
                if account.email == originalEmail {
                    updatedOriginalBlob = latestBlob
                }
            }

            // 每查完一个就刷新列表，用户可实时看到进度落地。
            accounts = Self.loadSnapshots(metadata: metadata)
            if account.email == originalEmail {
                currentQuota = entry.quota
                currentQuotaError = entry.lastError
            }
        }

        // 无论中途是否部分失败，必须把钥匙串与兜底文件恢复为原活跃账号。
        if let restoreBlob = updatedOriginalBlob ?? originalBlob {
            _ = await Self.writeBlob(restoreBlob)
            if let restoreCred = Self.decode(restoreBlob) {
                Self.writeFileCredentials(restoreCred)
            }
        }

        busyAction = nil
        await refresh(autoFetchQuota: false)

        if failureCount == 0 {
            statusMessage = "已刷新全部 \(successCount) 个账号配额"
        } else {
            statusMessage = "配额刷新完成：成功 \(successCount) 个，失败 \(failureCount) 个"
        }
    }

    func delete(name: String) {
        let targetEmail = accounts.first { $0.name == name }?.email
        let url = Self.storeURL.appendingPathComponent("\(name).kc")
        try? FileManager.default.removeItem(at: url)

        let remaining = Self.loadSnapshots(metadata: Self.loadMetadata())
        if let targetEmail, !remaining.contains(where: { $0.email == targetEmail }) {
            var metadata = Self.loadMetadata()
            metadata.removeValue(forKey: targetEmail)
            Self.saveMetadata(metadata)
        }

        statusMessage = "已删除 \(name)"
        accounts = Self.loadSnapshots(metadata: Self.loadMetadata())
    }

    // MARK: - 钥匙串读写（走 /usr/bin/security -i stdin，避免 token 出现在进程命令行）

    private static func readBlob() async -> String? {
        let result = await CommandRunner.run(
            executable: securityURL,
            arguments: ["find-generic-password", "-s", keychainService, "-a", keychainAccount, "-w"],
            timeout: .seconds(15)
        )
        guard result.status == 0 else { return nil }
        let blob = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return blob.isEmpty ? nil : blob
    }

    private static func writeBlob(_ blob: String) async -> Bool {
        let escaped = blob
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let command = "add-generic-password -U -s \"\(keychainService)\" -a \"\(keychainAccount)\" -w \"\(escaped)\"\n"
        let result = await CommandRunner.run(
            executable: securityURL,
            arguments: ["-i"],
            standardInput: Data(command.utf8),
            timeout: .seconds(15)
        )
        return result.status == 0
    }

    /// 把钥匙串里最新的凭据写回同邮箱的快照。
    private static func syncCurrentBack() async {
        guard let blob = await readBlob(), let credential = decode(blob),
              let email = credential.email else { return }
        for account in loadSnapshots(metadata: [:]) where account.email == email {
            try? saveSnapshot(blob: blob, named: account.name)
        }
    }

    private static func saveSnapshot(blob: String, named name: String) throws {
        try FileManager.default.createDirectory(
            at: storeURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let url = storeURL.appendingPathComponent("\(name).kc")
        try blob.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// 兜底副本与 CLI 凭据文件与钥匙串保持一致，命令行读到的账号不会打架。
    private static func writeFileCredentials(_ credential: Credential) {
        var payload: [String: Any] = [:]
        if let token = credential.raw["token"] {
            payload["token"] = token
        }
        payload["auth_method"] = credential.raw["auth_method"] ?? "consumer"
        if let email = credential.email {
            payload["id_token_email"] = email
        }
        if let idToken = credential.raw["id_token"] {
            payload["id_token"] = idToken
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]) else { return }

        writeSecureFile(data: data, to: fallbackTokenURL)

        let cliDir = cliTokenURL.deletingLastPathComponent()
        if FileManager.default.fileExists(atPath: cliDir.path) {
            writeSecureFile(data: data, to: cliTokenURL)
        }
    }

    private static func writeSecureFile(data: Data, to url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    // MARK: - agy usage --json 配额查询

    private enum QuotaFetchError: LocalizedError {
        case commandFailed(String)
        case invalidPayload

        var errorDescription: String? {
            switch self {
            case .commandFailed(let detail): detail
            case .invalidPayload: "无法解析 agy usage 返回的数据"
            }
        }
    }

    private struct AgyUsageEnvelope: Decodable {
        let status: String?
        let command: CommandPayload?

        struct CommandPayload: Decodable {
            let data: UsageData?
        }

        struct UsageData: Decodable {
            let groups: [Group]?
        }

        struct Group: Decodable {
            let name: String
            let buckets: [Bucket]?
        }

        struct Bucket: Decodable {
            let id: String
            let window: String
            let remainingFraction: Double
            let resetTime: String?

            enum CodingKeys: String, CodingKey {
                case id
                case window
                case remainingFraction = "remaining_fraction"
                case resetTime = "reset_time"
            }
        }
    }

    private static func locateAgyExecutable() -> URL? {
        var candidates: [URL] = [
            homeURL.appendingPathComponent(".local/bin/agy"),
            URL(fileURLWithPath: "/opt/homebrew/bin/agy"),
            URL(fileURLWithPath: "/usr/local/bin/agy"),
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                candidates.append(URL(fileURLWithPath: String(dir)).appendingPathComponent("agy"))
            }
        }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    private static func fetchUsageSnapshot(agyURL: URL) async -> Result<AccountQuotaSnapshot, QuotaFetchError> {
        let extraPath = [
            homeURL.appendingPathComponent(".local/bin").path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
        ].joined(separator: ":")

        let result = await CommandRunner.run(
            executable: agyURL,
            arguments: ["usage", "--json"],
            environment: ["PATH": extraPath],
            timeout: .seconds(25)
        )

        guard result.status == 0 else {
            let message = result.combinedText.isEmpty ? "agy usage 退出码 \(result.status)" : result.combinedText
            return .failure(.commandFailed(String(message.prefix(160))))
        }

        guard let snapshot = parseUsageJSON(result.stdout) else {
            return .failure(.invalidPayload)
        }
        return .success(snapshot)
    }

    private static func parseUsageJSON(_ rawData: Data) -> AccountQuotaSnapshot? {
        let text = String(decoding: rawData, as: UTF8.self)
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}") else {
            return nil
        }
        let slice = Data(text[start...end].utf8)
        guard let envelope = try? JSONDecoder().decode(AgyUsageEnvelope.self, from: slice),
              let groups = envelope.command?.data?.groups
        else { return nil }

        var fiveHour: QuotaBucket?
        var weekly: QuotaBucket?

        for group in groups {
            let lowerName = group.name.lowercased()
            let isGeminiGroup = lowerName.contains("gemini")

            for raw in group.buckets ?? [] {
                let lowerID = raw.id.lowercased()
                guard isGeminiGroup || lowerID.hasPrefix("gemini-") else { continue }

                let resetDate = raw.resetTime.flatMap(parseValidResetDate)
                let bucket = QuotaBucket(
                    id: raw.id,
                    window: raw.window,
                    remainingFraction: raw.remainingFraction,
                    resetTime: resetDate
                )

                let is5h = raw.window.lowercased() == "5h" || lowerID.hasSuffix("-5h")
                let isWeekly = raw.window.lowercased() == "weekly" || lowerID.hasSuffix("-weekly")
                if is5h { fiveHour = bucket }
                if isWeekly { weekly = bucket }
            }
        }

        let snapshot = AccountQuotaSnapshot(
            fetchedAt: Date(),
            fiveHour: fiveHour,
            weekly: weekly
        )
        return snapshot.hasAnyData ? snapshot : nil
    }

    /// 过滤 `agy usage` 在未消耗桶上返回的 Unix 纪元零点（1970-01-01）。
    private static func parseValidResetDate(_ text: String) -> Date? {
        guard let date = parseDate(text), date.timeIntervalSince1970 > 86_400 else {
            return nil
        }
        return date
    }

    private static func scanAgyProcessCounts() async -> (sessions: Int, total: Int) {
        await Task.detached(priority: .utility) {
            let items = ProcessMonitor.scanProcesses().filter { $0.tool == .agy }
            return (sessions: items.filter(\.isMain).count, total: items.count)
        }.value
    }

    private static func countRunningAgySessions() async -> Int {
        await scanAgyProcessCounts().sessions
    }

    // MARK: - 元数据持久化

    private static func loadMetadata() -> [String: AccountMetadata] {
        guard let data = try? Data(contentsOf: metadataURL) else { return [:] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([String: AccountMetadata].self, from: data)) ?? [:]
    }

    private static func saveMetadata(_ metadata: [String: AccountMetadata]) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(metadata) else { return }
        try? FileManager.default.createDirectory(
            at: storeURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? data.write(to: metadataURL, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: metadataURL.path)
    }

    // MARK: - 快照解析

    struct Credential {
        let email: String?
        let expiry: Date?
        let hasRefreshToken: Bool
        let raw: [String: Any]
    }

    static func decode(_ blob: String) -> Credential? {
        let body = blob.hasPrefix(keyringPrefix) ? String(blob.dropFirst(keyringPrefix.count)) : blob
        guard let data = Data(base64Encoded: body),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        let token = json["token"] as? [String: Any]
        let refreshToken = token?["refresh_token"] as? String
        return Credential(
            email: json["id_token_email"] as? String,
            expiry: (token?["expiry"] as? String).flatMap(parseDate),
            hasRefreshToken: !(refreshToken ?? "").isEmpty,
            raw: json
        )
    }

    private static func parseDate(_ text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }

    private static func loadSnapshots(metadata: [String: AccountMetadata]) -> [AntigravityAccount] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: storeURL, includingPropertiesForKeys: nil) else {
            return []
        }
        return entries
            .filter { $0.pathExtension == "kc" }
            .compactMap { url -> AntigravityAccount? in
                guard let blob = try? String(contentsOf: url, encoding: .utf8),
                      let credential = decode(blob)
                else { return nil }
                let email = credential.email ?? "未知邮箱"
                let meta = metadata[email]
                return AntigravityAccount(
                    name: url.deletingPathExtension().lastPathComponent,
                    email: email,
                    expiry: credential.expiry,
                    hasRefreshToken: credential.hasRefreshToken,
                    quota: meta?.quota,
                    lastUsedAt: meta?.lastUsedAt,
                    lastError: meta?.lastError
                )
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// 邮箱前缀作为快照名；同名但不同邮箱时追加序号，避免覆盖别人的快照。
    private static func snapshotName(for email: String, existing: [AntigravityAccount]) -> String? {
        if let matched = existing.first(where: { $0.email == email }) {
            return matched.name
        }
        let base = sanitized(String(email.prefix(while: { $0 != "@" })))
        guard !base.isEmpty else { return nil }
        let taken = Set(existing.map(\.name))
        var candidate = base
        var index = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(index)"
            index += 1
        }
        return candidate
    }

    /// 只保留文件名安全字符，避免快照名带路径分隔符。
    private static func sanitized(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let filtered = String(trimmed.unicodeScalars.filter { allowed.contains($0) })
        return String(filtered.prefix(40))
    }
}
