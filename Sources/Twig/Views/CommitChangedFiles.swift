import SwiftUI
import TwigCore

struct CommitChangedFiles: View {
    @ObservedObject var repo: RepositoryModel
    /// 选中文件变化（commitDetailSignal）。
    @ObservedObject var signal: ChangeSignal
    let detail: RepositoryModel.CommitDetail

    private enum Layout: String, CaseIterable {
        case tree = "View as Tree"
        case list = "View as List"
        case combined = "View as Combined List"
    }

    @AppStorage("Twig.commitFiles.layout") private var layout: Layout =
        UserDefaults.standard.bool(forKey: "Twig.commitFiles.flat") ? .list : .tree
    @State private var filter = ""
    @State private var showsFilter = false
    @FocusState private var filterFocused: Bool
    @State private var quickLook: FileChange?
    @State private var historyRequest: HistoryRequest?
    private struct HistoryRequest: Identifiable {
        let id = UUID()
        let path, revision: String
        let blame: Bool
    }
    @State private var sortOrder = [KeyPathComparator(\FileChange.fileName)]
    @State private var prepared: (request: Request, rows: [FileTreeRow], files: [FileChange])?

    private struct Request: Equatable {
        let sha: String
        let layout: Layout
        let query: String
        let sort: [KeyPathComparator<FileChange>]
        let collapsed: Set<String>
    }
    /// 过滤时收起的文件夹，与平时的展开状态分开；改变过滤词后重新展开。
    @State private var collapsedMatches: Set<String> = []

    private var request: Request {
        Request(sha: detail.commit.sha, layout: layout, query: filter, sort: sortOrder, collapsed: filter.isEmpty ? [] : collapsedMatches)
    }

