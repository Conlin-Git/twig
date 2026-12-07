import SwiftUI
import TwigCore

struct HistorySearchSidebar: View {
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var selection: ChangeSignal
    @State private var field = HistorySearch.Field.message
    @State private var query = ""
    @State private var submitted = ""
    @State private var offset = 0
    @State private var generation = 0
    @State private var results: [HistorySearch.Hit] = []
    @State private var loading = false
    @State private var hasNext = false
    @State private var error: String?
    private let page = 50

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Search by", selection: $field) {
                ForEach(HistorySearch.Field.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden()
            .onChange(of: field) { _, _ in search() }
            HStack {
                TextField("Search commits", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button(action: search) { Image(systemName: "magnifyingglass") }.help("Search commits")
            }
            if loading { ProgressView().controlSize(.small) }
            else if let error { Text(error).font(.caption).foregroundStyle(.secondary) }
            else if !submitted.isEmpty && results.isEmpty { Text("No matching commits").foregroundStyle(.secondary) }
            List(selection: Binding<String?>(get: { repo.selectedCommitSHA }, set: { if let sha = $0 { repo.revealCommit(sha) } })) {
                ForEach(results) { hit in
                    VStack(alignment: .leading) {
                        Text(hit.subject).lineLimit(2)
                        Text(hit.author + " · " + hit.id.prefix(8)).foregroundStyle(.secondary).font(.caption)
                    }.tag(hit.id)
                }
            }
            .listStyle(.sidebar)
            if offset > 0 || hasNext {
                HStack {
                    Button("Previous") { offset = max(0, offset - page); generation += 1 }.disabled(offset == 0 || loading)
                    Spacer()
                    Button("Next") { offset += page; generation += 1 }.disabled(!hasNext || loading)
                }
            }
        }
        .padding(8)
        .task(id: generation) {
            error = nil; results = []; hasNext = false; loading = !submitted.isEmpty
            guard !submitted.isEmpty else { return }
            do {
                let found = try await HistorySearch.find(submitted, by: field, limit: page + 1, offset: offset, in: repo.directory)
                guard !Task.isCancelled else { return }
                results = Array(found.prefix(page)); hasNext = found.count > page
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func search() { submitted = query; offset = 0; generation += 1 }
}
