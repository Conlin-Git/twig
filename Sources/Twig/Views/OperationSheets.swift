import SwiftUI
import TwigCore

// 与 Fork 对应的操作弹窗：选项与 Fork 的弹窗一致。

func commitLabel(_ sha: String, _ subject: String) -> some View {
    HStack(spacing: 5) {
        Image(systemName: "smallcircle.filled.circle").font(.system(size: 10)).foregroundStyle(.secondary)
        Text(sha.prefix(7)).foregroundStyle(.secondary)
        Text(subject).lineLimit(1).truncationMode(.tail)
    }
}

@MainActor
func targetLabel(_ target: RepositoryModel.Target, repo: RepositoryModel) -> some View {
    Group {
        if repo.branches.contains(where: { $0.name == target.label }) || repo.tags.contains(where: { $0.name == target.label }) {
            branchLabel(target.label)
        } else {
            commitLabel(target.sha, repo.commits.first { $0.sha == target.sha }?.subject ?? "")
        }
    }
}

private struct ValidationText: View {
    let message: String?
    var body: some View {
        if let message { Text(message).font(.callout).foregroundStyle(.red) }
    }
}

private func trimmed(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

// MARK: - Fetch

struct FetchSheet: View {
    @ObservedObject var repo: RepositoryModel
    @State private var remote = ""
    @State private var all = false

    var body: some View {
        SheetFrame(title: "Fetch", subtitle: "Fetch latest changes from remote repository", actionTitle: "Fetch",
                   actionDisabled: !all && remote.isEmpty) {
            let target = all ? nil : remote
            Task { await repo.fetch(remote: target) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Remote") {
                    Picker("", selection: $remote) {
                        ForEach(repo.remotes, id: \.self) { remote in Label { Text(remote) } icon: { Image(nsImage: MenuIcons.remote) }.tag(remote) }
                    }
                    .labelsHidden()
                    .disabled(all)
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Fetch all remotes", isOn: $all)
                }
            }
        }
        .onAppear {
            let upstreamRemote = repo.currentBranch.flatMap { repo.upstreamRemote(of: $0) }?.remote
            remote = upstreamRemote ?? (repo.remotes.contains("origin") ? "origin" : repo.remotes.first ?? "")
        }
    }
}

// MARK: - 分支

struct NewBranchSheet: View {
    @ObservedObject var repo: RepositoryModel
    let target: RepositoryModel.Target
    @State private var name = ""
    @State private var checkout = true

    private var error: String? {
        let value = trimmed(name)
        if value.isEmpty { return nil }
        if repo.localBranches.contains(where: { $0.name == value }) { return "A branch with this name already exists." }
        return RefName.validationError(value)
    }

    var body: some View {
        SheetFrame(title: "Create Branch", subtitle: "Create new branch", actionTitle: checkout ? "Create and Checkout" : "Create",
                   actionDisabled: trimmed(name).isEmpty || error != nil) {
            let value = trimmed(name)
            Task { await repo.createBranch(value, at: target, checkout: checkout) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Create branch at") { targetLabel(target, repo: repo) }
                FieldRow(label: "Branch name") {
                    TextField("", text: $name, prompt: Text("Enter Branch Name")).textFieldStyle(.roundedBorder).focusedOnAppear()
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Check out after create", isOn: $checkout)
                }
            }
            ValidationText(message: error)
        }
    }
}

struct RenameBranchSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef
    @State private var name: String

    init(repo: RepositoryModel, ref: BranchRef) {
        self.repo = repo
        self.ref = ref
        _name = State(initialValue: ref.name)
    }

    private var error: String? {
        let value = trimmed(name)
        if value.isEmpty || value == ref.name { return nil }
        if repo.localBranches.contains(where: { $0.name == value }) { return "A branch with this name already exists." }
        return RefName.validationError(value)
    }

    var body: some View {
        SheetFrame(title: "Rename Branch", subtitle: "Rename local branch", actionTitle: "Rename",
                   actionDisabled: trimmed(name).isEmpty || trimmed(name) == ref.name || error != nil) {
            let value = trimmed(name)
            Task { await repo.renameBranch(ref, to: value) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Branch") { branchLabel(ref.name) }
                FieldRow(label: "New name") { TextField("", text: $name).textFieldStyle(.roundedBorder).focusedOnAppear() }
            }
            ValidationText(message: error)
        }
    }
}

