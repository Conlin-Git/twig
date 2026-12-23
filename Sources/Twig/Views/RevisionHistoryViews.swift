import SwiftUI
import TwigCore

struct RevisionComparisonSheet: View {
    @ObservedObject var repo: RepositoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var base: String
    @State private var tip: String
    @State private var request = 0
    @State private var result: RevisionComparison?
    @State private var error: String?
    @State private var loading = true
    @State private var selection: String?

    init(repo: RepositoryModel, target: RepositoryModel.Target?) {
        self.repo = repo
        let start = target?.revision ?? "HEAD"
        let parent = repo.commits.first(where: { $0.sha == repo.headSHA })?.parents.first
        if target == nil || target?.sha == repo.headSHA {
            _base = State(initialValue: parent ?? start)
            _tip = State(initialValue: start)
        } else {
            _base = State(initialValue: start)
            _tip = State(initialValue: "HEAD")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Compare Revisions").font(.title3.bold()).padding([.horizontal, .top])
            HStack {
                revisionField("From", value: $base)
                Button {
                    (base, tip) = (tip, base)
                    request += 1
                } label: { Image(systemName: "arrow.left.arrow.right") }
                .help("Swap revisions").accessibilityLabel("Swap revisions")
                revisionField("To", value: $tip)
                Button("Compare") { request += 1 }.disabled(base.isEmpty || tip.isEmpty)
            }
            .padding()
            Divider()
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error {
                Text(error).textSelection(.enabled).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else if let result, !result.files.isEmpty {
                HSplitView {
                    List(result.files, selection: $selection) { file in
                        HStack(spacing: 6) {
                            StatusBadge(kind: file.kind)
                            Text(file.path).lineLimit(1).truncationMode(.middle)
                        }
                        .help(file.path)
                        .tag(file.id)
                    }
                    .listStyle(.sidebar)
                    .contextMenu(forSelectionType: String.self) { ids in
                        if let file = result.files.first(where: { ids.contains($0.id) }) { CopyPathButtons(paths: [file.path], directory: repo.directory) }
                    }
                    .copyable { result.files.first { $0.id == selection }?.path }
                    .frame(minWidth: 170, idealWidth: 240)
                    // ZStack 让分栏子视图身份保持不变，切换文件时不重建 HSplitView 的分栏项。
                    ZStack {
                        if let file = result.files.first(where: { $0.id == selection }) {
                            RevisionDiff(source: FileDiffSource(file, scope: .revisions(base: result.base, tip: result.tip),
                                                                in: repo.directory))
                                .frame(minWidth: 380)
                        } else {
                            Text("Select a file").frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                }
            } else {
                Text("These revisions have identical file trees.").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if let result {
                    Text("\(result.base.prefix(8)) → \(result.tip.prefix(8)) · \(result.files.count) changed files")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(12)
        }
        .frame(width: 860, height: 550)
        .task(id: request) {
            loading = true
            result = nil
            error = nil
            do {
                let snapshot = try await RevisionComparison.load(from: base, to: tip, in: repo.directory)
                try Task.checkCancellation()
                result = snapshot
                selection = snapshot.files.first?.id
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func revisionField(_ title: String, value: Binding<String>) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            TextField("Branch, tag or commit", text: value).onSubmit { request += 1 }
            Menu {
                Button("HEAD") { value.wrappedValue = "HEAD" }
                Menu("Branches") {
                    ForEach(repo.branches) { branch in Button(branch.name) { value.wrappedValue = branch.fullName } }
                }
                Menu("Tags") {
                    ForEach(repo.tags) { tag in Button(tag.name) { value.wrappedValue = tag.id } }
                }
            } label: { Image(systemName: "list.bullet") }
            .menuStyle(.borderlessButton).fixedSize().help("Choose revision")
            .accessibilityLabel("Choose " + title.lowercased() + " revision")
        }
    }
}

struct RevisionDiff: View {
    let source: FileDiffSource
    var body: some View {
        VStack(spacing: 0) {
            DiffHeader(file: source.file, directory: source.directory)
            Divider()
            DiffView(source: source, placeholder: "No text changes")
        }
    }
}

struct ReflogSheet: View {
    @ObservedObject var repo: RepositoryModel
    @Environment(\.dismiss) private var dismiss
    @State private var offset = 0
    @State private var entries: [ReflogEntry] = []
    @State private var selection: Int?
    @State private var error: String?
    @State private var loading = true
    @State private var hasNext = false
    private let pageSize = 100

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("HEAD Reflog").font(.title3.bold())
                Text("Recent moves of HEAD in this working tree").foregroundStyle(.secondary)
            }
            .padding()
            Divider()
            List(entries, selection: $selection) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(entry.action).lineLimit(1)
                        Text(entry.author + " · HEAD@{\(entry.id)}").foregroundStyle(.secondary).font(.caption)
                    }
                    Spacer()
                    if let date = entry.date {
                        Text(date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                    }
                    Text(entry.sha.prefix(8)).font(.caption.monospaced())
                }
                .tag(entry.id)
            }
            .listStyle(.inset)
            .contextMenu(forSelectionType: Int.self) { ids in
                if let entry = entries.first(where: { ids.contains($0.id) }) {
                    Button("Copy Commit SHA") { Clipboard.copy(entry.sha) }
                    Button("Copy Action") { Clipboard.copy(entry.action) }
                }
            }
            .copyable { entries.first { $0.id == selection }?.sha }
            .overlay {
                if loading { ProgressView().controlSize(.small) }
                else if let error { Text(error).textSelection(.enabled).padding() }
                else if entries.isEmpty { Text("No reflog entries").foregroundStyle(.secondary) }
            }
            Divider()
            HStack {
                Button("Previous") { offset -= pageSize }.disabled(offset == 0 || loading)
                Button("Next") { offset += pageSize }.disabled(!hasNext || loading)
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Show Commit") {
                    if let entry = entries.first(where: { $0.id == selection }) {
                        dismiss()
                        repo.revealCommit(entry.sha)
                    }
                }
                .keyboardShortcut(.defaultAction).disabled(selection == nil || loading)
            }
            .padding(12)
        }
        .frame(width: 700, height: 490)
        .task(id: offset) {
            entries = []
            selection = nil
            loading = true
            error = nil
            hasNext = false
            do {
                let found = try await ReflogEntry.page(offset: offset, count: pageSize + 1, in: repo.directory)
                try Task.checkCancellation()
                entries = Array(found.prefix(pageSize))
                selection = entries.first?.id
                hasNext = found.count > pageSize
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
