import AppKit
import SwiftUI

struct GitWorkspaceView: View {
    @ObservedObject var store: GitWorkspaceStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var branchPopoverRepoID: String?
    @State private var isConfirmingRemoveWorkspace = false
    @State private var isDropTargeted = false
    @State private var detailTab: CommitDetailTab = .files
    @State private var installedApps = GitExternalApp.installedApps()
    @State private var appliedSearchQuery = ""

    private enum CommitDetailTab: String, CaseIterable {
        case files = "变更文件"
        case diff = "Diff 预览"
    }

    var body: some View {
        Group {
            if let workspace = store.selectedWorkspace {
                workspaceContent(workspace)
            } else {
                emptyWorkspaceView
            }
        }
        .navigationTitle("多仓 Git")
        .navigationSubtitle(subtitle)
        .toolbar {
            toolbarContent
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
        .confirmationDialog(
            "工作区存在未提交改动",
            isPresented: Binding(
                get: { store.pendingBranchSwitch != nil },
                set: { if !$0 { store.pendingBranchSwitch = nil } }
            ),
            presenting: store.pendingBranchSwitch
        ) { pending in
            Button("暂存改动并切换到 \(pending.targetBranch.shortName)") {
                store.confirmPendingBranchSwitch(stash: true)
            }
            Button("直接尝试切换") {
                store.confirmPendingBranchSwitch(stash: false)
            }
            Button("取消", role: .cancel) {
                store.pendingBranchSwitch = nil
            }
        } message: { pending in
            Text("\(pending.repo.name) 当前有 \(pending.repo.status.trackedChangeCount) 处已跟踪文件改动。你可以先自动 git stash 再切换分支，或直接尝试切换。")
        }
        .confirmationDialog(
            "从列表中移除该工作区目录？",
            isPresented: $isConfirmingRemoveWorkspace
        ) {
            if let workspace = store.selectedWorkspace {
                Button("移除「\(workspace.name)」", role: .destructive) {
                    withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.standard) {
                        store.removeWorkspace(workspace)
                    }
                }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("只会从 HTools 列表中移除记录，不会删除磁盘上的任何项目文件。")
        }
        .onAppear {
            installedApps = GitExternalApp.installedApps()
            store.loadIfNeeded()
        }
    }

    private var subtitle: String {
        if let progress = store.batchProgressText {
            return progress
        }
        if store.isScanning {
            return "正在扫描工作区仓库…"
        }
        guard let workspace = store.selectedWorkspace else {
            return "选择一个包含多个 Git 项目的根目录"
        }
        if store.repos.isEmpty {
            return "\(workspace.name) · 未发现 Git 仓库"
        }
        var parts = ["\(workspace.name) · \(store.repos.count) 个仓库"]
        if store.totalBehindCount > 0 {
            parts.append("共落后 \(store.totalBehindCount) 提交")
        }
        if store.totalModifiedRepoCount > 0 {
            parts.append("\(store.totalModifiedRepoCount) 个有改动")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: - 工具栏

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Menu {
                if !store.workspaces.isEmpty {
                    ForEach(store.workspaces) { workspace in
                        Button {
                            store.selectWorkspace(workspace.id)
                        } label: {
                            HStack {
                                Text(workspace.name)
                                if workspace.id == store.selectedWorkspace?.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                    Divider()
                }
                Button("添加项目目录…", systemImage: "folder.badge.plus") {
                    chooseWorkspaceFolder()
                }
                if store.selectedWorkspace != nil {
                    Button("移除当前目录…", systemImage: "trash", role: .destructive) {
                        isConfirmingRemoveWorkspace = true
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "folder.fill")
                        .foregroundStyle(.blue)
                    Text(store.selectedWorkspace?.name ?? "选择工作区")
                        .lineLimit(1)
                }
            }
            .help("切换或添加多端项目目录")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Section("Pull 拉取策略") {
                    ForEach(GitPullStrategy.allCases) { strategy in
                        Button {
                            store.pullStrategy = strategy
                        } label: {
                            HStack {
                                Text(strategy.title)
                                if store.pullStrategy == strategy {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .help("设置 Pull 拉取策略（当前：\(store.pullStrategy.title)）")

            Button {
                store.fetchAll()
            } label: {
                Label("全部 Fetch", systemImage: "arrow.triangle.2.circlepath")
            }
            .disabled(store.repos.isEmpty || store.isBatchRunning || store.isScanning)
            .help("对当前目录下所有仓库执行 git fetch --prune")

            Button {
                store.pullAll()
            } label: {
                Label("全部 Pull", systemImage: "arrow.down.circle")
            }
            .disabled(store.repos.isEmpty || store.isBatchRunning || store.isScanning)
            .help("按当前策略拉取所有仓库（\(store.pullStrategy.title)）")

            Button {
                store.refreshWorkspace()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(store.selectedWorkspace == nil || store.isScanning)
            .help("重新扫描仓库与状态")
        }
    }

    // MARK: - 空工作区引导

    private var emptyWorkspaceView: some View {
        VStack(spacing: 16) {
            Card(padding: 28) {
                VStack(spacing: 14) {
                    IconTile(systemImage: "arrow.triangle.branch", tint: .blue, size: 52)
                    VStack(spacing: 6) {
                        Text("多端项目多仓管理")
                            .font(.title3.weight(.semibold))
                        Text("选择一个包含多个 Git 子项目的目录（也可直接把文件夹拖到这里），集中查看分支状态、批量拉取代码、切换分支与浏览提交记录。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 420)
                    }
                    Button {
                        chooseWorkspaceFolder()
                    } label: {
                        Label("选择项目目录…", systemImage: "folder.badge.plus")
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .padding(.top, 4)
                }
                .frame(maxWidth: .infinity)
            }
            .frame(maxWidth: 520)
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6]))
                        .background(Color.accentColor.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .dropDestination(for: URL.self) { urls, _ in
            guard let dirURL = urls.first(where: { isDirectory($0) }) else { return false }
            store.addWorkspace(url: dirURL)
            return true
        } isTargeted: { targeted in
            withAnimation(reduceMotion ? .easeInOut(duration: 0.15) : Motion.snappy) {
                isDropTargeted = targeted
            }
        }
    }

    // MARK: - 主分栏内容

    @ViewBuilder
    private func workspaceContent(_ workspace: GitWorkspaceRoot) -> some View {
        if store.isScanning && store.repos.isEmpty {
            VStack(spacing: 10) {
                ProgressView()
                Text("正在扫描 \(workspace.name) 下的 Git 仓库…")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.repos.isEmpty {
            VStack(spacing: 12) {
                IconTile(systemImage: "folder.badge.questionmark", tint: .orange, size: 46)
                Text("在「\(workspace.name)」下未发现 Git 仓库")
                    .font(.headline)
                Text(workspace.displayPath)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                HStack(spacing: 10) {
                    Button("重新扫描") { store.refreshWorkspace() }
                    Button("添加其他目录…") { chooseWorkspaceFolder() }
                        .buttonStyle(.borderedProminent)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                repoListPane(workspace)
                    .frame(minWidth: 310, idealWidth: 370, maxWidth: 460)
                commitLogPane
                    .frame(minWidth: 380, maxWidth: .infinity)
            }
        }
    }

    // MARK: - 左侧：仓库列表

    private func repoListPane(_ workspace: GitWorkspaceRoot) -> some View {
        VStack(spacing: 0) {
            // 顶部工作区摘要栏
            HStack(spacing: 8) {
                Text(workspace.displayPath)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Button {
                    NSWorkspace.shared.open(URL(fileURLWithPath: workspace.path))
                } label: {
                    Image(systemName: "folder")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("在访达中打开工作区根目录")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.bar)

            Divider()

            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(store.repos) { repo in
                        repoRowCard(repo)
                    }
                }
                .padding(12)
            }
        }
    }

    private func repoRowCard(_ repo: GitRepo) -> some View {
        let isSelected = store.selectedRepoID == repo.id
        let opState = store.repoStates[repo.id] ?? .idle

        return VStack(alignment: .leading, spacing: 10) {
            // 第一行：图标 + 仓库名 + 快捷 Pull + 更多菜单
            HStack(spacing: 10) {
                if let logoImage = repo.platform.logoImage {
                    IconTile(image: logoImage, tint: repo.platform.tint, size: 32)
                } else {
                    IconTile(systemImage: repo.platform.systemImage, tint: repo.platform.tint, size: 32)
                }

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(repo.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(repo.platform.label)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(repo.platform.tint)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(repo.platform.tint.opacity(0.12), in: Capsule())
                    }
                    if let summary = repo.status.lastCommitSummary {
                        Text(summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                // 单仓 Pull 快捷按钮
                Button {
                    store.pullRepo(repo)
                } label: {
                    if opState.isBusy {
                        ProgressView()
                            .controlSize(.small)
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 16))
                            .foregroundStyle(repo.status.behind > 0 ? Color.accentColor : .secondary)
                            .frame(width: 24, height: 24)
                    }
                }
                .buttonStyle(PressableButtonStyle(scale: 0.92))
                .disabled(opState.isBusy || store.isBatchRunning)
                .help("拉取 \(repo.name) 最新代码")

                // 更多菜单（Fetch / 打开方式）
                Menu {
                    Button("Fetch", systemImage: "arrow.triangle.2.circlepath") {
                        store.fetchRepo(repo)
                    }
                    .disabled(opState.isBusy || store.isBatchRunning)

                    Button("Pull（\(store.pullStrategy.title)）", systemImage: "arrow.down.circle") {
                        store.pullRepo(repo)
                    }
                    .disabled(opState.isBusy || store.isBatchRunning)

                    if repo.status.isSingleBranch {
                        Button("展开跟踪全部分支", systemImage: "arrow.triangle.branch") {
                            store.expandSingleBranchRepo(repo)
                        }
                        .disabled(opState.isBusy || store.isBatchRunning)
                    }

                    if repo.status.isShallow {
                        Button("加载更早 50 条提交", systemImage: "clock.arrow.circlepath") {
                            store.deepenShallowRepo(repo)
                        }
                        .disabled(opState.isBusy || store.isBatchRunning)
                    }

                    Divider()

                    Button("在访达中打开", systemImage: "folder") {
                        store.openInFinder(repo)
                    }
                    Button("复制仓库路径", systemImage: "doc.on.doc") {
                        store.copyPath(repo)
                    }

                    if !installedApps.isEmpty {
                        Divider()
                        Menu("打开方式") {
                            ForEach(installedApps) { app in
                                Button("在 \(app.name) 打开") {
                                    store.openInApp(app, repo: repo)
                                }
                            }
                        }
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 15))
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 24)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 22)
                .help("更多操作与打开方式")
            }

            // 第二行：分支切换按钮 + ahead/behind + 特殊克隆标签
            HStack(spacing: 6) {
                Button {
                    branchPopoverRepoID = repo.id
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2)
                        Text(repo.status.branch)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
                }
                .buttonStyle(PressableButtonStyle(scale: 0.96))
                .disabled(opState.isBusy)
                .help("点击切换分支")
                .popover(
                    isPresented: Binding(
                        get: { branchPopoverRepoID == repo.id },
                        set: { if !$0 && branchPopoverRepoID == repo.id { branchPopoverRepoID = nil } }
                    ),
                    arrowEdge: .trailing
                ) {
                    GitBranchPopover(repo: repo, store: store) {
                        branchPopoverRepoID = nil
                    }
                }

                if repo.status.behind > 0 {
                    statusPill("↓\(repo.status.behind)", tint: .blue)
                }
                if repo.status.ahead > 0 {
                    statusPill("↑\(repo.status.ahead)", tint: .green)
                }
                if repo.status.isShallow {
                    statusPill("浅克隆", tint: .orange)
                } else if repo.status.isSingleBranch {
                    statusPill("单分支", tint: .orange)
                }

                Spacer(minLength: 0)
            }

            // 第三行：工作区改动状态 + 最近提交时间
            HStack(spacing: 8) {
                if let busyLabel = opState.busyLabel {
                    Text(busyLabel)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                } else {
                    workingTreeSummary(repo.status)
                }

                Spacer(minLength: 4)

                if let relTime = repo.status.lastCommitRelativeTime {
                    Text(relTime)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }

            // 行内错误提示
            if let errorMsg = opState.errorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption2)
                        .foregroundStyle(.red)
                    Text(errorMsg.components(separatedBy: .newlines).first ?? errorMsg)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button("详情") {
                        store.errorMessage = "\(repo.name)：\n\(errorMsg)"
                    }
                    .font(.caption2)
                    .buttonStyle(.plain)
                    .foregroundStyle(.red)
                    Button {
                        store.clearRepoError(for: repo.id)
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.08) : Color(nsColor: .controlBackgroundColor))
        }
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isSelected ? Color.accentColor.opacity(0.6) : Color(nsColor: .separatorColor).opacity(0.6),
                    lineWidth: isSelected ? 1.2 : 0.5
                )
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture {
            store.selectRepo(repo)
        }
        .adaptiveAnimation(Motion.snappy, value: isSelected, reduceMotion: reduceMotion)
    }

    private func statusPill(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
    }

    @ViewBuilder
    private func workingTreeSummary(_ status: GitRepoStatus) -> some View {
        HStack(spacing: 6) {
            if status.hasConflicts {
                HStack(spacing: 4) {
                    Circle().fill(Color.red).frame(width: 6, height: 6)
                    Text("存在合并冲突")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } else if status.trackedChangeCount > 0 {
                HStack(spacing: 4) {
                    Circle().fill(Color.orange).frame(width: 6, height: 6)
                    Text("\(status.trackedChangeCount) 处修改")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.orange)
                }
            } else {
                HStack(spacing: 4) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text("工作区干净")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if status.untrackedCount > 0 {
                Text("· \(status.untrackedCount) 未跟踪")
                    .font(.caption2)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
            }
        }
    }

    // MARK: - 右侧：提交记录与详情

    @ViewBuilder
    private var commitLogPane: some View {
        if let repo = store.selectedRepo {
            VStack(spacing: 0) {
                commitLogHeader(for: repo)
                Divider()

                if repo.status.isShallow {
                    shallowBanner(for: repo)
                    Divider()
                }

                VSplitView {
                    commitListSection(for: repo)
                        .frame(minHeight: 200)

                    if let commit = store.selectedCommit {
                        commitDetailSection(commit: commit)
                            .frame(minHeight: 190, idealHeight: 270)
                    }
                }
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "clock.arrow.circlepath")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("从左侧选择一个仓库查看提交记录")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func commitLogHeader(for repo: GitRepo) -> some View {
        let branches = store.branchesByRepo[repo.id] ?? ([], [])
        let currentLabel = store.logBranchRef ?? "当前分支 (\(repo.status.branch))"

        return HStack(spacing: 10) {
            HStack(spacing: 6) {
                Text(repo.name)
                    .font(.headline)
                    .lineLimit(1)

                Menu {
                    Button {
                        store.logBranchRef = nil
                        store.loadCommits(for: repo, reset: true)
                    } label: {
                        HStack {
                            Text("当前分支 (\(repo.status.branch))")
                            if store.logBranchRef == nil {
                                Image(systemName: "checkmark")
                            }
                        }
                    }

                    if !branches.local.isEmpty {
                        Section("本地分支") {
                            ForEach(branches.local) { branch in
                                Button {
                                    store.logBranchRef = branch.name
                                    store.loadCommits(for: repo, reset: true)
                                } label: {
                                    HStack {
                                        Text(branch.name)
                                        if store.logBranchRef == branch.name {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    let trackedRemote = branches.remote.filter { !$0.isRemoteOnlyFromLsRemote }
                    if !trackedRemote.isEmpty {
                        Section("远程分支") {
                            ForEach(trackedRemote) { branch in
                                Button {
                                    store.logBranchRef = branch.name
                                    store.loadCommits(for: repo, reset: true)
                                } label: {
                                    HStack {
                                        Text(branch.name)
                                        if store.logBranchRef == branch.name {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                            .font(.caption)
                        Text(currentLabel)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .help("按分支查看提交历史（不会切换工作区分支）")
            }

            Spacer(minLength: 8)

            // 搜索提交说明
            HStack(spacing: 5) {
                Image(systemName: "magnifyingglass")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                TextField("搜索提交说明…", text: $store.commitSearchQuery)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .frame(width: 175)
                    .onSubmit {
                        appliedSearchQuery = store.commitSearchQuery
                        store.loadCommits(for: repo, reset: true)
                    }
                    .task(id: store.commitSearchQuery) {
                        guard store.commitSearchQuery != appliedSearchQuery else { return }
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        appliedSearchQuery = store.commitSearchQuery
                        store.loadCommits(for: repo, reset: true)
                    }
                    .onChange(of: repo.id) { _, _ in
                        appliedSearchQuery = ""
                    }
                if !store.commitSearchQuery.isEmpty {
                    Button {
                        store.commitSearchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            )

            Button {
                store.loadCommits(for: repo, reset: true)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.callout)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(store.isLoadingCommits)
            .help("刷新提交记录")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.bar)
    }

    private func shallowBanner(for repo: GitRepo) -> some View {
        let isDeepening = store.repoStates[repo.id] == .deepening
        return HStack(spacing: 8) {
            Image(systemName: "clock.badge.exclamationmark")
                .foregroundStyle(.orange)
                .font(.caption)
            Text("浅克隆仓库：当前仅保留最近部分提交记录")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                store.deepenShallowRepo(repo)
            } label: {
                if isDeepening {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("拉取中…")
                    }
                } else {
                    Text("加载更早 50 条")
                }
            }
            .controlSize(.small)
            .disabled(isDeepening || store.isBatchRunning)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.08))
    }

    private func commitListSection(for repo: GitRepo) -> some View {
        Group {
            if store.isLoadingCommits && store.commits.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取提交记录…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.commits.isEmpty {
                VStack(spacing: 6) {
                    Text(store.commitSearchQuery.isEmpty ? "暂无提交记录" : "未找到包含「\(store.commitSearchQuery)」的提交")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    if !store.commitSearchQuery.isEmpty {
                        Button("清除搜索") {
                            store.commitSearchQuery = ""
                            store.loadCommits(for: repo, reset: true)
                        }
                        .controlSize(.small)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(store.commits) { commit in
                            commitRow(commit)
                        }

                        if store.hasMoreCommits {
                            Button {
                                store.loadMoreCommits()
                            } label: {
                                HStack(spacing: 6) {
                                    if store.isLoadingCommits {
                                        ProgressView().controlSize(.small)
                                    }
                                    Text(store.isLoadingCommits ? "正在加载…" : "加载更多提交")
                                        .font(.callout)
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                            }
                            .buttonStyle(PressableButtonStyle(scale: 0.98))
                            .disabled(store.isLoadingCommits)
                            .padding(.top, 6)
                        }
                    }
                    .padding(10)
                }
            }
        }
    }

    private func commitRow(_ commit: GitCommit) -> some View {
        let isSelected = store.selectedCommitID == commit.id

        return VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(commit.subject)
                    .font(.callout.weight(isSelected ? .semibold : .medium))
                    .lineLimit(1)

                Spacer(minLength: 6)

                Text(commit.shortHash)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 6) {
                ForEach(commit.decorations.prefix(3), id: \.self) { ref in
                    refBadge(ref)
                }
                if commit.decorations.count > 3 {
                    Text("+\(commit.decorations.count - 3)")
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }

                Text(commit.author)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Text(commit.relativeDate)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.clear)
        }
        .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .onTapGesture {
            store.selectCommit(commit)
        }
        .contextMenu {
            Button("复制完整哈希") {
                store.copyCommitHash(commit)
            }
            Button("复制提交说明") {
                if Pasteboard.copy(commit.subject) {
                    store.toastMessage = "已复制提交说明"
                }
            }
        }
    }

    private func refBadge(_ ref: String) -> some View {
        let tint: Color
        if ref.hasPrefix("HEAD ->") {
            tint = .accentColor
        } else if ref.hasPrefix("tag:") {
            tint = .orange
        } else if ref.contains("/") {
            tint = .blue
        } else {
            tint = .green
        }

        return Text(ref)
            .font(.caption2.weight(.medium))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(tint.opacity(0.13), in: Capsule())
    }

    // MARK: - 提交详情面板

    private func commitDetailSection(commit: GitCommit) -> some View {
        VStack(spacing: 0) {
            // 详情头部
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(commit.subject)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .textSelection(.enabled)
                    HStack(spacing: 8) {
                        Button {
                            store.copyCommitHash(commit)
                        } label: {
                            HStack(spacing: 3) {
                                Text(commit.shortHash)
                                    .font(.system(.caption, design: .monospaced))
                                Image(systemName: "doc.on.doc")
                                    .font(.system(size: 9))
                            }
                            .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("点击复制完整哈希 \(commit.hash)")

                        Text(commit.author)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        Text(commit.isoDate)
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.tertiary)
                    }
                }

                Spacer(minLength: 8)

                Picker("", selection: $detailTab) {
                    Text("变更文件 (\(store.commitDetail?.files.count ?? 0))")
                        .tag(CommitDetailTab.files)
                    Text("Diff 预览")
                        .tag(CommitDetailTab.diff)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 210)

                Button {
                    store.selectedCommitID = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("收起提交详情")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)

            Divider()

            if store.isLoadingCommitDetail {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在加载提交详情…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let detail = store.commitDetail {
                VStack(alignment: .leading, spacing: 0) {
                    if !detail.body.isEmpty {
                        Text(detail.body)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .controlBackgroundColor).opacity(0.6))
                        Divider()
                    }

                    switch detailTab {
                    case .files:
                        if detail.files.isEmpty {
                            Text("此提交无文件变更")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 2) {
                                    ForEach(detail.files) { file in
                                        changedFileRow(file)
                                    }
                                }
                                .padding(10)
                            }
                        }
                    case .diff:
                        if detail.diff.isEmpty {
                            Text("无可展示的文本 Diff（可能为二进制文件或空提交）")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        } else {
                            GitDiffTextView(diff: detail.diff)
                        }
                    }
                }
            }
        }
    }

    private func changedFileRow(_ file: GitCommitFileChange) -> some View {
        HStack(spacing: 8) {
            Text(file.statusLabel)
                .font(.system(.caption2, design: .monospaced).weight(.bold))
                .foregroundStyle(file.statusColor)
                .frame(width: 18, height: 18)
                .background(file.statusColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 4, style: .continuous))

            Text(file.path)
                .font(.system(.callout, design: .monospaced))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)

            Spacer(minLength: 8)

            if let additions = file.additions, additions > 0 {
                Text("+\(additions)")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.green)
            }
            if let deletions = file.deletions, deletions > 0 {
                Text("-\(deletions)")
                    .font(.system(.caption, design: .monospaced).weight(.medium))
                    .foregroundStyle(.red)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
    }

    // MARK: - 目录选择

    private func chooseWorkspaceFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "选择目录"
        panel.message = "选择包含多个 Git 子项目的根目录"
        if panel.runModal() == .OK, let url = panel.url {
            store.addWorkspace(url: url)
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}