struct DeleteBranchSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef
    @State private var alsoRemote = false

    var body: some View {
        let upstream = repo.upstreamRemote(of: ref)
        SheetFrame(title: "Delete Branch", subtitle: "Delete local branch from your repository", actionTitle: "Delete",
                   actionDisabled: ref.isHead, isDestructive: true) {
            let remote = alsoRemote && upstream != nil
            Task { await repo.deleteBranch(ref, alsoRemote: remote) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Branch") { branchLabel(ref.name) }
                if let upstream {
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        Toggle(isOn: $alsoRemote) {
                            HStack(spacing: 4) {
                                Text("Also delete remote branch")
                                Image(nsImage: MenuIcons.remote)
                                Text(upstream.name)
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - 标签

struct NewTagSheet: View {
    @ObservedObject var repo: RepositoryModel
    let target: RepositoryModel.Target
    @State private var name = ""
    @State private var message = ""
    @State private var push = false

    private var error: String? {
        let value = trimmed(name)
        if value.isEmpty { return nil }
        if repo.tags.contains(where: { $0.name == value }) { return "A tag with this name already exists." }
        return RefName.validationError(value)
    }

    var body: some View {
        SheetFrame(title: "Create Tag", subtitle: "Create annotated tag", actionTitle: "Create",
                   actionDisabled: trimmed(name).isEmpty || error != nil) {
            let value = trimmed(name), text = message, pushToAll = push
            Task { await repo.createTag(value, at: target, message: text, pushToAllRemotes: pushToAll) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Create tag at") { targetLabel(target, repo: repo) }
                FieldRow(label: "Tag name") {
                    TextField("", text: $name, prompt: Text("Enter Tag Name")).textFieldStyle(.roundedBorder).focusedOnAppear()
                }
                GridRow(alignment: .top) {
                    Text("Message:").gridColumnAlignment(.trailing)
                    TextEditor(text: $message)
                        .font(.system(size: 12))
                        .frame(height: 70)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.2)))
                        .overlay(alignment: .topLeading) {
                            if message.isEmpty {
                                Text("optional").foregroundStyle(.tertiary).padding(.leading, 5).allowsHitTesting(false)
                            }
                        }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Push to all remotes", isOn: $push).disabled(repo.remotes.isEmpty)
                }
            }
            ValidationText(message: error)
        }
    }
}

struct DeleteTagSheet: View {
    @ObservedObject var repo: RepositoryModel
    let tag: TagRef
    @State private var fromRemotes = false

    var body: some View {
        SheetFrame(title: "Delete Tag", subtitle: "Delete tag from your repository", actionTitle: "Delete Tag", actionDisabled: false,
                   isDestructive: true) {
            let remote = fromRemotes
            Task { await repo.deleteTag(tag, fromRemotes: remote) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Tag") {
                    HStack(spacing: 4) { Image(systemName: "tag").foregroundStyle(.secondary); Text(tag.name) }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    Toggle("Delete tag from remote repositories", isOn: $fromRemotes).disabled(repo.remotes.isEmpty)
                }
            }
        }
    }
}

// MARK: - 变基 / 重置

struct RebaseSheet: View {
    @ObservedObject var repo: RepositoryModel
    let target: RepositoryModel.Target
    @State private var updateRefs = false
    @State private var autostash = false

    var body: some View {
        SheetFrame(title: "Rebase", subtitle: "Copy commits from one branch to another", actionTitle: "Submit",
                   actionDisabled: repo.headBranch == nil) {
            let update = updateRefs, stash = autostash
            Task { await repo.rebase(onto: target, updateRefs: update, autostash: stash) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Rebase") { branchLabel(repo.headBranch ?? "HEAD") }
                FieldRow(label: "On") { targetLabel(target, repo: repo) }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Update dependent branches", isOn: $updateRefs)
                        Toggle("Stash and reapply local changes", isOn: $autostash)
                    }
                }
            }
        }
    }
}

struct ResetSheet: View {
    @ObservedObject var repo: RepositoryModel
    let commit: Commit
    @State var mode = ResetMode.mixed

