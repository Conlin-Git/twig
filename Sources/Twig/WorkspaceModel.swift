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
