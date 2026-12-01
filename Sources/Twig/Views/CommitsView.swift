import SwiftUI
import TwigCore

/// All Commits：上方提交图列表，下方提交详情（Commit / Changes）。
struct CommitsView: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        VSplitView {
            VStack(spacing: 0) {
                if !repo.filteredRefs.isEmpty {
                    FilterBar(repo: repo)
                    Divider()
                }
                CommitListView(repo: repo)
            }
            .frame(minHeight: 140, idealHeight: 330)
            CommitDetailView(repo: repo)
                .frame(minHeight: 200, idealHeight: 420)
        }
    }
}

/// 提交列表上方的过滤说明：Filtered by: 'a', 'b'    Clear filter
private struct FilterBar: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Filtered by: " + repo.filterLabels.map { "'\($0)'" }.joined(separator: ", "))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .help(repo.filterLabels.joined(separator: "\n"))
            Spacer(minLength: 8)
            Button("Clear filter") { repo.clearFilter() }
                .buttonStyle(.link)
        }
        .font(.system(size: 13))
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }
}

private let rowHeight: CGFloat = 24
private let laneWidth: CGFloat = 12

struct CommitListView: View {
    @ObservedObject var repo: RepositoryModel
    @FocusState private var focused: Bool

    var body: some View {
        let graphColumns = min(repo.graphWidth, 24)
        let graphWidth = CGFloat(graphColumns) * laneWidth + 12
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(Array(zip(repo.commits.indices, repo.commits)), id: \.1.sha) { index, commit in
                        CommitRow(commit: commit,
                                  row: index < repo.graph.count ? repo.graph[index] : nil,
                                  graphWidth: graphWidth,
                                  maxColumns: graphColumns,
                                  selected: commit.sha == repo.selectedCommitSHA,
                                  collapsed: repo.isCollapsed(commit),
                                  onCurrentBranch: repo.currentBranchCommits?.contains(commit.sha) ?? true,
                                  isHead: commit.sha == repo.headSHA,
                                  onToggleCollapse: { repo.toggleCollapse(commit) })
                            .id(commit.sha)
                            .onTapGesture {
                                repo.selectedCommitSHA = commit.sha
                                focused = true
                            }
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { move(1, proxy); return .handled }
            .onKeyPress(.upArrow) { move(-1, proxy); return .handled }
            .onChange(of: repo.scrollTarget) { _, target in
                guard let target else { return }
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                repo.scrollTarget = nil
            }
            .overlay {
                if repo.commits.isEmpty {
                    Text(repo.loaded ? "No commits yet" : "Loading…").foregroundStyle(.secondary)
                }
            }
        }
    }

    private func move(_ offset: Int, _ proxy: ScrollViewProxy) {
        guard let index = repo.commits.firstIndex(where: { $0.sha == repo.selectedCommitSHA }) else { return }
        let next = min(max(index + offset, 0), repo.commits.count - 1)
        repo.selectedCommitSHA = repo.commits[next].sha
        proxy.scrollTo(repo.commits[next].sha)
    }
}

private struct CommitRow: View {
    let commit: Commit
    let row: GraphRow?
    let graphWidth: CGFloat
    let maxColumns: Int
    let selected: Bool
    let collapsed: Bool
    /// 与 Fork 一致：当前分支的提交标题正常显示，其他分支的提交标题灰显；HEAD 所在行加粗。
    let onCurrentBranch: Bool
    let isHead: Bool
    let onToggleCollapse: () -> Void

    private var isMerge: Bool { commit.parents.count > 1 }

