import Foundation
import TwigCore

/// 一个窗口 = 一个工作区，内含若干仓库标签。
@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var repositories: [RepositoryModel] = []
    @Published private(set) var selectedID: UUID?

    private var pendingSummaries: [UUID] = []
    private var loadingSummaries = false

    var selected: RepositoryModel? { repositories.first { $0.id == selectedID } }

    func replace(with infos: [RepositoryInfo], selectedPath: String?) {
        for repository in repositories { repository.shutdown() }
        repositories = []
        selectedID = nil
        add(infos)
        if let match = repositories.first(where: { $0.directory.path == selectedPath }) { select(match.id) }
    }

    func add(_ infos: [RepositoryInfo], selectFirst: Bool = true) {
        var firstID: UUID?
        var addedIDs: [UUID] = []
        for info in infos {
            if let existing = repositories.first(where: { $0.info.root == info.root }) {
                firstID = firstID ?? existing.id
                continue
            }
            let model = RepositoryModel(info: info)
            repositories.append(model)
            firstID = firstID ?? model.id
            addedIDs.append(model.id)
        }
        if let firstID, selectFirst || selectedID == nil { select(firstID) }
        // 后台标签先填充分支和改动标记，首次选中时再加载历史和侧边栏。
        pendingSummaries.append(contentsOf: addedIDs)
        guard !loadingSummaries, !pendingSummaries.isEmpty else { return }
        loadingSummaries = true
        Task { [weak self] in
            while let self, !self.pendingSummaries.isEmpty {
                let ids = self.pendingSummaries
                self.pendingSummaries.removeAll(keepingCapacity: true)
                for id in ids {
                    guard let model = self.repositories.first(where: { $0.id == id }),
                          !model.isActive, !model.loaded else { continue }
                    await model.refresh(.tabSummary)
                }
            }
            self?.loadingSummaries = false
        }
    }

    /// Only reorder tabs introduced by the current open request, preserving other tabs and selection.
    func orderNewTabs(_ roots: [URL]) {
        let ranks = Dictionary(uniqueKeysWithValues: roots.enumerated().map { ($0.element, $0.offset) })
        let indices = repositories.indices.filter { ranks[repositories[$0].info.root] != nil }
        let ordered = indices.map { repositories[$0] }.sorted { ranks[$0.info.root]! < ranks[$1.info.root]! }
        guard zip(indices, ordered).contains(where: { repositories[$0.0].id != $0.1.id }) else { return }
        var updated = repositories
        for (index, model) in zip(indices, ordered) { updated[index] = model }
        repositories = updated
    }

    func select(_ id: UUID) {
        guard repositories.contains(where: { $0.id == id }) else { return }
        selectedID = id
        for repository in repositories { repository.isActive = repository.id == id }
    }

    /// 关闭标签并停止这个仓库的后台工作。
    func close(_ id: UUID) { detach(id)?.shutdown() }

    /// 把标签从本窗口取出（拖到其他窗口），仓库状态原样保留。
    @discardableResult
    func detach(_ id: UUID) -> RepositoryModel? {
        guard let index = repositories.firstIndex(where: { $0.id == id }) else { return nil }
        // 先选好相邻标签再移除：每次发布的选中项都在列表里，不会把“无选中”写进已存工作区。
        if selectedID == id, repositories.count > 1 {
            select(repositories[index + 1 < repositories.count ? index + 1 : index - 1].id)
        }
        let repo = repositories.remove(at: index)
        repo.isActive = false
        if repositories.isEmpty { selectedID = nil }
        return repo
    }

    /// 接收从其他窗口拖来的标签，插入到 index 之前（默认在末尾）；同一仓库已打开时只切换到它。
    func attach(_ repo: RepositoryModel, at index: Int? = nil) {
        if let existing = repositories.first(where: { $0.info.root == repo.info.root }) {
            if existing !== repo { repo.shutdown() }
            select(existing.id)
            return
        }
        repositories.insert(repo, at: min(max(index ?? repositories.count, 0), repositories.count))
        select(repo.id)
    }

    /// 在本窗口内移动标签。targetIndex 是移动前列表中的插入位置，count 表示移到末尾。
    func moveRepository(id: UUID, to targetIndex: Int) {
        guard let source = repositories.firstIndex(where: { $0.id == id }) else { return }
        let target = min(max(targetIndex, 0), repositories.count)
        let destination = source < target ? target - 1 : target
        guard source != destination else { return }
        var updated = repositories
        updated.insert(updated.remove(at: source), at: destination)
        repositories = updated
    }

    func closeOthers(_ id: UUID) {
        guard repositories.contains(where: { $0.id == id }) else { return }
        remove { $0.id != id }
    }

    /// 关闭右侧的全部标签；选中的标签在其中时改选 id。
    func closeToRight(of id: UUID) {
        guard let index = repositories.firstIndex(where: { $0.id == id }) else { return }
        let closing = Set(repositories[(index + 1)...].map(\.id))
        remove { closing.contains($0.id) }
    }

    private func remove(where closing: (RepositoryModel) -> Bool) {
        let removed = repositories.filter(closing)
        guard !removed.isEmpty else { return }
        if let keep = repositories.last(where: { !closing($0) }), selected.map(closing) ?? true { select(keep.id) }
        repositories.removeAll(where: closing)
        for repo in removed { repo.shutdown() }
    }

    func selectAdjacent(_ offset: Int) {
        guard let current = repositories.firstIndex(where: { $0.id == selectedID }), !repositories.isEmpty else { return }
        let index = (current + offset + repositories.count) % repositories.count
        select(repositories[index].id)
    }
}
