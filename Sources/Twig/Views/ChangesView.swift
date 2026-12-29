import SwiftUI
import TwigCore

/// Local Changes：左侧 Unstaged / Staged 文件树，右侧 diff 与提交区。
struct ChangesView: View {
    @ObservedObject var repo: RepositoryModel
    /// 选中文件与 diff 变化（changeSelectionSignal）。
    @ObservedObject var selection: ChangeSignal

    @State private var pathFilter = ""
    @State private var showsFilter = false
    @FocusState private var filterFocused: Bool
    @State private var quickLook: FileChange?
    @AppStorage("Twig.changes.hideUntracked") private var hideUntracked = false
    @FocusState private var composer: CommitComposer.Field?
    @AppStorage("Twig.changes.flatPaths") private var flatPaths = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                fileToolbar
                Divider()
                VSplitView {
                    FileListPane(repo: repo, selection: selection, staged: false, pathFilter: pathFilter, flatPaths: flatPaths, hideUntracked: hideUntracked)
                        .frame(minHeight: 120, idealHeight: 420)
                    FileListPane(repo: repo, selection: selection, staged: true, pathFilter: pathFilter, flatPaths: flatPaths)
                        .frame(minHeight: 100, idealHeight: 220)
                }
            }
            .frame(minWidth: 200, idealWidth: 270, maxWidth: 440)
            .background(InitialColumnWidth(.changes))

            VStack(spacing: 0) {
                if let file = repo.selectedChange, file.kind == .conflicted {
                    DiffHeader(file: file, directory: repo.directory)
                    Divider()
                    ConflictView(repo: repo, file: file).id(file.id)
                } else {
                    DiffView(lines: repo.changeDiff, error: repo.changeDiffError, retry: repo.reloadChangeDiff, source: repo.changeDiffSource,
                             toolbarFile: repo.selectedChange, contentVersion: repo.changeDiffVersion,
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
        .sheet(item: $quickLook) { file in
            FileDiffQuickLook(source: FileDiffSource(file, scope: .changes, in: repo.directory))
        }
        .onChange(of: repo.focusCommitSubject, initial: true) { _, requested in
            if requested { composer = .subject; repo.didFocusCommitSubject() }
        }
        .onChange(of: hideUntracked) { _, _ in retainVisibleSelection() }
        .onChange(of: pathFilter) { _, _ in retainVisibleSelection() }
        .onChange(of: repo.selectedChangeIDs, initial: true) { _, _ in retainVisibleSelection() }
        .onChange(of: repo.loaded, initial: true) { _, loaded in
            guard loaded, repo.selectedChangeIDs.isEmpty else { return }
            if let first = repo.unstagedRows.lazy.compactMap({ row -> FileChange? in
                guard case .file(let file) = row.kind, !hideUntracked || file.kind != .untracked else { return nil }
                return file
            }).first ?? repo.status.staged.first {
                repo.selectedChangeIDs = [first.id]
            }
        }
    }

    private func retainVisibleSelection() {
        let filter = WorkingFileDisplay(version: 0, filter: pathFilter, flat: flatPaths, hideUntracked: hideUntracked)
        guard filter.filtered, !repo.selectedChangeIDs.isEmpty else { return }
        let status = repo.status, ids = repo.selectedChangeIDs
        let selection = status.selected(ids, staged: false) + status.selected(ids, staged: true)
        let retained = Set(filter.matching(selection).map(\.id))
        if retained != ids { repo.selectedChangeIDs = retained }
    }

    private var fileToolbar: some View {
        let display = WorkingFileDisplay(version: repo.unstagedRowsVersion, filter: pathFilter, flat: flatPaths, hideUntracked: hideUntracked)
        let selection = repo.selectedChange
        let valid = selection.map { $0.kind != .conflicted && !display.matching([$0]).isEmpty } == true
        return VStack(spacing: 2) {
            HStack(spacing: 9) {
                Button {
                    showsFilter.toggle()
                    if !showsFilter { pathFilter = "" }
                } label: {
                    Image(systemName: "magnifyingglass").foregroundStyle(showsFilter ? Color.accentColor : .secondary)
                }.accessibilityLabel("Filter changed paths").help("Filter changed paths")
                Spacer(minLength: 0)
                Button {
                    let files = repo.status.unstaged
                    Task {
                        let matches = await Task.detached { display.matching(files) }.value
                        guard !repo.isBusy, repo.unstagedRowsVersion == display.version,
                              pathFilter == display.filter, hideUntracked == display.hideUntracked else { return }
                        await repo.stage(matches)
                    }
                } label: { Image(systemName: "chevron.down.2").frame(width: 22) }
                .accessibilityLabel(display.filtered ? "Stage Matches" : "Stage All")
                .help(display.filtered ? "Stage matching files" : "Stage All")
                .disabled(repo.status.unstaged.isEmpty || repo.isBusy)
                Button { quickLook = selection } label: { Image(systemName: "eye").frame(width: 20) }
                    .disabled(!valid || repo.selectedChangeIDs.count != 1)
                    .accessibilityLabel("Quick Look").help("Show diff side-by-side (spacebar)")
                Menu {
                    Picker("Layout", selection: $flatPaths) {
                        Text("View as Tree").tag(false)
                        Text("View as List").tag(true)
                    }.pickerStyle(.inline).labelsHidden()
                    Divider()
                    Toggle("Hide Untracked Files", isOn: $hideUntracked)
                } label: { Image(systemName: "list.bullet") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("File list layout").help("File list layout")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(.leading, 10).padding(.trailing, 14).frame(height: 20)
            if showsFilter {
                TextField("Filter paths", text: $pathFilter)
                    .textFieldStyle(.roundedBorder).controlSize(.small)
                    .focused($filterFocused).onAppear { filterFocused = true }
                    .onExitCommand { pathFilter = ""; showsFilter = false }
                    .padding(.horizontal, 4).padding(.bottom, 3)
            }
            if hideUntracked {
                Button("Untracked files hidden · Show") { hideUntracked = false }
                    .buttonStyle(.link).font(.caption).padding(.bottom, 3)
            }
        }.background(Palette.chrome)
    }
}

struct FileListPane: View {
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var selection: ChangeSignal
    let staged: Bool

    let pathFilter: String
    let flatPaths: Bool
    var hideUntracked = false

    @State private var quickLook: FileChange?
    @State private var prepared: (request: WorkingFileDisplay, rows: [FileTreeRow])?
    /// 过滤时收起的文件夹。过滤结果总是先全部展开，与平时的折叠状态互不影响。
    @State private var collapsedMatches: Set<String> = []
    /// 列表里选中的文件夹，按钮对其中的文件生效。
    @State private var folder: String?
    private var files: [FileChange] { staged ? repo.status.staged : repo.status.unstaged }
    private var version: Int { staged ? repo.stagedRowsVersion : repo.unstagedRowsVersion }
    private var display: WorkingFileDisplay {
        WorkingFileDisplay(version: version, filter: pathFilter, flat: flatPaths, collapsed: collapsedMatches, hideUntracked: hideUntracked)
    }

    var body: some View {
        let request = display
        let ready = !request.custom || prepared?.request == request
        // 新结果算好之前继续显示上一次的，列表不会先清空再出现。
        let tree = (request: WorkingFileDisplay(version: version, filter: "", flat: false), rows: staged ? repo.stagedRows : repo.unstagedRows)
        let shown = request.custom ? prepared.map { (request: $0.request, rows: $0.rows) } ?? tree : tree
        let selected = folder.map { folder in files.filter { $0.path.hasPrefix(folder + "/") } }
            ?? repo.status.selected(repo.selectedChangeIDs, staged: staged)
        let targets = request.filtered ? request.matching(selected) : selected
        let verb = staged ? "Unstage" : "Stage"
        VStack(spacing: 0) {
            PaneHeader(title: staged ? "Staged" : "Unstaged") {
                Button(verb) {
                    Task {
                        guard version == request.version, !repo.isBusy, !targets.isEmpty else { return }
                        staged ? await repo.unstage(targets) : await repo.stage(targets)
                    }
                }
                .disabled(!ready || targets.isEmpty || repo.isBusy)
            }
            Divider()
            ChangeFileTable(repo: repo, staged: staged, display: shown.request, rows: shown.rows, preview: { quickLook = $0 },
                            toggleFolder: toggle, selectFolder: { folder = $0 })
                .disabled(!ready)
                .background(Palette.localChangesList)
                .overlay {
                    if ready, !pathFilter.isEmpty, shown.rows.isEmpty {
                        Text("No matching paths").font(.caption).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
        }
        .sheet(item: $quickLook) { file in
            FileDiffQuickLook(source: FileDiffSource(file, scope: .changes, in: repo.directory))
        }
        .onChange(of: pathFilter) { _, _ in collapsedMatches = [] }
        .onChange(of: hideUntracked) { _, _ in collapsedMatches = [] }
        .task(id: request) {
            guard request.custom else { prepared = nil; return }
            let input = files
            let task = Task.detached {
                let matches = request.matching(input)
                let rows = FileTree.displayRows(matches, matching: "", flat: request.flat)
                return request.flat ? rows : FileTree.visibleRows(rows, collapsed: request.collapsed)
            }
            let result = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
            if !Task.isCancelled { prepared = (request, result) }
        }
    }

    private func toggle(_ path: String) {
        guard !display.filtered else { collapsedMatches.formSymmetricDifference([path]); return }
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

    static func title(staged count: Int, amend: Bool) -> String {
        if amend { return "Amend" }
        if count == 0 { return "Commit" }
        return count == 1 ? "Commit 1 File" : "Commit \(count) Files"
    }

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
                HStack(spacing: 4) {
                    TextField("Commit subject", text: $repo.commitSubject)
                        .textFieldStyle(.plain)
                        .focused(focus, equals: .subject)
                        .onSubmit { focus.wrappedValue = .description }
                    RecentCommitMessagesButton(repo: repo)
                }
                .padding(.horizontal, 6).frame(height: 22)
                Divider()
                TextField("Description", text: $repo.commitDescription, axis: .vertical)
                    .textFieldStyle(.plain)
                    .focused(focus, equals: .description)
                    .lineLimit(1...8)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .frame(minHeight: 21)
            }
            .font(.system(size: 13))
            .background(Palette.canvas)
            .overlay(Rectangle().stroke(Color.primary.opacity(0.35), lineWidth: 1))

            HStack {
                Toggle("Amend", isOn: $repo.amend)
                    .disabled(!repo.hasHEAD)
                if repo.hasHEAD && repo.headBranch == nil {
                    Label("Detached HEAD", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).font(.caption).lineLimit(1)
                        .help("Create a branch to keep commits made in detached HEAD state.")
                }
                Spacer(minLength: 0)
                Button(Self.title(staged: repo.status.staged.count, amend: repo.amend), action: commit)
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
        .padding(.top, 18)
        .padding(.bottom, 23)
    }
}