    var body: some View {
        HStack(spacing: 0) {
            GraphCell(row: row, maxColumns: maxColumns, isMerge: isMerge, collapsed: collapsed)
                .frame(width: graphWidth, height: rowHeight)
                .overlay(alignment: .topLeading) {
                    // 合并节点可点击：折叠 / 展开该合并带入的分支（与 Fork 一致）。
                    if isMerge, let row {
                        Button(action: onToggleCollapse) { Color.clear.frame(width: 18, height: 18).contentShape(Circle()) }
                            .buttonStyle(.plain)
                            .offset(x: GraphCell.x(row.column, maxColumns) - 9, y: rowHeight / 2 - 9)
                            .help(collapsed ? "Expand merged branch" : "Collapse merged branch")
                    }
                }
            HStack(spacing: 4) {
                ForEach(commit.refs, id: \.self) { label in
                    RefBadge(label: label, color: Palette.lane(row?.column ?? 0))
                }
                Text(commit.subject)
                    .lineLimit(1)
                    .foregroundStyle(onCurrentBranch ? .primary : .secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
            HStack(spacing: 5) {
                Avatar(name: commit.author)
                Text(commit.author).lineLimit(1)
            }
            .frame(width: 150, alignment: .leading)
            Text(commit.shortSHA)
                .font(.system(size: 12, weight: isHead ? .bold : .regular, design: .monospaced))
                .frame(width: 72, alignment: .leading)
            Text(Formatters.relativeDate.string(from: commit.date))
                .lineLimit(1)
                .frame(width: 170, alignment: .leading)
        }
        .font(.system(size: 13, weight: isHead ? .bold : .regular))
        .frame(height: rowHeight)
        .padding(.trailing, 8)
        .background(selected ? Color.accentColor.opacity(0.3) : Color.clear)
        .contentShape(Rectangle())
    }
}

/// 绘制一行提交图（Fork 风格）：细线；普通提交为实心圆点；合并提交为空心圆，内含折叠（›）/ 展开（⌄）箭头。
private struct GraphCell: View {
    let row: GraphRow?
    let maxColumns: Int
    let isMerge: Bool
    let collapsed: Bool

    static let lineWidth: CGFloat = 1.2

    static func x(_ column: Int, _ maxColumns: Int) -> CGFloat {
        CGFloat(min(column, maxColumns - 1)) * laneWidth + laneWidth / 2 + 4
    }

    var body: some View {
        Canvas { context, size in
            guard let row else { return }
            let mid = size.height / 2
            func x(_ column: Int) -> CGFloat { Self.x(column, maxColumns) }
            func stroke(_ path: Path, _ column: Int) {
                context.stroke(path, with: .color(Palette.lane(column)),
                               style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round, lineJoin: .round))
            }
            for (index, value) in row.before.enumerated() {
                guard let value else { continue }
                var path = Path()
                path.move(to: CGPoint(x: x(index), y: 0))
                if value == row.sha {
                    path.addQuadCurve(to: CGPoint(x: x(row.column), y: mid), control: CGPoint(x: x(index), y: mid))
                } else {
                    path.addLine(to: CGPoint(x: x(index), y: mid))
                }
                stroke(path, index)
            }
            for (index, value) in row.after.enumerated() {
                guard let value else { continue }
                if row.parents.contains(value) {
                    var path = Path()
                    path.move(to: CGPoint(x: x(row.column), y: mid))
                    path.addQuadCurve(to: CGPoint(x: x(index), y: size.height), control: CGPoint(x: x(index), y: mid))
                    stroke(path, index)
                }
                if index < row.before.count, row.before[index] == value, value != row.sha {
                    var path = Path()
                    path.move(to: CGPoint(x: x(index), y: mid))
                    path.addLine(to: CGPoint(x: x(index), y: size.height))
                    stroke(path, index)
                }
            }
            let center = CGPoint(x: x(row.column), y: mid)
            let color = Palette.lane(row.column)
            if isMerge {
                let radius: CGFloat = 6.5
                let circle = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
                context.fill(circle, with: .color(Color(nsColor: .textBackgroundColor)))
                context.stroke(circle, with: .color(color), lineWidth: Self.lineWidth + 0.2)
                var chevron = Path()
                if collapsed {
                    chevron.move(to: CGPoint(x: center.x - 1.2, y: center.y - 3))
                    chevron.addLine(to: CGPoint(x: center.x + 1.8, y: center.y))
                    chevron.addLine(to: CGPoint(x: center.x - 1.2, y: center.y + 3))
                } else {
                    chevron.move(to: CGPoint(x: center.x - 3, y: center.y - 1.2))
                    chevron.addLine(to: CGPoint(x: center.x, y: center.y + 1.8))
                    chevron.addLine(to: CGPoint(x: center.x + 3, y: center.y - 1.2))
                }
                context.stroke(chevron, with: .color(color), style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            } else {
                let radius: CGFloat = 3.5
                context.fill(Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)),
                             with: .color(color))
            }
        }
    }
}

