import SwiftUI
import TwigCore

struct CommitTreeView: View {
    let commit: String
    let repo: RepositoryModel
    @State private var selected: CommitTreeItem?

    var body: some View {
        HSplitView {
            List(selection: $selected) {
                CommitTreeLevel(object: commit, parent: Data(), directory: repo.directory)
            }
            .listStyle(.plain)
            .contextMenu(forSelectionType: CommitTreeItem.self) { items in
                if let item = items.first {
                    if item.file.kind == .blob {
                        Button("File History…") { FileHistoryWindow.show(repo, path: item.path, revision: commit, blame: false) }
                        Button("Blame / Timeline…") { FileHistoryWindow.show(repo, path: item.path, revision: commit, blame: true) }
                        Divider()
                    }
                    CopyPathButtons(paths: [item.path], directory: repo.directory)
                }
            }
            .copyable { selected?.path }
            .frame(minWidth: 170, idealWidth: 260, maxWidth: 440)
            // ZStack 让分栏子视图身份保持不变，切换文件时不重建 HSplitView 的分栏项。
            ZStack {
                if let selected, selected.file.kind != .tree {
                    CommitFileView(file: selected.file, directory: repo.directory).id(selected.id)
                } else {
                    Text("Select a file").foregroundStyle(.secondary)
                }
            }
            .frame(minWidth: 220, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// ls-tree 返回的是文件名，完整字节路径才能区分不同目录下的同名文件。
private struct CommitTreeItem: Identifiable, Hashable {
    let id: Data
    let file: CommitFile
    var path: String { String(decoding: id, as: UTF8.self) }

    init(parent: Data, file: CommitFile) {
        self.file = file
        var path = parent
        if !parent.isEmpty { path.append(0x2f) }
        path.append(file.id)
        id = path
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

private struct CommitTreeLevel: View {
    let object: String
    let parent: Data
    let directory: URL
    @State private var items: [CommitTreeItem]?
    @State private var error: String?

    var body: some View {
        if let items {
            ForEach(items) { item in
                if item.file.kind == .tree {
                    CommitTreeFolder(item: item, directory: directory)
                        .listRowSeparator(.hidden)
                } else {
                    Label { Text(item.file.name).lineLimit(1) } icon: {
                        Image(systemName: item.file.kind == .commit ? "arrow.triangle.branch" : "doc")
                            .foregroundStyle(.secondary)
                    }
                    .tag(item)
                    .listRowSeparator(.hidden)
                }
            }
        } else if let error {
            Text(error).foregroundStyle(.secondary).textSelection(.enabled)
        } else {
            ProgressView().controlSize(.small)
                .task {
                    do {
                        let files = try await CommitFile.entries(tree: object, in: directory)
                        try Task.checkCancellation()
                        // 保留 ls-tree 在各组内的排序。
                        items = (files.filter { $0.kind == .tree } + files.filter { $0.kind != .tree })
                            .map { CommitTreeItem(parent: parent, file: $0) }
                    } catch {
                        if !Task.isCancelled { self.error = error.localizedDescription }
                    }
                }
        }
    }
}

private struct CommitTreeFolder: View {
    let item: CommitTreeItem
    let directory: URL
    @State private var expanded = false

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            if expanded {
                CommitTreeLevel(object: item.file.object, parent: item.id, directory: directory)
            }
        } label: {
            Label { Text(item.file.name).lineLimit(1) } icon: {
                Image(systemName: "folder.fill").foregroundStyle(.blue)
            }
        }
        .tag(item)
    }
}

struct CommitFileView: View {
    let file: CommitFile
    let directory: URL
    @State private var loaded: (body: CommitFile.Contents, size: Int?)?
    @State private var image: ImageComparison.Frame?
    @State private var showSource = false
    @State private var error: String?

    private var showPreview: Bool {
        file.kind == .blob && ImageComparison.supports(file.name) && !showSource
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(file.name).lineLimit(1).truncationMode(.head).textSelection(.enabled)
                Spacer()
                if let size = loaded?.size { Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).foregroundStyle(.secondary) }
                if file.kind == .blob, ImageComparison.isSVG(file.name) {
                    ImageSourceToggle(showSource: $showSource)
                }
            }
            .controlSize(.small).font(.caption).padding(6)
            Divider()
            Group {
                if let error { Text(error).textSelection(.enabled) }
                else if let image { ImagePreviewPane(side: .image(image), title: nil) }
                else if let loaded {
                    switch loaded.body {
                    case .text(let text): CommitFileText(text: text)
                    case .binary: Text("Binary file")
                    case .large: Text("This file is too large to preview.")
                    case .submodule: Text("Submodule commit " + file.object).textSelection(.enabled)
                    }
                } else { ProgressView().controlSize(.small) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .task(id: showPreview) {
            loaded = nil
            image = nil
            error = nil
            do {
                if showPreview {
                    let frame = try await ImageComparison.loadBlob(file.object, path: file.name, in: directory)
                    if !Task.isCancelled { image = frame }
                } else {
                    let value = try await file.contents(in: directory)
                    if !Task.isCancelled { loaded = value }
                }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }

}

private struct CommitFileText: NSViewRepresentable {
    let text: String
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let editor = scroll.documentView as? NSTextView {
            editor.isEditable = false
            editor.usesFindBar = true
            editor.isIncrementalSearchingEnabled = true
            editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            editor.string = text
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let editor = scroll.documentView as? NSTextView, editor.string != text { editor.string = text }
    }
}
