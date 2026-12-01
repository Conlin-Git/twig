import SwiftUI
import TwigCore

/// Local Changes：左侧 Unstaged / Staged 文件树，右侧 diff 与提交区。
struct ChangesView: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        HSplitView {
            VSplitView {
                FileListPane(repo: repo, staged: false)
                    .frame(minHeight: 120, idealHeight: 420)
                FileListPane(repo: repo, staged: true)
                    .frame(minHeight: 100, idealHeight: 220)
            }
            .frame(minWidth: 240, idealWidth: 330, maxWidth: 440)

            VStack(spacing: 0) {
                DiffHeader(file: repo.selectedChange)
                Divider()
                DiffView(lines: repo.changeDiff,
                         placeholder: repo.status.all.isEmpty ? "No local changes" : "Select a file to view changes")
                Divider()
                CommitComposer(repo: repo)
            }
            .frame(minWidth: 360, maxWidth: .infinity)
        }
    }
}

struct FileListPane: View {
    @ObservedObject var repo: RepositoryModel
    let staged: Bool

    private var files: [FileChange] { staged ? repo.status.staged : repo.status.unstaged }

    private var selection: Binding<Set<String>> {
        Binding(
            get: { repo.selectedChangeIDs.filter { $0.hasPrefix(staged ? "S:" : "U:") } },
            set: { newValue in repo.selectedChangeIDs = Set(newValue.filter { !$0.hasPrefix("D:") }) }
        )
    }

    private var selectedFiles: [FileChange] { files.filter { repo.selectedChangeIDs.contains($0.id) } }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: staged ? "Staged" : "Unstaged") {
                Button(staged ? "Unstage" : "Stage") {
                    let targets = selectedFiles.isEmpty ? files : selectedFiles
                    Task { staged ? await repo.unstage(targets) : await repo.stage(targets) }
                }
                .disabled(files.isEmpty || repo.isBusy)
            }
            Divider()
            List(selection: selection) {
                ForEach(FileTree.rows(for: files, collapsed: collapsedForPane)) { row in
                    FileTreeRowView(row: row, collapsed: isCollapsed(row)) { toggle(row) }
                        .tag(row.id)
                        .listRowSeparator(.hidden)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .contextMenu(forSelectionType: String.self) { ids in
                let targets = files.filter { ids.contains($0.id) }
                if !targets.isEmpty {
                    Button(staged ? "Unstage" : "Stage") { run(targets) }
                    Divider()
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting(targets.map { repo.directory.appendingPathComponent($0.path) })
                    }
                }
            } primaryAction: { ids in
                run(files.filter { ids.contains($0.id) })
            }
        }
    }

    private func run(_ targets: [FileChange]) {
        Task { staged ? await repo.unstage(targets) : await repo.stage(targets) }
    }

    private var prefix: String { staged ? "S|" : "U|" }
    private var collapsedForPane: Set<String> {
        Set(repo.collapsedFolders.filter { $0.hasPrefix(prefix) }.map { String($0.dropFirst(2)) })
    }

    private func isCollapsed(_ row: FileTreeRow) -> Bool {
        if case .folder(let path) = row.kind { return repo.collapsedFolders.contains(prefix + path) }
        return false
    }

    private func toggle(_ row: FileTreeRow) {
        guard case .folder(let path) = row.kind else { return }
        let key = prefix + path
        if repo.collapsedFolders.contains(key) { repo.collapsedFolders.remove(key) } else { repo.collapsedFolders.insert(key) }
    }
}

struct FileTreeRowView: View {
    let row: FileTreeRow
    var collapsed = false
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
                StatusBadge(kind: file.kind)
                Image(systemName: "doc").foregroundStyle(.secondary)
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
    @ObservedObject var repo: RepositoryModel
    @FocusState private var focused: Bool

    private var canCommit: Bool {
        !repo.isBusy && !repo.commitSubject.trimmingCharacters(in: .whitespaces).isEmpty
            && (repo.amend || !repo.status.staged.isEmpty)
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 0) {
                TextField("Commit subject", text: $repo.commitSubject)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                Divider()
                ZStack(alignment: .topLeading) {
                    if repo.commitDescription.isEmpty {
                        Text("Description")
                            .foregroundStyle(.tertiary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                    }
                    TextEditor(text: $repo.commitDescription)
                        .scrollContentBackground(.hidden)
                        .padding(.horizontal, 3)
                        .padding(.vertical, 4)
                }
                .frame(height: 64)
            }
            .font(.system(size: 13))
            .background(Color(nsColor: .textBackgroundColor))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(nsColor: .separatorColor)))

            HStack {
                Toggle("Amend", isOn: $repo.amend)
                    .disabled(!repo.hasHEAD)
                Spacer()
                Button(repo.amend ? "Amend" : "Commit") { Task { await repo.commit() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canCommit)
                    .controlSize(.large)
            }
        }
        .padding(12)
    }
}
