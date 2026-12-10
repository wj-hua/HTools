import AppKit
import SwiftUI

/// Google 账号页：管理 antigravity CLI（agy）的多个 Gemini 账号。
///
/// 凭据存在登录钥匙串里且只有一格，所以“切号”就是把某个快照整份写回钥匙串。
/// 配额通过官方 `agy usage --json` 查询并缓存在 `~/.agy/accounts/metadata.json`。
struct AccountsView: View {
    @ObservedObject var store: AntigravityAccountStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pendingDeletion: AntigravityAccount?
    @State private var isActionConfirmPresented = false
    @State private var showNotes = false

    private var statusBinding: Binding<String?> {
        Binding(get: { store.statusMessage }, set: { store.statusMessage = $0 })
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })
    }

    private var actionConfirmBinding: Binding<Bool> {
        Binding(
            get: { isActionConfirmPresented && store.pendingConfirmation != nil },
            set: { newValue in
                isActionConfirmPresented = newValue
                if !newValue {
                    store.cancelPendingConfirmation()
                }
            }
        )
    }

    private var navigationSubtitle: String {
        if store.busyAction == .terminatingAgyProcesses {
            return "正在结束旧 agy 会话…"
        }
        let countText = "共 \(store.accounts.count) 个快照"
        if let name = store.currentAccountName {
            return "当前使用 \(name) · \(countText)"
        }
        if let email = store.currentEmail {
            return "当前登录 \(email)（未保存）· \(countText)"
        }
        return "未检测到登录凭据 · \(countText)"
    }

    private var isSaving: Bool {
        store.busyAction == .saving
    }

    private var isRefreshingCurrentQuota: Bool {
        store.busyAction == .refreshingCurrentQuota
    }

    private var batchRefreshProgress: (current: Int, total: Int, accountName: String)? {
        if case let .refreshingAllQuotas(current, total, name) = store.busyAction {
            return (current, total, name)
        }
        return nil
    }

    private var recommendedTarget: AntigravityAccount? {
        store.recommendedAccount()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                currentCard
                listCard
                notesDisclosure
            }
            .padding(20)
            .frame(maxWidth: 780, alignment: .leading)
            .frame(maxWidth: .infinity)
            .adaptiveAnimation(Motion.standard, value: store.accounts, reduceMotion: reduceMotion)
            .adaptiveAnimation(Motion.standard, value: store.currentEmail, reduceMotion: reduceMotion)
            .adaptiveAnimation(Motion.standard, value: store.currentQuota, reduceMotion: reduceMotion)
        }
        .navigationTitle("Google 账号")
        .navigationSubtitle(navigationSubtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await store.refresh(autoFetchQuota: true) }
                } label: {
                    Label("刷新", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, options: .repeating, isActive: store.isRefreshing || isRefreshingCurrentQuota)
                }
                .disabled(store.isRefreshing || store.isBusy)
                .help("重新读取钥匙串状态并刷新当前账号配额")
                .keyboardShortcut("r", modifiers: .command)
            }
        }
        .task { await store.refresh(autoFetchQuota: true) }
        .onAppear {
            if store.pendingConfirmation != nil {
                Task { @MainActor in
                    isActionConfirmPresented = store.pendingConfirmation != nil
                }
            }
        }
        .onChange(of: store.pendingConfirmation) { _, newValue in
            isActionConfirmPresented = newValue != nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard !store.isBusy else { return }
            store.refreshIfStale(autoFetchQuota: true)
        }
        .toast(statusBinding)
        .alert("操作失败", isPresented: errorBinding) {
            Button("好", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
        .confirmationDialog(
            store.pendingConfirmation?.title ?? "",
            isPresented: actionConfirmBinding,
            titleVisibility: .visible,
            presenting: store.pendingConfirmation
        ) { confirmation in
            Button(confirmation.terminateAndContinueLabel, role: .destructive) {
                Task { await store.execute(confirmation, terminateOldProcesses: true) }
            }
            Button("保留会话继续") {
                Task { await store.execute(confirmation, terminateOldProcesses: false) }
            }
            Button("取消", role: .cancel) {
                store.cancelPendingConfirmation()
            }
        } message: { confirmation in
            Text(confirmation.message)
        }
        .confirmationDialog(
            "删除账号快照「\(pendingDeletion?.name ?? "")」？",
            isPresented: Binding(get: { pendingDeletion != nil }, set: { if !$0 { pendingDeletion = nil } })
        ) {
            Button("删除", role: .destructive) {
                if let account = pendingDeletion { store.delete(name: account.name) }
                pendingDeletion = nil
            }
            Button("取消", role: .cancel) { pendingDeletion = nil }
        } message: {
            Text("只删除本机保存的快照，不会影响 Google 账号本身。")
        }
    }

    // MARK: - 当前账号概览

    private var currentCard: some View {
        Card(padding: 20) {
            if let email = store.currentEmail {
                let isSaved = store.currentAccountName != nil
                let needsRelogin = (store.currentExpiry.map { $0 < Date() } ?? false) && !store.currentHasRefreshToken

                VStack(alignment: .leading, spacing: 16) {
                    // 头部：身份 + 主操作
                    HStack(alignment: .center, spacing: 14) {
                        AccountAvatar(email: email, size: 42, showOnlineDot: !needsRelogin)

                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                Text(store.currentAccountName ?? email)
                                    .font(.system(.title3, design: .rounded).weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)

                                if !isSaved {
                                    StatusPill(text: "未保存快照", tint: .orange)
                                }

                                if store.runningAgySessionCount > 0 {
                                    StatusPill(text: "\(store.runningAgySessionCount) 个运行中会话", tint: .blue)
                                }
                            }

                            HStack(spacing: 6) {
                                Text(email)
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .textSelection(.enabled)

                                Button {
                                    if Pasteboard.copy(email) {
                                        store.statusMessage = "已复制邮箱"
                                    }
                                } label: {
                                    Image(systemName: "doc.on.doc")
                                        .font(.caption)
                                        .foregroundStyle(.tertiary)
                                        .frame(width: 20, height: 20)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableButtonStyle())
                                .help("复制当前邮箱")
                            }
                        }

                        Spacer(minLength: 12)

                        saveCurrentButton(isSaved: isSaved)
                    }

                    if needsRelogin {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.callout)
                                .foregroundStyle(.orange)
                            Text("当前凭据已过期且缺少续期令牌，请在终端运行 agy 重新登录。")
                                .font(.callout)
                                .foregroundStyle(.orange)
                        }
                    }

                    // 配额核心区（无嵌套灰底盒，保持单一卡片层级）
                    currentQuotaStrip

                    if !isSaved {
                        HStack(spacing: 6) {
                            Image(systemName: "sparkles")
                                .font(.caption)
                                .foregroundStyle(.orange)
                            Text("保存快照后可随时免浏览器一键切回，默认以邮箱前缀命名。")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                HStack(spacing: 14) {
                    IconTile(
                        systemImage: "person.crop.circle.badge.questionmark",
                        tint: .secondary,
                        size: 42,
                        isActive: false
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        Text("尚未检测到 agy 登录凭据")
                            .font(.headline)
                        Text("请先在终端运行 agy 完成 Google 登录，完成后点击刷新即可保存快照。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 12)

                    Button {
                        Task { await store.refresh(autoFetchQuota: true) }
                    } label: {
                        Label("刷新状态", systemImage: "arrow.clockwise")
                    }
                    .disabled(store.isRefreshing)
                }
            }
        }
    }

    @ViewBuilder
    private var currentQuotaStrip: some View {
        if let quota = store.currentQuota {
            VStack(alignment: .leading, spacing: 12) {
                Divider()

                HStack(alignment: .top, spacing: 20) {
                    HeroQuotaColumn(
                        title: "5 小时窗口",
                        bucket: quota.fiveHour,
                        reduceMotion: reduceMotion
                    )

                    Divider()
                        .frame(height: 58)

                    HeroQuotaColumn(
                        title: "每周额度",
                        bucket: quota.weekly,
                        reduceMotion: reduceMotion
                    )
                }

                HStack(spacing: 8) {
                    Text("Gemini 配额 · \(quota.updatedText())")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .monospacedDigit()

                    if let err = store.currentQuotaError {
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(.quaternary)
                        Text("上次刷新失败：\(err)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    if store.isAgyAvailable {
                        Button {
                            Task { await store.refreshCurrentQuota(silent: false) }
                        } label: {
                            HStack(spacing: 4) {
                                if isRefreshingCurrentQuota {
                                    ProgressView()
                                        .controlSize(.mini)
                                    Text("查询中…")
                                } else {
                                    Image(systemName: "arrow.clockwise")
                                    Text("检测配额")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(PressableButtonStyle())
                        .disabled(store.isBusy)
                        .help("调用 agy usage --json 更新当前账号的实时配额")
                    }
                }
            }
        } else if isRefreshingCurrentQuota {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在查询当前账号的 Gemini 配额…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        } else if let err = store.currentQuotaError {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text("配额查询失败：\(err)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Spacer()
                    Button("重试") {
                        Task { await store.refreshCurrentQuota(silent: false) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isBusy)
                }
            }
        } else if store.isAgyAvailable {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                HStack {
                    Text("尚未查询 Gemini 配额")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("立即查询") {
                        Task { await store.refreshCurrentQuota(silent: false) }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(store.isBusy)
                }
            }
        }
    }

    @ViewBuilder
    private func saveCurrentButton(isSaved: Bool) -> some View {
        let label = HStack(spacing: 6) {
            if isSaving {
                ProgressView()
                    .controlSize(.small)
                Text("保存中…")
            } else {
                Image(systemName: isSaved ? "arrow.triangle.2.circlepath" : "square.and.arrow.down")
                Text(isSaved ? "更新快照" : "保存快照")
            }
        }

        if isSaved {
            Button {
                Task { await store.saveCurrent() }
            } label: {
                label
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .disabled(store.isBusy)
            .help("用钥匙串中的最新凭据覆盖已有快照")
        } else {
            Button {
                Task { await store.saveCurrent() }
            } label: {
                label
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(store.isBusy)
            .help("将当前账号保存为本机快照")
        }
    }

    // MARK: - 已保存账号

    private var listCard: some View {
        Card(padding: 0) {
            VStack(alignment: .leading, spacing: 0) {
                // 顶部标题与批量操作
                HStack(alignment: .center, spacing: 10) {
                    CardHeader("已保存账号", systemImage: "person.2") {
                        HStack(spacing: 8) {
                            if !store.accounts.isEmpty {
                                Text("\(store.accounts.count)")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.secondary.opacity(0.12)))
                            }

                            if store.isAgyAvailable && !store.accounts.isEmpty {
                                Button {
                                    Task { _ = await store.requestRefreshAllQuotas() }
                                } label: {
                                    HStack(spacing: 5) {
                                        if let progress = batchRefreshProgress {
                                            ProgressView()
                                                .controlSize(.mini)
                                            Text("查询 \(progress.current)/\(progress.total) · \(progress.accountName)")
                                                .monospacedDigit()
                                        } else {
                                            Image(systemName: "arrow.triangle.2.circlepath")
                                            Text("刷新全部配额")
                                        }
                                    }
                                    .font(.caption.weight(.medium))
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isBusy)
                                .keyboardShortcut("r", modifiers: [.command, .shift])
                                .help("依次查询全部账号的 5h / 7d 配额并续期令牌，结束后自动恢复原账号（⇧⌘R）")
                            }

                            if FileManager.default.fileExists(atPath: AntigravityAccountStore.storeURL.path) {
                                Button {
                                    NSWorkspace.shared.open(AntigravityAccountStore.storeURL)
                                } label: {
                                    Image(systemName: "folder")
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .frame(width: 26, height: 26)
                                        .contentShape(Rectangle())
                                }
                                .buttonStyle(PressableButtonStyle())
                                .help("在 Finder 中打开 ~/.agy/accounts")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)

                // 智能选号条（直接融入卡片，不加嵌套灰盒）
                if store.accounts.count >= 2 {
                    Divider()
                    smartSwitchStrip
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                }

                Divider()

                if store.accounts.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "tray")
                            .font(.system(size: 26))
                            .foregroundStyle(.tertiary)
                        Text("还没有保存的账号快照")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text("在终端登录 Google 账号后，点击上方「保存快照」即可在此一键切换。")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                    .padding(.horizontal, 16)
                } else {
                    VStack(spacing: 2) {
                        ForEach(Array(store.accounts.enumerated()), id: \.element.id) { index, account in
                            AccountRow(
                                account: account,
                                isCurrent: account.email == store.currentEmail,
                                isRecommended: recommendedTarget?.id == account.id,
                                isSwitching: store.busyAction == .switching(account.name),
                                isProbingQuota: batchRefreshProgress?.accountName == account.name
                                    || (isRefreshingCurrentQuota && account.email == store.currentEmail),
                                isBusy: store.isBusy,
                                reduceMotion: reduceMotion,
                                onSwitch: { Task { _ = await store.requestSwitchAccount(to: account.name) } },
                                onCopyEmail: {
                                    if Pasteboard.copy(account.email) {
                                        store.statusMessage = "已复制邮箱"
                                    }
                                },
                                onDelete: { pendingDeletion = account }
                            )

                            if index < store.accounts.count - 1 {
                                Divider()
                                    .padding(.leading, 56)
                                    .padding(.trailing, 12)
                                    .opacity(0.6)
                            }
                        }
                    }
                    .padding(6)
                }
            }
        }
    }

    private var smartSwitchStrip: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(SmartPickStrategy.allCases) { strategy in
                    Button {
                        store.smartStrategy = strategy
                    } label: {
                        Label(strategy.title, systemImage: strategy.systemImage)
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: store.smartStrategy.systemImage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("策略：\(store.smartStrategy.title)")
                        .font(.caption.weight(.medium))
                }
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help(store.smartStrategy.summary)

            Spacer(minLength: 8)

            Button {
                Task { _ = await store.requestSwitchToNext() }
            } label: {
                Label("轮下一个", systemImage: "forward.end")
                    .font(.caption.weight(.medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .disabled(store.isBusy)
            .help("按列表顺序轮换到下一个账号（对应 agy-acct next）")

            Button {
                Task { _ = await store.requestSmartSwitch() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "sparkles")
                        .font(.caption2.weight(.semibold))
                    if let target = recommendedTarget {
                        Text("智能切到 \(target.name)")
                    } else {
                        Text("智能切换")
                    }
                }
                .font(.caption.weight(.medium))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
            .disabled(store.isBusy || recommendedTarget == nil)
            .help(store.smartStrategy.summary)
        }
    }

    // MARK: - 折叠式使用说明（默认收起，不喧宾夺主）

    private var notesDisclosure: some View {
        Card(padding: 14) {
            DisclosureGroup(isExpanded: $showNotes) {
                VStack(alignment: .leading, spacing: 10) {
                    noteItem(
                        icon: "key.fill",
                        tint: .blue,
                        title: "零代理本地安全切号",
                        detail: "通过 security -i 管道写入 macOS 登录钥匙串，凭据不经过命令行参数；首次授权选「始终允许」后不再弹窗。"
                    )
                    noteItem(
                        icon: "gauge.with.dots.needle.67percent",
                        tint: .green,
                        title: "官方配额查询与自动续期",
                        detail: "调用官方 agy usage --json 获取 Gemini 的 5 小时与每周双窗口余量；「刷新全部配额」会顺手回写续期后的令牌并自动恢复原当前账号。"
                    )
                    noteItem(
                        icon: "arrow.clockwise.circle",
                        tint: .indigo,
                        title: "结束旧会话防止回写",
                        detail: "已打开的 agy 会话会在进程内缓存凭据并每小时续期写回钥匙串；切号或刷新全部配额时如检测到旧进程，会弹窗提示一键结束。"
                    )
                    noteItem(
                        icon: "terminal",
                        tint: .teal,
                        title: "与命令行 agy-acct 互通",
                        detail: "凭据快照仍存于 ~/.agy/accounts/*.kc，配额缓存单独存于同目录 metadata.json，两边完全兼容。"
                    )
                }
                .padding(.top, 10)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "info.circle")
                        .foregroundStyle(.secondary)
                        .imageScale(.small)
                    Text("使用说明")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func noteItem(icon: String, tint: Color, title: String, detail: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            IconTile(systemImage: icon, tint: tint, size: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - 账号行（分组列表风格 + 垂直对齐的配额条）

private struct AccountRow: View {
    let account: AntigravityAccount
    let isCurrent: Bool
    let isRecommended: Bool
    let isSwitching: Bool
    let isProbingQuota: Bool
    let isBusy: Bool
    let reduceMotion: Bool
    let onSwitch: () -> Void
    let onCopyEmail: () -> Void
    let onDelete: () -> Void

    @State private var isHovered = false
    @State private var isTrashHovered = false

    var body: some View {
        HStack(spacing: 12) {
            AccountAvatar(email: account.email, size: 32, showOnlineDot: isCurrent)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(account.name)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)

                    if isRecommended && !isCurrent {
                        StatusPill(text: "推荐", tint: .accentColor)
                    }
                }

                Text(account.needsRelogin ? "凭据已过期，需重新登录" : account.email)
                    .font(.caption)
                    .foregroundStyle(account.needsRelogin ? Color.orange : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            .frame(minWidth: 160, maxWidth: .infinity, alignment: .leading)

            // 固定宽度对齐区：所有账号的 5h / 7d 配额条垂直齐平，一眼扫清
            quotaColumn
                .frame(width: 170, alignment: .trailing)

            // 操作区：悬停时淡入次要图标，空闲态保持克制干净
            HStack(spacing: 4) {
                Button(action: onCopyEmail) {
                    Image(systemName: "doc.on.doc")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .opacity(isHovered ? 1 : 0)
                .help("复制邮箱")

                Button(action: onDelete) {
                    Image(systemName: "trash")
                        .font(.caption)
                        .foregroundStyle(isTrashHovered ? .red : .secondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressableButtonStyle())
                .onHover { isTrashHovered = $0 }
                .opacity(isHovered ? 1 : 0)
                .disabled(isBusy)
                .help("删除快照")

                if isCurrent {
                    Label("使用中", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.green)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(Capsule().fill(Color.green.opacity(0.12)))
                        .frame(minWidth: 68, alignment: .trailing)
                } else {
                    Button(action: onSwitch) {
                        HStack(spacing: 4) {
                            if isSwitching {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("切换中")
                            } else {
                                Text("切换")
                            }
                        }
                        .frame(minWidth: 52)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isBusy)
                    .frame(minWidth: 68, alignment: .trailing)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(
                    isCurrent
                        ? Color.accentColor.opacity(0.08)
                        : (isHovered ? Color.primary.opacity(0.04) : Color.clear)
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onHover { isHovered = $0 }
        .adaptiveAnimation(Motion.snappy, value: isHovered, reduceMotion: reduceMotion)
        .adaptiveAnimation(Motion.snappy, value: isCurrent, reduceMotion: reduceMotion)
    }

    @ViewBuilder
    private var quotaColumn: some View {
        if isProbingQuota {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("查询配额中…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        } else if let error = account.lastError {
            let title = error.localizedCaseInsensitiveContains("not eligible for Antigravity")
                ? "无 Antigravity 使用资格"
                : "配额刷新失败"

            Label {
                Text(title)
            } icon: {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            .font(.caption.weight(.medium))
            .help(quotaFailureTooltip(error))
        } else if let quota = account.quota {
            VStack(alignment: .trailing, spacing: 4) {
                AlignedQuotaMeter(label: "5h", bucket: quota.fiveHour, reduceMotion: reduceMotion)
                AlignedQuotaMeter(label: "7d", bucket: quota.weekly, reduceMotion: reduceMotion)
            }
            .help(quotaTooltip(for: quota))
        } else {
            Text("未查询配额")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func quotaFailureTooltip(_ error: String) -> String {
        guard let quota = account.quota else { return error }
        return "\(error)\n\n上次成功查询的配额\n\(quotaTooltip(for: quota, showsReset: false))"
    }

    private func quotaTooltip(for quota: AccountQuotaSnapshot, showsReset: Bool = true) -> String {
        var lines: [String] = []
        for (title, bucket) in [("5 小时窗口", quota.fiveHour), ("每周额度", quota.weekly)] {
            guard let bucket else { continue }
            var line = "\(title)：\(bucket.percentage)%"
            if showsReset {
                let reset = bucket.resetCountdownText() ?? "当前满额"
                line += "（\(reset)）"
            }
            lines.append(line)
        }
        lines.append(quota.updatedText())
        return lines.joined(separator: "\n")
    }
}

// MARK: - 配额视觉组件

enum QuotaTint {
    static func color(for percentage: Int) -> Color {
        if percentage <= 15 { return .red }
        if percentage <= 45 { return .orange }
        return .green
    }
}

/// 当前账号卡片内的主视觉配额列（BigNumber + 进度条 + 重置倒计时）。
private struct HeroQuotaColumn: View {
    let title: String
    let bucket: QuotaBucket?
    let reduceMotion: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text(bucket?.resetCountdownText() ?? (bucket != nil ? "当前满额" : "暂无数据"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
                    .lineLimit(1)
            }

            if let bucket {
                BigNumber(text: "\(bucket.percentage)", unit: "%", size: 28)
            } else {
                BigNumber(text: "--", unit: "%", size: 28)
                    .foregroundStyle(.tertiary)
            }

            QuotaBar(
                fraction: bucket?.remainingFraction ?? 0,
                tint: bucket.map { QuotaTint.color(for: $0.percentage) } ?? .secondary,
                height: 6,
                reduceMotion: reduceMotion
            )
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 列表行内的定宽对齐迷你配额条。
struct AlignedQuotaMeter: View {
    let label: String
    let bucket: QuotaBucket?
    var barWidth: CGFloat = 76
    var reduceMotion = false

    var body: some View {
        HStack(spacing: 6) {
            Text(label)
                .font(.caption2.weight(.medium))
                .foregroundStyle(.tertiary)
                .frame(width: 18, alignment: .leading)

            QuotaBar(
                fraction: bucket?.remainingFraction ?? 0,
                tint: bucket.map { QuotaTint.color(for: $0.percentage) } ?? .secondary,
                height: 5,
                reduceMotion: reduceMotion
            )
            .frame(width: barWidth)

            if let bucket {
                Text("\(bucket.percentage)%")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(QuotaTint.color(for: bucket.percentage))
                    .monospacedDigit()
                    .frame(width: 34, alignment: .trailing)
            } else {
                Text("--")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }
}

struct QuotaBar: View {
    let fraction: Double
    let tint: Color
    var height: CGFloat = 5
    var reduceMotion = false

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(fraction, 0), 1)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.secondary.opacity(0.14))
                Capsule()
                    .fill(tint)
                    .frame(width: clamped > 0 ? max(height, proxy.size.width * clamped) : 0)
                    .adaptiveAnimation(Motion.standard, value: clamped, reduceMotion: reduceMotion)
            }
        }
        .frame(height: height)
    }
}

// MARK: - 视觉辅助组件

private struct AccountAvatar: View {
    let email: String
    var size: CGFloat = 36
    var showOnlineDot = false

    private static let palette: [Color] = [.blue, .indigo, .teal, .purple, .orange, .pink]

    private var tint: Color {
        let sum = email.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return Self.palette[abs(sum) % Self.palette.count]
    }

    private var initial: String {
        email.first.map { String($0).uppercased() } ?? "G"
    }

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            Circle()
                .fill(tint.opacity(0.16))
                .frame(width: size, height: size)
                .overlay {
                    Text(initial)
                        .font(.system(size: size * 0.44, weight: .semibold, design: .rounded))
                        .foregroundStyle(tint)
                }

            if showOnlineDot {
                Circle()
                    .fill(.green)
                    .frame(width: 10, height: 10)
                    .overlay {
                        Circle()
                            .stroke(Color(nsColor: .controlBackgroundColor), lineWidth: 2)
                    }
                    .offset(x: 1, y: 1)
            }
        }
    }
}

private struct StatusPill: View {
    let text: String
    let tint: Color

    var body: some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.14)))
            .lineLimit(1)
    }
}
