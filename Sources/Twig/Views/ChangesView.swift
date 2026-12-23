import SwiftUI
import TwigCore

/// Local Changes：左侧 Unstaged / Staged 文件树，右侧 diff 与提交区。
struct ChangesView: View {
    @ObservedObject var repo: RepositoryModel
    /// 选中文件与 diff 变化（changeSelectionSignal）。
    @ObservedObject var selection: ChangeSignal

    @State private var pathFilter = ""
    @FocusState private var composer: CommitComposer.Field?
    @AppStorage("Twig.changes.flatPaths") private var flatPaths = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack(spacing: 6) {
                    Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary)
                    TextField("Filter paths", text: $pathFilter)
                        .textFieldStyle(.plain)
                        .accessibilityLabel("Filter changed paths")
                        .onExitCommand { pathFilter = "" }
                    if !pathFilter.isEmpty {
                        Button { pathFilter = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear path filter")
                    }
                    Picker("Path layout", selection: $flatPaths) {
                        Image(systemName: "list.bullet.indent").tag(false).accessibilityLabel("Tree")
                        Image(systemName: "list.bullet").tag(true).accessibilityLabel("List")
                    }
                    .pickerStyle(.segmented).labelsHidden().fixedSize()
                    .help("Show paths as a tree or a list")
                }
                .font(.system(size: 12)).padding(.horizontal, 8).frame(height: 30)
                .background(Palette.chrome)
                Divider()
                VSplitView {
                    FileListPane(repo: repo, selection: selection, staged: false, pathFilter: pathFilter, flatPaths: flatPaths)
                        .frame(minHeight: 120, idealHeight: 420)
                    FileListPane(repo: repo, selection: selection, staged: true, pathFilter: pathFilter, flatPaths: flatPaths)
                        .frame(minHeight: 100, idealHeight: 220)
                }
            }
            .frame(minWidth: 240, idealWidth: 330, maxWidth: 440)

            VStack(spacing: 0) {
                DiffHeader(file: repo.selectedChange, directory: repo.directory)
                Divider()
                if let file = repo.selectedChange, file.kind == .conflicted {
                    ConflictView(repo: repo, file: file).id(file.id)
                } else {
                    DiffView(lines: repo.changeDiff, error: repo.changeDiffError, retry: repo.reloadChangeDiff, source: repo.changeDiffSource,
                             placeholder: repo.status.isEmpty ? "No local changes" : "Select a file to view changes",
                             busy: repo.isBusy, transferHunk: { source, hunk, options in
                                 Task {
                                     guard !repo.isBusy, repo.selectedChange == source.file else { return }
                                     let action = source.file.staged ? "Unstaging" : "Staging"
                                     let target = hunk.lineCount.map { "\($0) lines" } ?? "hunk"
                                     await repo.perform(action + " " + target + "…") {
                                         try await source.transfer(hunk, options: options)
                                     }
                                 }
                             }, discardHunk: { source, patch, options in
                                 Task { await repo.discardPatch(patch, from: source, options: options) }
                             })
                        .id(repo.selectedChange?.id)
                }
                Divider()
                CommitComposer(repo: repo, focus: $composer)
            }
            .frame(minWidth: 360, maxWidth: .infinity)
        }
    }
}

struct FileListPane: View {
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var selection: ChangeSignal
    let staged: Bool

    let pathFilter: String
    let flatPaths: Bool

    @State private var quickLook: FileChange?
    @State private var prepared: (request: WorkingFileDisplay, rows: [FileTreeRow], matches: [FileChange])?
    /// 过滤时收起的文件夹。过滤结果总是先全部展开，与平时的折叠状态互不影响。
    @State private var collapsedMatches: Set<String> = []
    /// 列表里选中的文件夹，按钮对其中的文件生效。
    @State private var folder: String?
    private var files: [FileChange] { staged ? repo.status.staged : repo.status.unstaged }
    private var version: Int { staged ? repo.stagedRowsVersion : repo.unstagedRowsVersion }
    private var display: WorkingFileDisplay {
        WorkingFileDisplay(version: version, filter: pathFilter, flat: flatPaths, collapsed: pathFilter.isEmpty ? [] : collapsedMatches)
    }