    var body: some View {
        SheetFrame(title: "Reset Current Branch to Revision",
                   subtitle: "Move the '\(repo.headBranch ?? "HEAD")' branch head to the selected revision",
                   actionTitle: "Reset", actionDisabled: false, isDestructive: mode == .hard, confirmation: mode == .hard ? {
                       // 确认期间切换了分支时，重置的就不是刚才确认的那个了。
                       let head = repo.headTarget
                       let confirmed = await repo.confirm("Reset '\(repo.headBranch ?? "HEAD")' to \(commit.shortSHA) and discard all local changes?",
                                                          "Uncommitted changes in tracked files cannot be recovered.", "Reset Hard", destructive: true)
                       return confirmed && repo.headTarget == head
                   } : nil) {
            let selected = mode
            Task { await repo.reset(to: commit, mode: selected) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Branch") { branchLabel(repo.headBranch ?? "HEAD") }
                FieldRow(label: "Move to") { commitLabel(commit.sha, commit.subject) }
                FieldRow(label: "Reset Type") {
                    Picker("", selection: $mode) {
                        ForEach(ResetMode.allCases) { mode in
                            Text("\(mode.title)    \(mode.forkDetail)").tag(mode)
                        }
                    }
                    .labelsHidden()
                }
            }
            if mode == .hard { RiskNote(text: "Uncommitted changes in tracked files will be permanently lost.") }
        }
    }
}

extension ResetMode {
    /// Fork 弹窗里的说明文字。
    var forkDetail: String {
        switch self {
        case .soft: "Keep the index and files"
        case .mixed: "Keep files, reset the index"
        case .hard: "Discard local changes"
        }
    }
}

// MARK: - Cherry-pick / Revert

struct CherryPickSheet: View {
    @ObservedObject var repo: RepositoryModel
    let commit: Commit
    /// true 为 Revert。
    let revert: Bool
    @State private var mainline = 1
    @State private var commitChanges = true
    @State private var appendOrigin = false
    @State private var willConflict: Bool?
    @State private var parentSubjects: [String: String] = [:]

    private var isMerge: Bool { commit.parents.count > 1 }

    var body: some View {
        SheetFrame(title: revert ? "Revert" : "Cherry Pick",
                   subtitle: revert ? "Revert the changes of the individual commit" : "Apply changes of the individual commit",
                   actionTitle: revert ? "Revert" : "Cherry Pick", actionDisabled: false, footer: { footer }) {
            let parent = isMerge ? mainline : nil, commitIt = commitChanges, origin = appendOrigin
            Task {
                if revert {
                    await repo.revert(commit, mainline: parent, commitChanges: commitIt)
                } else {
                    await repo.cherryPick(commit, mainline: parent, commitChanges: commitIt, appendOrigin: origin)
                }
            }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Commit to apply") { commitLabel(commit.sha, commit.subject) }
                if isMerge {
                    FieldRow(label: "Mainline parent") {
                        Picker("", selection: $mainline) {
                            ForEach(Array(commit.parents.enumerated()), id: \.offset) { index, sha in
                                Text("\(sha.prefix(7)) \(parentSubjects[sha] ?? "")").tag(index + 1)
                            }
                        }
                        .labelsHidden()
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Commit the changes", isOn: $commitChanges)
                        if !revert {
                            Toggle("Append origin to commit message", isOn: $appendOrigin).disabled(!commitChanges)
                        }
                    }
                }
            }
        }
        .task(id: mainline) {
            willConflict = nil
            let prediction = await repo.willConflict(commit, mainline: mainline, revert: revert)
            if !Task.isCancelled { willConflict = prediction }
        }
        .task {
            for sha in commit.parents {
                if let known = repo.commits.first(where: { $0.sha == sha })?.subject {
                    parentSubjects[sha] = known
                } else if let output = try? await Git.run(["log", "-1", "--format=%s", sha], in: repo.directory, readOnly: true) {
                    parentSubjects[sha] = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
        }
    }

    @ViewBuilder private var footer: some View {
        switch willConflict {
        case true?:
            Label("\(revert ? "Revert" : "Cherry pick") will cause conflicts", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor).font(.system(size: 12))
        case false?:
            Label("\(revert ? "Revert" : "Cherry pick") can be done without conflicts", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).font(.system(size: 12))
        case nil:
            EmptyView()
        }
    }
}

// MARK: - 交互式变基

struct InteractiveRebaseSheet: View {
    @ObservedObject var repo: RepositoryModel
    let base: RepositoryModel.Target
    var preset: (sha: String, action: RebaseAction)? = nil
    /// 新的在前（与 Fork 一致）；执行时反转为 git 的 todo 顺序。
    @State private var items: [RebaseItem] = []
    @State private var plan: InteractiveRebase.Plan?
    @State private var selection: String?
    @State private var updateRefs = false
    @State private var loading = true
    @State private var loadError: String?
    @Environment(\.repositoryBusy) private var busy
    @Environment(\.dismiss) private var dismiss

