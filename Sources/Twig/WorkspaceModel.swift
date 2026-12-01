import Foundation
import TwigCore

/// 一个窗口 = 一个工作区，内含若干仓库标签。
@MainActor
final class WorkspaceModel: ObservableObject {
    @Published private(set) var repositories: [RepositoryModel] = []
    @Published private(set) var selectedID: UUID?

    var selected: RepositoryModel? { repositories.first { $0.id == selectedID } }

    func add(_ infos: [RepositoryInfo]) {
        var firstID: UUID?
        for info in infos {
            if let existing = repositories.first(where: { $0.info.root == info.root }) {
                firstID = firstID ?? existing.id
                continue
            }
            let model = RepositoryModel(info: info)
            repositories.append(model)
            firstID = firstID ?? model.id
            Task { await model.refresh() }
        }
        if let firstID { select(firstID) }
    }

    func select(_ id: UUID) {
        guard repositories.contains(where: { $0.id == id }) else { return }
        selectedID = id
        for repository in repositories { repository.isActive = repository.id == id }
    }

    func close(_ id: UUID) {
        guard let index = repositories.firstIndex(where: { $0.id == id }) else { return }
        repositories.remove(at: index)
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
        repo.isActive = false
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
        repositories.removeAll { $0.id != id }
        select(id)
    }

    func selectAdjacent(_ offset: Int) {
        guard let current = repositories.firstIndex(where: { $0.id == selectedID }), !repositories.isEmpty else { return }
        let index = (current + offset + repositories.count) % repositories.count
        select(repositories[index].id)
    }
}