    var body: some View {
        let request = display
        let ready = !request.custom || prepared?.request == request
        // 新结果算好之前继续显示上一次的，列表不会先清空再出现。
        let tree = (request: WorkingFileDisplay(version: version, filter: "", flat: false), rows: staged ? repo.stagedRows : repo.unstagedRows)
        let shown = request.custom ? prepared.map { (request: $0.request, rows: $0.rows) } ?? tree : tree
        let matches = pathFilter.isEmpty ? files : prepared?.matches ?? []
        let selected = folder.map { folder in files.filter { $0.path.hasPrefix(folder + "/") } }
            ?? repo.status.selected(repo.selectedChangeIDs, staged: staged)
        let targets = pathFilter.isEmpty ? selected : FileTree.matchingFiles(selected, query: pathFilter)
        let verb = staged ? "Unstage" : "Stage"
        let button = !targets.isEmpty ? verb : pathFilter.isEmpty ? verb + " All" : verb + " Matches"
        VStack(spacing: 0) {
            PaneHeader(title: staged ? "Staged" : "Unstaged") {
                Button(button) {
                    Task {
                        if targets.isEmpty && pathFilter.isEmpty {
                            staged ? await repo.unstageAll() : await repo.stageAll()
                        } else {
                            let files = targets.isEmpty ? matches : targets
                            staged ? await repo.unstage(files) : await repo.stage(files)
                        }
                    }
                }
                .disabled(!ready || matches.isEmpty || repo.isBusy)
            }
            Divider()
            ChangeFileTable(repo: repo, staged: staged, display: shown.request, rows: shown.rows, preview: { quickLook = $0 },
                            toggleFolder: toggle, selectFolder: { folder = $0 })
                .background(Palette.localChangesList)
                .overlay {
                    if ready, !pathFilter.isEmpty, matches.isEmpty {
                        Text("No matching paths").font(.caption).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
        }
        .sheet(item: $quickLook) { file in
            FileDiffQuickLook(source: FileDiffSource(file, scope: .changes, in: repo.directory))
        }
        .onChange(of: pathFilter) { _, _ in collapsedMatches = [] }
        .task(id: request) {
            guard request.custom else { prepared = nil; return }
            let input = files
            let task = Task.detached {
                let matches = FileTree.matchingFiles(input, query: request.filter)
                let rows = FileTree.displayRows(matches, matching: "", flat: request.flat)
                return (rows: request.flat ? rows : FileTree.visibleRows(rows, collapsed: request.collapsed), matches: matches)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { prepared = (request, result.rows, result.matches) }
        }
    }

    private func toggle(_ path: String) {
        guard pathFilter.isEmpty else { collapsedMatches.formSymmetricDifference([path]); return }
        repo.collapsedFolders.formSymmetricDifference([(staged ? "S|" : "U|") + path])
    }
}

struct FileTreeRowView: View {
    let row: FileTreeRow
    var collapsed = false
    var showFileIcon = false
    var onToggle: () -> Void = {}

    var body: some View {
        HStack(spacing: 5) {
            switch row.kind {
            case .folder:
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Image(systemName: "folder.fill").foregroundStyle(Color(red: 0.35, green: 0.65, blue: 0.95))
                Text(row.name).lineLimit(1)
            case .file(let file):
                Spacer().frame(width: 10)
                if file.kind == .conflicted {
                    // Fork 用黄色警告三角标出冲突文件。
                    Image(systemName: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .font(.system(size: 11))
                        .frame(width: 14, height: 14)
                } else {
                    StatusBadge(kind: file.kind)
                }
                if showFileIcon { CommitFileIcon(name: file.fileName) }
                else { Image(systemName: "doc").foregroundStyle(.secondary) }
                Text(row.name).lineLimit(1).truncationMode(.middle)
                    .strikethrough(file.kind == .deleted, color: .secondary)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13))
        .padding(.leading, CGFloat(row.depth) * 14)
        .contentShape(Rectangle())
        .onTapGesture(count: 1) { if case .folder = row.kind { onToggle() } }
        .allowsHitTesting(isFolder)
    }

    private var isFolder: Bool {
        if case .folder = row.kind { return true }
        return false
    }
}

struct CommitComposer: View {
    enum Field { case subject, description }
    @ObservedObject var repo: RepositoryModel
    let focus: FocusState<Field?>.Binding

    private var canCommit: Bool {
        !repo.isBusy && !repo.commitSubject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (repo.amend || repo.isMerging || !repo.status.staged.isEmpty)
    }

    /// ⌘↩ 在整个窗口内有效，但正在别的输入框（路径过滤、分支过滤、搜索）里打字时不提交。
    private func commit() {
        if NSApp.currentEvent?.type == .keyDown, focus.wrappedValue == nil,
           (NSApp.keyWindow?.firstResponder as? NSTextView)?.isFieldEditor == true { NSSound.beep(); return }
        Task { await repo.commit() }
    }

    var body: some View {
        // Fork 的提交区：一个细边框框住单行的 Commit subject 和 Description（随内容增高），下方 Amend 与 Commit。
        VStack(spacing: 8) {
            VStack(spacing: 0) {
                TextField("Commit subject", text: $repo.commitSubject)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .subject)
                    .onSubmit { focus.wrappedValue = .description }
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                Divider()
                TextField("Description", text: $repo.commitDescription, axis: .vertical)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .description)
                    .lineLimit(1...8)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(minHeight: 21)
            }
            .font(.system(size: 12))
            .background(Palette.canvas)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.35), lineWidth: 1))

            HStack {
                Toggle("Amend", isOn: $repo.amend)
                    .disabled(!repo.hasHEAD)
                RecentCommitMessagesButton(repo: repo)
                Spacer()
                Button(repo.amend ? "Amend" : "Commit", action: commit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canCommit)
                    .frame(minWidth: 72)
                Menu {
                    Button(repo.amend ? "Amend and Push…" : "Commit and Push…") {
                        Task { await repo.commit(openPush: true) }
                    }
                    .disabled(repo.headBranch == nil || repo.remotes.isEmpty)
                } label: {
                    Image(systemName: "chevron.down")
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("More commit actions").disabled(!canCommit)
            }
        }
        .padding(.horizontal, 17)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}