    private var validation: String? { loading ? nil : InteractiveRebase.validate(items.reversed()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Rebase:").foregroundStyle(.secondary)
                branchLabel(repo.headBranch ?? "HEAD")
                Spacer().frame(width: 24)
                Text("On:").foregroundStyle(.secondary)
                targetLabel(base, repo: repo)
                Spacer()
                Toggle("Update dependent branches", isOn: $updateRefs)
            }
            .padding(12)
            Divider()
            List(selection: $selection) {
                ForEach($items) { $item in
                    HStack(spacing: 10) {
                        Picker("", selection: $item.action) {
                            ForEach(RebaseAction.forkOrder) { action in
                                Text(action.title).tag(action)
                            }
                        }
                        .labelsHidden()
                        .frame(width: 100)
                        Circle().fill(item.action.color).frame(width: 8, height: 8)
                        Text(item.action == .reword ? item.newMessage.components(separatedBy: "\n").first ?? "" : item.subject)
                            .lineLimit(1)
                            .strikethrough(item.action == .drop)
                            .foregroundStyle(item.action == .drop ? .secondary : .primary)
                        Spacer()
                        Text(item.sha.prefix(7)).foregroundStyle(.secondary).font(.system(size: 12, design: .monospaced))
                    }
                    .tag(item.id)
                }
                .onMove { items.move(fromOffsets: $0, toOffset: $1) }
            }
            .listStyle(.inset)
            .frame(minHeight: 220)
            .overlay {
                if loading { ProgressView() }
                else if let loadError { Text(loadError).foregroundStyle(.secondary).textSelection(.enabled).padding() }
                else if items.isEmpty { Text("No commits to rebase").foregroundStyle(.secondary) }
            }
            if let index = items.firstIndex(where: { $0.id == selection }), items[index].action == .reword {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text("New commit message").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    TextEditor(text: $items[index].newMessage)
                        .font(.system(size: 12))
                        .frame(height: 80)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.2)))
                }
                .padding(12)
            }
            Divider()
            HStack {
                Button("Move up") { move(-1) }.disabled(!canMove(-1)).keyboardShortcut(.upArrow, modifiers: .command)
                Button("Move down") { move(1) }.disabled(!canMove(1)).keyboardShortcut(.downArrow, modifiers: .command)
                if let validation {
                    Text(validation).font(.callout).foregroundStyle(.red).lineLimit(2)
                }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Rebase") {
                    guard let plan else { return }
                    let todo = Array(items.reversed()), update = updateRefs
                    dismiss()
                    Task { await repo.interactiveRebase(todo, plan: plan, updateRefs: update) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(loading || items.isEmpty || validation != nil || busy)
            }
            .padding(12)
        }
        .font(.system(size: 13))
        .frame(width: 760, height: 520)
        .task {
            do {
                let loaded = try await InteractiveRebase.load(base: base.revision, in: repo.directory)
                plan = loaded
                items = loaded.items.reversed()
                if let preset {
                    guard let index = items.firstIndex(where: { $0.sha == preset.sha }) else {
                        items = []
                        plan = nil
                        loadError = "The selected commit is no longer part of this rebase."
                        loading = false
                        return
                    }
                    items[index].action = preset.action
                    selection = preset.sha
                } else {
                    selection = items.first?.id
                }
            } catch {
                loadError = error.localizedDescription
            }
            loading = false
        }
    }

    private func canMove(_ offset: Int) -> Bool {
        guard let index = items.firstIndex(where: { $0.id == selection }) else { return false }
        return items.indices.contains(index + offset)
    }

    private func move(_ offset: Int) {
        guard canMove(offset), let index = items.firstIndex(where: { $0.id == selection }) else { return }
        items.swapAt(index, index + offset)
    }
}

extension RebaseAction {
    /// Fork 菜单中的顺序。
    static let forkOrder: [RebaseAction] = [.pick, .edit, .reword, .squash, .fixup, .drop]

    var color: Color {
        switch self {
        case .pick: .green
        case .edit, .reword: .orange
        case .squash, .fixup: .gray
        case .drop: .red
        }
    }
}

// MARK: - Compare to Local Changes

