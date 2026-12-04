import Foundation
import TwigCore

/// 一个窗口 = 一个工作区，内含若干仓库标签。
@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var repositories: [RepositoryModel] = []
    @Published private(set) var selectedID: UUID?

    var selected: RepositoryModel? { repositories.first { $0.id == selectedID } }

    func replace(with infos: [RepositoryInfo], selectedPath: String?) {
        for repository in repositories { repository.isActive = false }
        repositories = []
        selectedID = nil
        add(infos)
        if let match = repositories.first(where: { $0.directory.path == selectedPath }) { select(match.id) }
    }

    func add(_ infos: [RepositoryInfo]) {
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
        if let firstID { select(firstID) }
        // 后台标签先填充分支和改动标记，首次选中时再加载历史和侧边栏。
        Task { [weak self] in
            for id in addedIDs {
                guard let model = self?.repositories.first(where: { $0.id == id }),
                      !model.isActive, !model.loaded else { continue }
                await model.refresh(.tabSummary)
            }
        }
    }

    func select(_ id: UUID) {
        guard repositories.contains(where: { $0.id == id }) else { return }
        selectedID = id
        for repository in repositories { repository.isActive = repository.id == id }
    }

    func close(_ id: UUID) {
        guard let index = repositories.firstIndex(where: { $0.id == id }) else { return }
        repositories.remove(at: index).isActive = false
        if selectedID == id {
            let next = repositories.indices.contains(index) ? repositories[index] : repositories.last
            selectedID = nil
            if let next { select(next.id) }
        }
    }

    /// 把标签从本窗口取出（拖到其他窗口），仓库状态原样保留。
    func detach(_ id: UUID) -> RepositoryModel? {
        guard let repo = repositories.first(where: { $0.id == id }) else { return nil }
        close(id)
        return repo
    }

    /// 接收从其他窗口拖来的标签；同一仓库已打开时只切换到它。
    func attach(_ repo: RepositoryModel) {
        if let existing = repositories.first(where: { $0.info.root == repo.info.root }) {
            select(existing.id)
            return
        }
        repositories.append(repo)
        select(repo.id)
    }

    func closeOthers(_ id: UUID) {
        for repo in repositories where repo.id != id { repo.isActive = false }
        repositories.removeAll { $0.id != id }
        select(id)
    }

    func selectAdjacent(_ offset: Int) {
        guard let current = repositories.firstIndex(where: { $0.id == selectedID }), !repositories.isEmpty else { return }
        let index = (current + offset + repositories.count) % repositories.count
        select(repositories[index].id)
    }
}
