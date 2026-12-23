import SwiftUI
import TwigCore

struct StashContentsView: View {
    @ObservedObject var repo: RepositoryModel
    let sha: String
    @State private var files: [StashFile] = []
    @State private var selection: StashFile?
    @State private var loading = true
    @State private var failure: String?
    @State private var quickLook: StashFile?

    private var stash: StashEntry? { repo.stashes.first { $0.sha == sha } }

    var body: some View {
        VStack(spacing: 0) {
            if let stash {
                HStack {
                    Image(systemName: "archivebox")
                    VStack(alignment: .leading) {
                        Text(stash.title).font(.headline).lineLimit(1)
                        Text(stash.ref + " · " + stash.date.formatted()).font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                    Spacer()
                    Button("Apply Stash…") { repo.sheet = .applyStash(stash) }.disabled(repo.isBusy)
                }
                .padding(12)
                Divider()
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let failure {
                ContentUnavailableView("Could not read stash", systemImage: "exclamationmark.triangle", description: Text(failure))
                    .textSelection(.enabled)
            } else if files.isEmpty {
                ContentUnavailableView("No changed files", systemImage: "archivebox")
            } else {
                HSplitView {
                    List(selection: $selection) {
                        ForEach(StashFile.Group.allCases, id: \.self) { group in
                            let entries = files.filter { $0.group == group }
                            if !entries.isEmpty {
                                Section(group.rawValue) {
                                    ForEach(entries) { entry in
                                        HStack {
                                            StatusBadge(kind: entry.file.kind)
                                            Text(entry.file.path).lineLimit(1).truncationMode(.middle)
                                        }
                                        .tag(entry)
                                        .help(entry.file.path)
                                    }
                                }
                            }
                        }
                    }
                    .listStyle(.sidebar)
                    .contextMenu(forSelectionType: StashFile.self) { entries in
                        if let entry = entries.first {
                            Button("Quick Look Changes") { quickLook = entry }
                            Divider()
                            CopyPathButtons(paths: [entry.file.path], directory: repo.directory)
                        }
                    }
                    .copyable { selection?.file.path }
                    .onKeyPress(.space) {
                        guard let selection else { return .ignored }
                        quickLook = selection
                        return .handled
                    }
                    .frame(minWidth: 160, idealWidth: 225)
                    // ZStack 让分栏子视图身份保持不变，切换文件时不重建 HSplitView 的分栏项。
                    ZStack {
                        DiffView(source: selection?.source(in: repo.directory),
                                 toolbarFile: selection?.file, placeholder: selection == nil ? "Select a file" : "Loading…")
                            .id(selection)
                    }
                    .frame(minWidth: 320)
                }
            }
        }
        .sheet(item: $quickLook) { FileDiffQuickLook(source: $0.source(in: repo.directory)) }
        .onChange(of: stash == nil) { _, removed in if removed { repo.section = .changes } }
        .task {
            guard let stash else { repo.section = .changes; return }
            do {
                let items = try await StashFile.load(stash, in: repo.directory)
                guard !Task.isCancelled else { return }
                files = items
                selection = items.first
            } catch { failure = error.localizedDescription }
            loading = false
        }
    }
}