struct CompareSheet: View {
    @ObservedObject var repo: RepositoryModel
    let commit: Commit
    @State private var files: [FileChange] = []
    @State private var rows: [FileTreeRow] = []
    @State private var selection: String?
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Compare").font(.system(size: 13, weight: .bold))
                commitLabel(commit.sha, commit.subject)
                Text("to Local Changes").font(.system(size: 13, weight: .bold))
                Spacer()
            }
            .padding(12)
            Divider()
            HSplitView {
                List(selection: $selection) {
                    ForEach(rows) { row in
                        FileTreeRowView(row: row).tag(row.id).listRowSeparator(.hidden).selectionDisabled(!row.isFile)
                    }
                }
                .listStyle(.plain)
                .contextMenu(forSelectionType: String.self) { ids in
                    if let file = files.first(where: { ids.contains($0.id) }) { CopyPathButtons(paths: [file.path], directory: repo.directory) }
                }
                .copyable { files.first { $0.id == selection }?.path }
                .frame(minWidth: 220, idealWidth: 280)
                VStack(spacing: 0) {
                    let file = files.first { $0.id == selection }
                    DiffHeader(file: file, directory: repo.directory)
                    Divider()
                    DiffView(source: file.map { FileDiffSource($0, scope: .compare(commit.sha), in: repo.directory) }, placeholder: loading ? "Loading…" : files.isEmpty ? "No changes" : "Select a file")
                        .id(selection)
                }
                .frame(minWidth: 420)
            }
            Divider()
            HStack {
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 960, height: 620)
        .onExitCommand { dismiss() }
        .task {
            let changes = await repo.compareFiles(commit)
            rows = await Task.detached { FileTree.rows(for: changes) }.value
            files = changes
            selection = files.first?.id
            loading = false
        }
    }
}

// MARK: - 储藏

struct SaveStashSheet: View {
    @ObservedObject var repo: RepositoryModel
    /// 为空时储藏全部改动。
    let files: [FileChange]
    var snapshot = false
    @State private var message = ""
    @State private var stageNewFiles = true

