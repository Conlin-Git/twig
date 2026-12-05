import SwiftUI
import TwigCore

struct FileHistorySheet: View {
    @ObservedObject var repo: RepositoryModel
    let path, revision: String
    @Environment(\.dismiss) private var dismiss
    @State private var blame: Bool
    @State private var entries = [FileHistory.Entry]()
    @State private var selection: String?
    @State private var limit = 100
    @State private var more = false
    @State private var loading = true
    @State private var error: String?

    init(repo: RepositoryModel, path: String, revision: String, blame: Bool) {
        self.repo = repo
        self.path = path
        self.revision = revision
        _blame = State(initialValue: blame)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("File History").font(.headline)
                    Text(path).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
                Spacer()
                Picker("Preview", selection: $blame) {
                    Text("Changes").tag(false)
                    Text("Line Authors").tag(true)
                }
                .labelsHidden().pickerStyle(.segmented).fixedSize()
            }.padding(12)
            Divider()
            HSplitView {
                List(selection: $selection) {
                    ForEach(entries) { entry in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack {
                                StatusBadge(kind: entry.file.kind)
                                Text(entry.subject).lineLimit(2)
                            }
                            Text(entry.author + " · " + entry.id.prefix(8)).foregroundStyle(.secondary).font(.caption)
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption2)
                        }
                        .tag(entry.id)
                        .help(entry.file.path)
                    }
                    if more {
                        Button("Load Earlier Revisions") { limit += 100 }.disabled(loading)
                    }
                }
                .listStyle(.sidebar).frame(minWidth: 190, idealWidth: 240)
                Group {
                    if let entry = entries.first(where: { $0.id == selection }) {
                        if blame {
                            if entry.file.kind == .deleted {
                                Text("This file was deleted in this revision.").foregroundStyle(.secondary)
                            } else {
                                LineAttributionView(repo: repo, revision: entry.id, path: entry.file.path) {
                                    dismiss()
                                    repo.revealCommit($0)
                                }
                                .id(entry.id)
                            }
                        } else {
                            RevisionDiff(source: FileDiffSource(entry.file, scope: .commit(entry.id), in: repo.directory))
                        }
                    } else if loading { ProgressView().controlSize(.small) }
                    else { Text(error ?? "No commits for this path").foregroundStyle(.secondary).textSelection(.enabled) }
                }
                .frame(minWidth: 390, maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack {
                if let error, !entries.isEmpty { Text(error).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                Spacer()
                Button("Show Commit") {
                    if let selection { dismiss(); repo.revealCommit(selection) }
                }
                .disabled(selection == nil)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(10)
        }
        .frame(width: 840, height: 540)
        .task(id: limit) {
            loading = true
            error = nil
            do {
                let found = try await FileHistory.entries(path: path, revision: revision, limit: limit + 1, in: repo.directory)
                try Task.checkCancellation()
                entries = Array(found.prefix(limit))
                more = found.count > limit
                if selection == nil { selection = entries.first?.id }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}

private struct LineAttributionView: View {
    let repo: RepositoryModel
    let revision, path: String
    let reveal: (String) -> Void
    @State private var lines = [FileHistory.Line]()
    @State private var start = 1
    @State private var hasMore = false
    @State private var loading = true
    @State private var error: String?
    private let pageSize = 150

    var body: some View {
        VStack(spacing: 0) {
            if loading { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if lines.isEmpty {
                Text(error ?? "Empty file").foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity).padding()
            } else {
                ScrollView([.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(lines) { line in
                            HStack(spacing: 8) {
                                Button(String(line.sha.prefix(8))) { reveal(line.sha) }
                                    .buttonStyle(.link).help("Show introducing commit")
                                Text(line.author).lineLimit(1).frame(width: 95, alignment: .leading)
                                Text(String(line.id)).foregroundStyle(.secondary).frame(width: 42, alignment: .trailing)
                                Text(verbatim: line.text).textSelection(.enabled)
                            }
                            .font(.system(size: 11, design: .monospaced))
                        }
                    }.padding(8)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            if start > 1 || hasMore {
                Divider()
                HStack {
                    Button("Previous Lines") { start -= pageSize }.disabled(start == 1 || loading)
                    Spacer()
                    Button("Next Lines") { start += pageSize }.disabled(!hasMore || loading)
                }.padding(6)
            }
        }
        .task(id: start) {
            loading = true
            error = nil
            do {
                let found = try await FileHistory.blame(path: path, revision: revision, start: start, count: pageSize + 1, in: repo.directory)
                try Task.checkCancellation()
                lines = Array(found.prefix(pageSize))
                hasMore = found.count > pageSize
            } catch {
                guard !Task.isCancelled else { return }
                lines = []
                hasMore = false
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