    private var selection: FileChange? { detail.files.first { $0.id == repo.selectedCommitFileID } }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button {
                    showsFilter.toggle()
                    if showsFilter { filterFocused = true } else { filter = "" }
                } label: {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(showsFilter ? Color.accentColor : .secondary)
                        .frame(width: 20, height: 18)
                }
                .accessibilityLabel("Filter").help("Filter")
                Spacer(minLength: 0)
                Button { quickLook = selection } label: { Image(systemName: "eye").frame(width: 20) }
                    .disabled(selection == nil)
                    .accessibilityLabel("Quick Look").help("Show diff side-by-side (spacebar)")
                Menu {
                    Picker("Layout", selection: $layout) {
                        ForEach(Layout.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: { Image(systemName: "list.bullet") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .accessibilityLabel("File list layout").help("File list layout")
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .padding(.leading, 6).padding(.trailing, 16).frame(height: 19)
            if showsFilter {
                HStack(spacing: 4) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Filter", text: $filter).textFieldStyle(.plain).focused($filterFocused)
                        .onExitCommand { showsFilter = false; filter = "" }
                    if !filter.isEmpty {
                        Button { filter = ""; filterFocused = true } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("Clear filter")
                    }
                }
                .font(.system(size: 12)).padding(.horizontal, 5).frame(height: 21)
                .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.secondary.opacity(0.5)))
                .padding(.horizontal, 3).padding(.bottom, 3)
            }
            Divider()
            fileList
                .onKeyPress(.space) {
                    guard let selection else { return .ignored }
                    quickLook = selection
                    return .handled
                }
        }
        .background(Palette.chrome)
        .onChange(of: filter) { _, _ in collapsedMatches = [] }
        .task(id: request) {
            let key = request
            guard key.layout != .tree || !key.query.isEmpty else { prepared = nil; return }
            let files = detail.files
            let worker = Task.detached { () -> ([FileTreeRow], [FileChange]) in
                if key.layout == .combined {
                    let files = FileTree.matchingFiles(files, query: key.query)
                    return ([], files.sorted(using: key.sort))
                }
                let rows = FileTree.displayRows(files, matching: key.query, flat: key.layout == .list)
                return (FileTree.visibleRows(rows, collapsed: key.collapsed), [])
            }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            if !Task.isCancelled { prepared = (key, result.0, result.1) }
        }
        .sheet(item: $historyRequest) { request in
            FileHistorySheet(repo: repo, path: request.path, revision: request.revision, blame: request.blame)
        }
        .sheet(item: $quickLook) { file in
            FileDiffQuickLook(source: FileDiffSource(file, scope: .commit(detail.commit.sha), in: repo.directory))
        }
    }

    @ViewBuilder private var fileList: some View {
        // 新结果算好之前继续显示上一次的，不回到空列表，避免闪烁和滚动位置复位。
        let result = prepared
        if layout == .combined {
            Table(result?.files ?? [], selection: $repo.selectedCommitFileID, sortOrder: $sortOrder) {
                TableColumn("Name", value: \.fileName) { file in
                    HStack(spacing: 5) {
                        StatusBadge(kind: file.kind)
                        CommitFileIcon(name: file.fileName)
                        Text(file.fileName).lineLimit(1).truncationMode(.middle)
                            .strikethrough(file.kind == .deleted)
                    }
                }
                TableColumn("Location", value: \.directory) { file in
                    Text("/" + file.directory).lineLimit(1).truncationMode(.head)
                }
                .width(min: 60, ideal: 80)
            }
            .contextMenu(forSelectionType: String.self) { ids in
                if ids.count == 1, let file = detail.files.first(where: { ids.contains($0.id) }) { fileMenu(file) }
            }
            .copyable { selection?.path }
            .tableStyle(.inset(alternatesRowBackgrounds: false))
            .scrollContentBackground(.hidden)
            .background(Palette.files)
        } else {
            let rows = layout == .tree && filter.isEmpty ? detail.rows : result.flatMap { $0.request.layout == .combined ? nil : $0.rows } ?? detail.rows
            List(selection: $repo.selectedCommitFileID) {
                ForEach(rows) { row in
                    FileTreeRowView(row: row, collapsed: collapsed(row), showFileIcon: true) {
                        guard case .folder(let path) = row.kind else { return }
                        if filter.isEmpty { repo.toggleCommitFolder(path) }
                        else { collapsedMatches.formSymmetricDifference([path]) }
                    }
                    .tag(row.id).listRowSeparator(.hidden)
                    // 方向键跳过文件夹，右侧 diff 不会闪成空白。
                    .selectionDisabled(!row.isFile)
                    .contextMenu {
                        switch row.kind {
                        case .file(let file): fileMenu(file)
                        case .folder(let path): CopyPathButtons(paths: [path], directory: repo.directory)
                        }
                    }
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .background(Palette.files)
            .environment(\.defaultMinListRowHeight, 21)
            .copyable { selection?.path }
            // 换提交后从头显示。
            .id(detail.commit.sha)
        }
    }

    @ViewBuilder private func fileMenu(_ file: FileChange) -> some View {
        // 工作区里可能已经没有这个版本的文件。
        let url = repo.directory.appendingPathComponent(file.path)
        let exists = FileManager.default.fileExists(atPath: url.path)
        Button("Open") { NSWorkspace.shared.open(url) }.disabled(!exists)
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.disabled(!exists)
        Divider()
        Button("File History…") { historyRequest = HistoryRequest(path: file.path, revision: detail.commit.sha, blame: false) }
        Button("Blame / Timeline…") { historyRequest = HistoryRequest(path: file.path, revision: detail.commit.sha, blame: true) }
            .disabled(file.kind == .deleted)
        Divider()
        CopyPathButtons(paths: [file.path], directory: repo.directory)
    }

    private func collapsed(_ row: FileTreeRow) -> Bool {
        guard case .folder(let path) = row.kind else { return false }
        return filter.isEmpty ? repo.collapsedCommitFolders.contains(path) : collapsedMatches.contains(path)
    }
}

struct FileDiffQuickLook: View {
    let source: FileDiffSource
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            DiffView(source: source, toolbarFile: source.file, forceSplit: true, onSpace: { dismiss() })
            Divider()
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }.padding(8)
        }
        .frame(minWidth: 620, idealWidth: 760, minHeight: 320, idealHeight: 460)
        .onKeyPress(.space) { dismiss(); return .handled }
    }
}
