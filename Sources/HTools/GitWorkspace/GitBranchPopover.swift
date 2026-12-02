import SwiftUI

/// 仓库行内点击分支标签弹出的分支切换面板。
struct GitBranchPopover: View {
    let repo: GitRepo
    @ObservedObject var store: GitWorkspaceStore
    let onDismiss: () -> Void

    @State private var query = ""

    private var branches: (local: [GitBranch], remote: [GitBranch]) {
        store.branchesByRepo[repo.id] ?? ([], [])
    }

    private var filteredLocal: [GitBranch] {
        filter(branches.local)
    }

    private var filteredRemote: [GitBranch] {
        filter(branches.remote)
    }

    private var isLoadingLocal: Bool {
        store.loadingBranchesRepoID == repo.id && branches.local.isEmpty && branches.remote.isEmpty
    }

    private var isDiscoveringRemote: Bool {
        store.discoveringRemoteBranchesRepoID == repo.id
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            searchHeader
            Divider()

            if repo.status.isSingleBranch {
                singleBranchBanner
                Divider()
            }

            if isLoadingLocal {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("正在读取分支…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 160)
            } else if filteredLocal.isEmpty && filteredRemote.isEmpty {
                VStack(spacing: 6) {
                    Text("未找到匹配的分支")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: preferredListHeight)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !filteredLocal.isEmpty {
                            sectionTitle("本地分支", count: filteredLocal.count)
                            ForEach(filteredLocal) { branch in
                                branchRow(branch)
                            }
                        }
                        if !filteredRemote.isEmpty {
                            sectionTitle("远程分支", count: filteredRemote.count)
                                .padding(.top, filteredLocal.isEmpty ? 0 : 8)
                            ForEach(filteredRemote) { branch in
                                branchRow(branch)
                            }
                        }
                    }
                    .padding(8)
                }
                .frame(height: preferredListHeight)
            }

            Divider()
            footer
        }
        .frame(width: 460)
        .onAppear {
            store.loadBranches(for: repo, discoverRemoteHeads: false)
        }
    }

    private var preferredListHeight: CGFloat {
        let localCount = branches.local.count
        let remoteCount = branches.remote.count
        guard localCount + remoteCount > 0 else { return 160 }

        let sectionHeadersHeight: CGFloat =
            (localCount > 0 ? 26 : 0)
            + (remoteCount > 0 ? (localCount > 0 ? 34 : 26) : 0)
        let allBranches = branches.local + branches.remote
        let rowsHeight = allBranches.reduce(CGFloat(0)) { partial, branch in
            let estimatedRow: CGFloat = branch.name.count > 38 ? 46 : 30
            return partial + estimatedRow + 2
        }
        let total = rowsHeight + sectionHeadersHeight + 16
        return min(max(total, 160), 440)
    }

    private var searchHeader: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .font(.callout)
            TextField("筛选分支…", text: $query)
                .textFieldStyle(.plain)
                .font(.callout)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var singleBranchBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "info.circle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                Text("单分支克隆：默认只追踪当前远端分支")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 8) {
                Button {
                    store.loadBranches(for: repo, discoverRemoteHeads: true)
                } label: {
                    if isDiscoveringRemote {
                        HStack(spacing: 4) {
                            ProgressView().controlSize(.mini)
                            Text("查询中…")
                        }
                    } else {
                        Text("查询远端全部分支")
                    }
                }
                .controlSize(.small)
                .disabled(isDiscoveringRemote)

                Button("展开跟踪全部") {
                    onDismiss()
                    store.expandSingleBranchRepo(repo)
                }
                .controlSize(.small)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
    }

    private func sectionTitle(_ title: String, count: Int) -> some View {
        HStack(spacing: 4) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text("\(count)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
    }

    private func branchRow(_ branch: GitBranch) -> some View {
        Button {
            onDismiss()
            store.requestSwitchBranch(repo: repo, to: branch)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: branch.isCurrent ? "checkmark.circle.fill" : (branch.isRemote ? "cloud" : "arrow.triangle.branch"))
                    .font(.caption)
                    .foregroundStyle(branch.isCurrent ? Color.accentColor : .secondary)
                    .frame(width: 14)

                Text(branch.name)
                    .font(.callout)
                    .fontWeight(branch.isCurrent ? .semibold : .regular)
                    .multilineTextAlignment(.leading)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .layoutPriority(1)

                Spacer(minLength: 8)

                if branch.isRemoteOnlyFromLsRemote {
                    Text("按需拉取")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                        .fixedSize(horizontal: true, vertical: false)
                } else if let date = branch.commitDateRelative {
                    Text(date)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(branch.isCurrent ? Color.accentColor.opacity(0.12) : Color.clear)
            )
        }
        .buttonStyle(PressableButtonStyle(scale: 0.98))
        .help(branch.name)
    }

    private var footer: some View {
        HStack {
            Button {
                store.loadBranches(for: repo, discoverRemoteHeads: true)
            } label: {
                HStack(spacing: 5) {
                    if isDiscoveringRemote {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.triangle.2.circlepath")
                    }
                    Text(isDiscoveringRemote ? "正在查询远端…" : "从远端同步分支列表")
                }
                .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .disabled(isDiscoveringRemote)

            Spacer()

            Button("关闭") {
                onDismiss()
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private func filter(_ items: [GitBranch]) -> [GitBranch] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return items }
        return items.filter {
            $0.name.localizedCaseInsensitiveContains(term)
                || $0.shortName.localizedCaseInsensitiveContains(term)
        }
    }
}