struct CommitDetailView: View {
    @ObservedObject var repo: RepositoryModel
    @State private var tab = Tab.changes

    enum Tab { case commit, changes }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                tabButton("Commit", .commit)
                tabButton("Changes", .changes)
                Spacer()
            }
            .padding(.horizontal, 12)
            .frame(height: 34)
            .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
            Divider()
            if let detail = repo.commitDetail {
                switch tab {
                case .commit: CommitInfoView(detail: detail)
                case .changes: changes(detail)
                }
            } else {
                Text("No commit selected")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func tabButton(_ title: String, _ value: Tab) -> some View {
        Button { tab = value } label: {
            Text(title)
                .font(.system(size: 13, weight: tab == value ? .semibold : .regular))
                .foregroundStyle(tab == value ? .primary : .secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 6).fill(tab == value ? Color.primary.opacity(0.1) : .clear))
        }
        .buttonStyle(.plain)
    }

    private func changes(_ detail: RepositoryModel.CommitDetail) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Avatar(name: detail.commit.author, size: 18)
                Text(detail.commit.author)
                Text(detail.commit.shortSHA).foregroundStyle(.secondary).font(.system(size: 12, design: .monospaced))
                Text(Formatters.relativeDate.string(from: detail.commit.date)).foregroundStyle(.secondary)
                Text(detail.commit.subject).lineLimit(1)
                Spacer()
            }
            .font(.system(size: 13))
            .padding(.horizontal, 12)
            .frame(height: 32)
            Divider()
            HSplitView {
                List(selection: $repo.selectedCommitFileID) {
                    ForEach(FileTree.rows(for: detail.files)) { row in
                        FileTreeRowView(row: row).tag(row.id)
                            .listRowSeparator(.hidden)
                    }
                }
                .listStyle(.plain)
                .frame(minWidth: 220, idealWidth: 320, maxWidth: 440)
                VStack(spacing: 0) {
                    DiffHeader(file: detail.files.first { $0.id == repo.selectedCommitFileID })
                    Divider()
                    DiffView(lines: repo.commitFileDiff, placeholder: detail.files.isEmpty ? "No changes" : "Select a file")
                }
                .frame(minWidth: 320, maxWidth: .infinity)
            }
        }
    }
}

private struct CommitInfoView: View {
    let detail: RepositoryModel.CommitDetail

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text(detail.message)
                    .font(.system(size: 14, weight: .medium))
                    .textSelection(.enabled)
                Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 6) {
                    GridRow {
                        Text("Author").foregroundStyle(.secondary)
                        HStack(spacing: 6) {
                            Avatar(name: detail.commit.author)
                            Text("\(detail.commit.author) <\(detail.commit.email)>")
                        }
                    }
                    GridRow { Text("Date").foregroundStyle(.secondary); Text(Formatters.relativeDate.string(from: detail.commit.date)) }
                    if !detail.committer.isEmpty, detail.committer != detail.commit.author {
                        GridRow { Text("Committer").foregroundStyle(.secondary); Text(detail.committer) }
                    }
                    GridRow {
                        Text("SHA").foregroundStyle(.secondary)
                        Text(detail.commit.sha).font(.system(size: 12, design: .monospaced))
                    }
                    GridRow {
                        Text("Parents").foregroundStyle(.secondary)
                        Text(detail.commit.parents.map { String($0.prefix(7)) }.joined(separator: ", "))
                            .font(.system(size: 12, design: .monospaced))
                    }
                    if !detail.commit.refs.isEmpty {
                        GridRow {
                            Text("Refs").foregroundStyle(.secondary)
                            HStack { ForEach(detail.commit.refs, id: \.self) { RefBadge(label: $0, color: Palette.lane(0)) } }
                        }
                    }
                }
                .textSelection(.enabled)
            }
            .font(.system(size: 13))
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
