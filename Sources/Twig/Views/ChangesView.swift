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
                if let file = repo.selectedChange, file.kind == .conflicted {
                    ConflictView(repo: repo, file: file).id(file.id)
                } else {
                    DiffView(lines: repo.changeDiff, source: repo.changeDiffSource,
                             placeholder: repo.status.isEmpty ? "No local changes" : "Select a file to view changes")
                        .id(repo.selectedChange?.id)
                }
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

    private var selectedFiles: [FileChange] { repo.status.selected(repo.selectedChangeIDs, staged: staged) }

    var body: some View {
        VStack(spacing: 0) {
            PaneHeader(title: staged ? "Staged" : "Unstaged") {
                Button(staged ? "Unstage" : "Stage") {
                    let selected = selectedFiles
                    Task {
                        if selected.isEmpty { staged ? await repo.unstageAll() : await repo.stageAll() }
                        else { staged ? await repo.unstage(selected) : await repo.stage(selected) }
                    }
                }
                .disabled(files.isEmpty || repo.isBusy)
            }
            Divider()
            ChangeFileTable(repo: repo, staged: staged)
                .background(Palette.files)
        }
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
    @ObservedObject var repo: RepositoryModel
    @FocusState private var focused: Bool

    private var canCommit: Bool {
        !repo.isBusy && !repo.commitSubject.trimmingCharacters(in: .whitespaces).isEmpty
            && (repo.amend || repo.isMerging || !repo.status.staged.isEmpty)
    }

    var body: some View {
        // Fork 的提交区：一个细边框框住单行的 Commit subject 和 Description（随内容增高），下方 Amend 与 Commit。
        VStack(spacing: 8) {
            VStack(spacing: 0) {
                TextField("Commit subject", text: $repo.commitSubject)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                Divider()
                TextField("Description", text: $repo.commitDescription, axis: .vertical)
                    .textFieldStyle(.plain)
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
                Spacer()
                Button(repo.amend ? "Amend" : "Commit") { Task { await repo.commit() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(!canCommit)
                    .frame(minWidth: 72)
            }
        }
        .padding(.horizontal, 17)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }
}