    var body: some View {
        SheetFrame(title: snapshot ? "Save snapshot" : "Save stash", subtitle: snapshot
                   ? "Save your local changes to a new stash, but keep them in the working directory"
                   : files.isEmpty ? "Save your local changes to a new stash"
                   : "Save \(files.count) selected file\(files.count == 1 ? "" : "s") to a new stash",
                   actionTitle: snapshot ? "Save Snapshot" : "Save Stash",
                   actionDisabled: repo.status.isEmpty || (snapshot && !stageNewFiles && repo.status.all.allSatisfy { $0.kind == .untracked })) {
            let text = message, stage = stageNewFiles
            Task {
                if snapshot { await repo.saveSnapshot(message: text, stageNewFiles: stage) }
                else { await repo.saveStash(message: text, files: files, stageNewFiles: stage) }
            }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Message") {
                    TextField("", text: $message, prompt: Text("Stash message (optional)")).textFieldStyle(.roundedBorder).focusedOnAppear()
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Stage new files", isOn: $stageNewFiles)
                        Text("Stash will ignore new files until you stage them").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct LeanSettingsSheet: View {
    @ObservedObject var repo: RepositoryModel
    @State private var mainBranch = ""

    var body: some View {
        SheetFrame(title: "Lean Branching", subtitle: repo.directory.lastPathComponent, actionTitle: "Save",
                   actionDisabled: !repo.localBranches.contains { $0.name == mainBranch }) {
            repo.setLeanMainBranch(mainBranch)
        } content: {
            Grid(alignment: .leading) {
                FieldRow(label: "Main Branch") {
                    Picker("Main Branch", selection: $mainBranch) {
                        ForEach(repo.localBranches) { branch in Text(branch.name).tag(branch.name) }
                    }.labelsHidden()
                }
            }
        }
        .onAppear { mainBranch = repo.leanMainBranch?.name ?? "" }
    }
}

struct ApplyStashSheet: View {
    @ObservedObject var repo: RepositoryModel
    let stash: StashEntry
    @State private var deleteAfter = false

    var body: some View {
        SheetFrame(title: "Apply Stash", subtitle: "Apply changes of the stash to your working directory", actionTitle: "Apply",
                   actionDisabled: false) {
            let delete = deleteAfter
            Task { await repo.applyStash(stash, deleteAfterApplying: delete) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Stash") {
                    HStack(spacing: 4) {
                        Image(systemName: "archivebox").foregroundStyle(.secondary)
                        Text(stash.ref).foregroundStyle(.secondary)
                        Text(stash.message).lineLimit(1)
                    }
                }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Toggle("Delete stash after applying", isOn: $deleteAfter)
                        Text("Stash will not be deleted if a conflict occurs").font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct RenameStashSheet: View {
    @ObservedObject var repo: RepositoryModel
    let stash: StashEntry
    @State private var message: String

    init(repo: RepositoryModel, stash: StashEntry) {
        self.repo = repo
        self.stash = stash
        _message = State(initialValue: stash.title)
    }

    var body: some View {
        SheetFrame(title: "Rename Stash", subtitle: "Change the stash message", actionTitle: "Rename",
                   actionDisabled: trimmed(message).isEmpty || trimmed(message) == stash.title) {
            let text = trimmed(message)
            Task { await repo.renameStash(stash, to: text) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Message") { TextField("", text: $message).textFieldStyle(.roundedBorder).focusedOnAppear() }
            }
        }
    }
}

// MARK: - 远程

struct RemoteSheet: View {
    @ObservedObject var repo: RepositoryModel
    /// nil 为新增。
    let original: String?
    @State private var name = ""
    @State private var url = ""

    private var error: String? {
        let value = trimmed(name)
        if value.isEmpty { return nil }
        if value != original, repo.remotes.contains(value) { return "A remote with this name already exists." }
        return RefName.validationError(value)
    }

    var body: some View {
        SheetFrame(title: original == nil ? "Add New Remote" : "Edit Remote",
                   subtitle: original == nil ? "Add new remote repository" : "Edit remote repository",
                   actionTitle: original == nil ? "Add New Remote" : "Save",
                   actionDisabled: trimmed(name).isEmpty || trimmed(url).isEmpty || error != nil) {
            let newName = trimmed(name), newURL = trimmed(url)
            Task { await repo.saveRemote(original: original, name: newName, url: newURL) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Name") { TextField("", text: $name, prompt: Text("origin")).textFieldStyle(.roundedBorder).focusedOnAppear() }
                FieldRow(label: "URL") { TextField("", text: $url, prompt: Text("Remote URL")).textFieldStyle(.roundedBorder) }
            }
            ValidationText(message: error)
        }
        .task {
            guard let original else { if repo.remotes.isEmpty { name = "origin" }; return }
            name = original
            url = await repo.remoteURL(original)
        }
    }
}

// MARK: - Ignore

struct IgnoreSheet: View {
    @ObservedObject var repo: RepositoryModel
    @State private var pattern: String
    @State private var matches: [String] = []
    @State private var error: String?
    @State private var loading = false

    private struct Request: Equatable {
        let text: String
        let version: Int
    }

    init(repo: RepositoryModel, initial: String) {
        self.repo = repo
        // 文件名里包含换行时不能把它拆成多条忽略规则。
        _pattern = State(initialValue: initial.contains(where: \.isNewline) ? "" : initial)
    }

    var body: some View {
        let request = Request(text: pattern, version: repo.unstagedRowsVersion)
        let rules = IgnoreRule.patterns(pattern)
        SheetFrame(title: "Add to .gitignore", subtitle: "Enter one pattern per line. Tracked files are unaffected.",
                   actionTitle: "Add", actionDisabled: rules.isEmpty || error != nil) {
            Task { await repo.ignore(patterns: rules) }
        } content: {
            VStack(alignment: .leading, spacing: 6) {
                TextEditor(text: $pattern).font(.system(.body, design: .monospaced))
                    .frame(height: 70).overlay(Rectangle().stroke(.quaternary))
                    .accessibilityLabel("Ignore patterns").focusedOnAppear()
                if let error { Text(error).foregroundStyle(.red).font(.caption) }
                else {
                    Text(loading ? "Checking patterns…" : "Matching untracked files (\(matches.count))")
                        .font(.caption).foregroundStyle(.secondary)
                    List(matches, id: \.self) { Text(verbatim: $0).lineLimit(1).truncationMode(.middle).help($0) }
                        .listStyle(.inset).frame(height: 105)
                }
            }
        }
        .task(id: request) {
            matches = []
            error = nil
            loading = !rules.isEmpty
            guard loading else { return }
            do {
                try await Task.sleep(for: .milliseconds(180))
                let paths = repo.status.unstaged.filter { $0.kind == .untracked }.map(\.path)
                let result = try await IgnoreRule.preview(rules, untracked: paths)
                try Task.checkCancellation()
                matches = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

// MARK: - Worktree

/// Fork 的两个工作树弹窗：
/// - ref 不为 nil：Checkout Branch as Worktree（Local branch + Location）。
/// - ref 为 nil：Repository › New Worktree… 的 Create Worktree（Start at + Branch name + Location，总是新建分支）。
struct NewWorktreeSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef?
    @State private var start = ""
    @State private var newBranch = ""
    @State private var path = ""
    @State private var pathEdited = false

    private var branchName: String { ref?.name ?? trimmed(newBranch) }
    private var startRefs: [BranchRef] { repo.localBranches + repo.remoteBranches }

    private var error: String? {
        if let ref, let other = repo.worktree(checkingOut: ref.name) {
            return "'\(ref.name)' is already checked out at \(other.path)."
        }
        if ref == nil, !trimmed(newBranch).isEmpty {
            if repo.localBranches.contains(where: { $0.name == trimmed(newBranch) }) { return "A branch with this name already exists." }
            if let message = RefName.validationError(trimmed(newBranch)) { return message }
        }
        let value = expanded(path)
        if !value.isEmpty, FileManager.default.fileExists(atPath: value),
           !((try? FileManager.default.contentsOfDirectory(atPath: value))?.isEmpty ?? false) {
            return "The folder already exists and is not empty."
        }
        return nil
    }

    var body: some View {
        SheetFrame(title: ref == nil ? "Create Worktree" : "Checkout Branch as Worktree",
                   subtitle: ref == nil ? "Create branch and checkout it in a separate worktree" : "Checkout branch in separate worktree",
                   actionTitle: "Create",
                   actionDisabled: branchName.isEmpty || expanded(path).isEmpty || error != nil || (ref == nil && start.isEmpty)) {
            let target = expanded(path), name = branchName, from = start
            Task {
                if ref != nil {
                    await repo.addWorktree(path: target, existing: name, newBranch: nil, start: "", track: false)
                } else {
                    await repo.addWorktree(path: target, existing: nil, newBranch: name, start: from, track: false)
                }
            }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                if let ref {
                    FieldRow(label: "Local branch") { branchLabel(ref.name) }
                } else {
                    FieldRow(label: "Start at") {
                        Picker("", selection: $start) {
                            ForEach(startRefs) { ref in
                                Label { Text(ref.name) } icon: { Image(nsImage: ref.isRemote ? MenuIcons.remote : MenuIcons.branch) }
                                    .tag(ref.name)
                            }
                        }
                        .labelsHidden()
                    }
                    FieldRow(label: "Branch name") {
                        TextField("", text: $newBranch, prompt: Text("Enter Branch Name")).textFieldStyle(.roundedBorder).focusedOnAppear()
                    }
                }
                FieldRow(label: "Location") {
                    HStack(spacing: 4) {
                        let location = TextField("", text: Binding(get: { path }, set: { path = $0; pathEdited = true }))
                            .textFieldStyle(.roundedBorder)
                        if ref == nil { location } else { location.focusedOnAppear() }
                        Button { choose() } label: { Image(systemName: "folder") }
                            .buttonStyle(.borderless)
                            .help("Choose location")
                    }
                }
            }
            ValidationText(message: error)
        }
        .onAppear {
            start = repo.headBranch ?? repo.localBranches.first?.name ?? ""
            updatePath()
        }
        .onChange(of: branchName) { _, _ in updatePath() }
    }

    private func expanded(_ text: String) -> String { (trimmed(text) as NSString).expandingTildeInPath }

    private func updatePath() {
        guard !pathEdited else { return }
        path = branchName.isEmpty ? "" : (repo.defaultWorktreePath(for: branchName) as NSString).abbreviatingWithTildeInPath
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: (repo.defaultWorktreePath(for: "x") as NSString).deletingLastPathComponent)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        // 选的是空目录就直接用；否则在其中按分支名建子目录。
        let empty = (try? FileManager.default.contentsOfDirectory(atPath: url.path))?.isEmpty ?? false
        let name = (repo.defaultWorktreePath(for: branchName.isEmpty ? "worktree" : branchName) as NSString).lastPathComponent
        path = ((empty ? url.path : url.appendingPathComponent(name).path) as NSString).abbreviatingWithTildeInPath
        pathEdited = true
    }
}
