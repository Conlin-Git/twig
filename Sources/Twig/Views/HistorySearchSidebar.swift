import SwiftUI
import TwigCore

/// 搜索提交的条件与结果。由仓库模型持有，切回 Repository 再切回来、切换标签都不会丢。
@MainActor
final class HistorySearchModel: ObservableObject {
    static let page = 50
    @Published var field = HistorySearch.Field.message { didSet { if oldValue != field { search() } } }
    @Published var query = ""
    @Published private(set) var submitted = ""
    @Published private(set) var offset = 0
    @Published private(set) var results: [HistorySearch.Hit] = []
    @Published private(set) var loading = false
    @Published private(set) var hasNext = false
    @Published private(set) var error: String?
    private let pager: HistorySearch.Pager
    private var task: Task<Void, Never>?
    private var revision = 0
    private var stale = false
    /// 搜索页是否在显示。引用变化后只有看得见时才重新查询，搜索 diff 内容可能很慢。
    var isVisible = false { didSet { if isVisible, stale { load(offset: offset, keepingResults: true) } } }

    init(pager: HistorySearch.Pager) { self.pager = pager }

    func search() {
        submitted = query
        load(offset: 0)
    }

    func turnPage(_ pages: Int) { load(offset: max(0, offset + pages * Self.page)) }

    func cancel() { task?.cancel() }

    /// 有了新提交或引用变化：留在当前页更新结果，不清空、不跳回第一页。
    func referencesChanged(to revision: Int) {
        self.revision = revision
        guard !submitted.isEmpty else { return }
        stale = true
        if isVisible { load(offset: offset, keepingResults: !loading) }
    }

    private func load(offset next: Int, keepingResults: Bool = false) {
        task?.cancel()
        stale = false
        offset = next
        if !keepingResults {
            error = nil
            results = []
            hasNext = false
            loading = !submitted.isEmpty
        }
        guard !submitted.isEmpty else { return }
        let term = submitted, field = field, revision = revision, pager = pager
        task = Task { [weak self] in
            do {
                let found = try await pager.find(term, by: field, limit: Self.page + 1, offset: next, revision: revision)
                guard !Task.isCancelled, let self else { return }
                // 更新后这一页已经没有内容，回到第一页。
                if keepingResults, found.isEmpty, next > 0 { load(offset: 0, keepingResults: true); return }
                error = nil
                let page = Array(found.prefix(Self.page))
                if results != page { results = page }
                hasNext = found.count > Self.page
                loading = false
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.error = error.localizedDescription
                loading = false
            }
        }
    }
}

struct HistorySearchSidebar: View {
    @ObservedObject var repo: RepositoryModel
    @ObservedObject var selection: ChangeSignal
    @ObservedObject var search: HistorySearchModel
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("Search by", selection: $search.field) {
                ForEach(HistorySearch.Field.allCases, id: \.self) { Text($0.rawValue) }
            }
            .labelsHidden()
            HStack {
                TextField("Search commits", text: $search.query).textFieldStyle(.roundedBorder).focused($focused).onSubmit(search.search)
                Button(action: search.search) { Image(systemName: "magnifyingglass") }.help("Search commits")
            }
            if search.loading { ProgressView().controlSize(.small) }
            else if let error = search.error { Text(error).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            else if !search.submitted.isEmpty && search.results.isEmpty { Text("No matching commits").foregroundStyle(.secondary) }
            List(selection: Binding<String?>(get: { repo.selectedCommitSHA }, set: { if let sha = $0 { repo.revealCommit(sha) } })) {
                ForEach(search.results) { hit in
                    VStack(alignment: .leading) {
                        Text(hit.subject).lineLimit(2)
                        Text(hit.author + " · " + hit.id.prefix(8)).foregroundStyle(.secondary).font(.caption)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // 已选中的行再次点击不会改变选区，由点击直接定位。
                    .overlay { RowClickTarget(reference: "search:" + hit.id) { _ in repo.revealCommit(hit.id) }.accessibilityHidden(true) }
                    .tag(hit.id)
                }
            }
            .listStyle(.sidebar)
            .contextMenu(forSelectionType: String.self) { ids in
                if let hit = search.results.first(where: { ids.contains($0.id) }) {
                    Button("Copy Commit SHA") { Clipboard.copy(hit.id) }
                    Button("Copy Subject") { Clipboard.copy(hit.subject) }
                }
            }
            .copyable { repo.selectedCommitSHA }
            if search.offset > 0 || search.hasNext {
                HStack {
                    Button("Previous") { search.turnPage(-1) }.disabled(search.offset == 0 || search.loading)
                    Spacer()
                    Button("Next") { search.turnPage(1) }.disabled(!search.hasNext || search.loading)
                }
            }
        }
        .padding(8)
        .onAppear { focused = true; search.isVisible = true }
        .onDisappear { search.isVisible = false }
    }
}

extension View {
    /// 焦点在列表里时 ⌘C 复制的文字。
    func copyable(_ text: @escaping () -> String?) -> some View {
        onCopyCommand { text().map { [NSItemProvider(object: $0 as NSString)] } ?? [] }
    }
}
