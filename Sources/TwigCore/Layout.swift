import Foundation

// MARK: - 提交图

/// 所有行共享泳道的变更记录，需要完整快照时根据行号查回该时刻的目标提交。
fileprivate final class LaneHistory: Sendable {
    struct Change: Sendable {
        let row: Int
        let target: String?
    }

    let columns: [[Change]]

    init(columns: [[Change]]) { self.columns = columns }

    func snapshot(at row: Int, width: Int) -> [String?] {
        columns.prefix(width).map { changes in
            var low = 0, high = changes.count
            while low < high {
                let mid = low + (high - low) / 2
                if changes[mid].row <= row { low = mid + 1 } else { high = mid }
            }
            return low == 0 ? nil : changes[low - 1].target
        }
    }
}

public struct GraphRow: Sendable, Hashable {
    public let sha: String
    public let column: Int
    public let parents: [String]
    fileprivate enum Lanes: Sendable {
        case narrow(before: [String?], after: [String?])
        case wide(LaneHistory, row: Int, beforeWidth: Int, afterWidth: Int, drawing: [DrawingLane])
    }
    fileprivate let lanes: Lanes

    /// 多条泳道叠到最右侧时，仍按原列号取色以保留边的绘制顺序。
    public struct DrawingLane: Sendable, Hashable {
        public let column: Int
        public let incoming: Bool
        public let outgoing: Bool
        public let through: Bool
    }

    public var drawingLanes: [DrawingLane] {
        switch lanes {
        case .wide(_, _, _, _, let drawing): return drawing
        case .narrow(let before, let after):
            return (0..<max(before.count, after.count)).compactMap { index in
                let old = index < before.count ? before[index] : nil
                let new = index < after.count ? after[index] : nil
                guard old != nil || new != nil else { return nil }
                return DrawingLane(column: index, incoming: old == sha,
                                   outgoing: new.map(parents.contains) ?? false, through: old != nil && old != sha)
            }
        }
    }

    public var before: [String?] {
        switch lanes {
        case .narrow(let before, _): return before
        case .wide(let history, let row, let width, _, _): return history.snapshot(at: row - 1, width: width)
        }
    }
    public var after: [String?] {
        switch lanes {
        case .narrow(_, let after): return after
        case .wide(let history, let row, _, let width, _): return history.snapshot(at: row, width: width)
        }
    }
    public var isMerge: Bool { parents.count > 1 }
    public var usedColumns: Int {
        switch lanes {
        case .narrow(let before, let after): return max(column + 1, before.count, after.count)
        case .wide(_, _, let before, let after, _): return max(column + 1, before, after)
        }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        if case .wide(let a, let i, _, _, _) = lhs.lanes, case .wide(let b, let j, _, _, _) = rhs.lanes,
           a === b, i == j { return true }
        return lhs.sha == rhs.sha && lhs.column == rhs.column && lhs.parents == rhs.parents &&
            lhs.usedColumns == rhs.usedColumns &&
            lhs.before == rhs.before && lhs.after == rhs.after
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(sha)
        hasher.combine(column)
        hasher.combine(parents)
        hasher.combine(usedColumns)
    }
}

public enum CommitGraph {
    /// 超出显示范围的泳道都绘制在最右侧一列。
    public static let displayColumns = 24

    private struct RowLayout {
        let column: Int
        let beforeWidth: Int
        let afterWidth: Int
        let drawing: [GraphRow.DrawingLane]
    }

    private static func drawing(incoming: IndexSet, outgoing: IndexSet, through: IndexSet) -> [GraphRow.DrawingLane] {
        let edge = displayColumns - 1
        // 边缘处相同形状的线段重叠，保留每种形状最后绘制的列号和颜色。
        var result: [GraphRow.DrawingLane] = []
        let last = max(incoming.last ?? -1, outgoing.last ?? -1, through.last ?? -1)
        for column in 0..<min(last + 1, edge) {
            let joins = incoming.contains(column), leaves = outgoing.contains(column), passes = through.contains(column)
            if joins || leaves || passes {
                result.append(.init(column: column, incoming: joins, outgoing: leaves, through: passes))
            }
        }
        if last >= edge {
            let overflow = Set([incoming.last, outgoing.last, through.last].compactMap { $0 }.filter { $0 >= edge })
            for column in overflow.sorted() {
                result.append(.init(column: column, incoming: incoming.last == column,
                                    outgoing: outgoing.last == column, through: through.last == column))
            }
        }
        return result
    }

    /// 常见的窄图沿用小数组布局，不建立宽图的历史索引。超出显示宽度再换用宽图算法。
    private static func narrowLayout(_ commits: [Commit], startingLanes: [String?]) -> (rows: [GraphRow], width: Int)? {
        guard startingLanes.count <= displayColumns else { return nil }
        var lanes = startingLanes
        var rows: [GraphRow] = []
        rows.reserveCapacity(commits.count)
        var width = 1
        for commit in commits {
            let before = lanes
            let node = lanes.firstIndex(of: commit.sha) ?? lanes.firstIndex(of: nil) ?? lanes.count
            guard node < displayColumns else { return nil }
            if node == lanes.count { lanes.append(nil) }
            for column in lanes.indices where lanes[column] == commit.sha { lanes[column] = nil }
            lanes[node] = commit.parents.first
            for parent in commit.parents.dropFirst() where !lanes.contains(parent) {
                if let free = lanes.firstIndex(of: nil) { lanes[free] = parent }
                else {
                    guard lanes.count < displayColumns else { return nil }
                    lanes.append(parent)
                }
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            rows.append(GraphRow(sha: commit.sha, column: node, parents: commit.parents,
                                 lanes: .narrow(before: before, after: lanes)))
            width = max(width, before.count, lanes.count, node + 1)
        }
        return (rows, width)
    }

    public static func layout(_ commits: [Commit], startingLanes: [String?] = []) -> (rows: [GraphRow], width: Int) {
        if let narrow = narrowLayout(commits, startingLanes: startingLanes) { return narrow }
        var active = IndexSet()
        var waiting: [String: IndexSet] = [:]
        // 行号 -1 是前一页结尾；旧页的图线快照不再参与本页布局。
        var columns = startingLanes.enumerated().map { column, target -> [LaneHistory.Change] in
            guard let target else { return [] }
            active.insert(column)
            waiting[target, default: []].insert(column)
            return [.init(row: -1, target: target)]
        }
        var layouts = [RowLayout]()
        layouts.reserveCapacity(commits.count)
        var width = 1

        func record(_ target: String?, in column: Int, at row: Int) {
            if column == columns.count { columns.append([]) }
            // 同一行有可能先释放再复用这条泳道。
            if columns[column].last?.row == row { columns[column].removeLast() }
            columns[column].append(.init(row: row, target: target))
        }
        func firstFree() -> Int {
            guard let first = active.rangeView.first, first.lowerBound == 0 else { return 0 }
            return first.upperBound
        }
        for (row, commit) in commits.enumerated() {
            let beforeWidth = (active.last ?? -1) + 1
            let incoming = waiting.removeValue(forKey: commit.sha) ?? []
            let node = incoming.first ?? firstFree()
            active.subtract(incoming)
            let through = active
            for column in incoming { record(nil, in: column, at: row) }

            var outgoing = IndexSet()
            for (index, parent) in commit.parents.enumerated() {
                if index == 0 || waiting[parent] == nil {
                    let column = index == 0 ? node : firstFree()
                    active.insert(column)
                    waiting[parent, default: []].insert(column)
                    record(parent, in: column, at: row)
                }
                if let columns = waiting[parent] { outgoing.formUnion(columns) }
            }
            let afterWidth = (active.last ?? -1) + 1
            layouts.append(RowLayout(column: node, beforeWidth: beforeWidth, afterWidth: afterWidth,
                                     drawing: drawing(incoming: incoming, outgoing: outgoing, through: through)))
            width = max(width, beforeWidth, afterWidth, node + 1)
        }

        let history = LaneHistory(columns: columns)
        let rows = layouts.enumerated().map { index, layout in
            GraphRow(sha: commits[index].sha, column: layout.column, parents: commits[index].parents,
                     lanes: .wide(history, row: index, beforeWidth: layout.beforeWidth,
                                  afterWidth: layout.afterWidth, drawing: layout.drawing))
        }
        return (rows, width)
    }
}

// MARK: - 合并折叠

public enum MergeCollapse {
    /// 折叠合并提交时要隐藏的提交：只经由该合并的非首个父提交才能到达、且所有子提交都已隐藏（或就是该合并）的提交。
    /// `commits` 须为 `git log --date-order` 顺序（子提交总在父提交之前）；`protected` 中的提交（如 HEAD）不隐藏。
    public static func hiddenCommits(in commits: [Commit], collapsed: Set<String>, protected: Set<String> = []) -> Set<String> {
        guard !collapsed.isEmpty else { return [] }
        var positions: [String: Int] = [:]
        positions.reserveCapacity(commits.count)
        for i in commits.indices { positions[commits[i].sha] = i }
        var visibleChildren = Array(repeating: 0, count: commits.count)
        for commit in commits {
            for parent in commit.parents {
                if let i = positions[parent] { visibleChildren[i] += 1 }
            }
        }
        var hidden = Set<String>()
        var pending: [Int] = []
        for merge in commits where merge.parents.count > 1 && collapsed.contains(merge.sha) && !hidden.contains(merge.sha) {
            // Ignore only this merge's side edges. An ancestor shared with its first
            // parent or another visible branch still has an incoming visible edge.
            let side = merge.parents.dropFirst().compactMap { $0 == merge.parents[0] ? nil : positions[$0] }
            for i in side {
                visibleChildren[i] -= 1
                if visibleChildren[i] == 0 { pending.append(i) }
            }
            while let i = pending.popLast() {
                let node = commits[i]
                guard !protected.contains(node.sha), hidden.insert(node.sha).inserted else { continue }
                for parent in node.parents {
                    guard let j = positions[parent] else { continue }
                    visibleChildren[j] -= 1
                    if visibleChildren[j] == 0 { pending.append(j) }
                }
            }
            for i in side { visibleChildren[i] += 1 }
        }
        return hidden
    }

    /// 已加载提交中，从 `tip`（如 HEAD）沿父提交可到达的全部提交，包括 `tip` 本身。
    public static func reachable(from tip: String, in commits: [Commit]) -> Set<String> {
        var parents: [String: [String]] = [:]
        for commit in commits { parents[commit.sha] = commit.parents }
        guard parents[tip] != nil else { return [] }
        var seen = Set<String>()
        var stack = [tip]
        while let sha = stack.popLast() {
            guard parents[sha] != nil, seen.insert(sha).inserted else { continue }
            stack += parents[sha] ?? []
        }
        return seen
    }

    /// 去掉隐藏提交后的列表；指向隐藏提交的父提交从图中断开，折叠的合并因此不再画出被合并分支的线。
    public static func visible(_ commits: [Commit], hiding hidden: Set<String>) -> [Commit] {
        guard !hidden.isEmpty else { return commits }
        return commits.filter { !hidden.contains($0.sha) }.map { commit in
            guard commit.parents.contains(where: hidden.contains) else { return commit }
            return Commit(sha: commit.sha, parents: commit.parents.filter { !hidden.contains($0) }, author: commit.author,
                          email: commit.email, date: commit.date, refs: commit.refs, subject: commit.subject,
                          hasBody: commit.hasBody)
        }
    }
}

// MARK: - 文件树

public struct FileTreeRow: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case folder(String)
        case file(FileChange)
    }

    public let id: String
    public let depth: Int
    public let name: String
    public let kind: Kind

    public var isFile: Bool { if case .file = kind { true } else { false } }
}

public enum FileTree {
    private final class Node {
        var folders: [String: Node] = [:]
        var files: [(name: String, file: FileChange)] = []
    }

    /// 按目录展开为带缩进的行；`collapsed` 内的目录不展开子项。
    public static func rows(for files: [FileChange], collapsed: Set<String> = []) -> [FileTreeRow] {
        let root = Node()
        for file in files {
            var node = root
            let components = file.path.split(separator: "/").map(String.init)
            for component in components.dropLast() {
                if let next = node.folders[component] {
                    node = next
                } else {
                    let next = Node()
                    node.folders[component] = next
                    node = next
                }
            }
            node.files.append((components.last ?? file.fileName, file))
        }
        var rows: [FileTreeRow] = []
        func walk(_ node: Node, prefix: String, depth: Int) {
            for name in node.folders.keys.sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let path = prefix.isEmpty ? name : prefix + "/" + name
                rows.append(FileTreeRow(id: "D:" + path, depth: depth, name: name, kind: .folder(path)))
                if !collapsed.contains(path) { walk(node.folders[name]!, prefix: path, depth: depth + 1) }
            }
            for entry in node.files.sorted(by: { $0.name.localizedStandardCompare($1.name) == .orderedAscending }) {
                rows.append(FileTreeRow(id: entry.file.id, depth: depth, name: entry.name, kind: .file(entry.file)))
            }
        }
        walk(root, prefix: "", depth: 0)
        return rows
    }

    /// 已排好序的完整树只需按深度跳过折叠目录的子行。
    public static func visibleRows(_ rows: [FileTreeRow], collapsed: Set<String>) -> [FileTreeRow] {
        guard !collapsed.isEmpty else { return rows }
        var hiddenBelow: Int?
        return rows.filter { row in
            if let depth = hiddenBelow, row.depth > depth { return false }
            hiddenBelow = nil
            if case .folder(let path) = row.kind, collapsed.contains(path) { hiddenBelow = row.depth }
            return true
        }
    }
}

// MARK: - 分支树

public struct BranchNode: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    public let ref: BranchRef?
    public let isRemoteRoot: Bool
    public var children: [BranchNode]?
}

public enum BranchTree {
    /// 本地分支按 “/” 分组为目录树。
    public static func local(_ refs: [BranchRef]) -> [BranchNode] {
        build(refs.filter { !$0.isRemote }.map { ($0.name, $0) }, idPrefix: "L:")
    }

    /// 每个远程一个根节点，其下按 “/” 分组。
    public static func remotes(_ refs: [BranchRef], remotes: [String]) -> [BranchNode] {
        remotes.map { remote in
            let items = refs.filter { $0.isRemote && $0.remote == remote }.map { ($0.branchName, $0) }
            return BranchNode(id: "R:" + remote, name: remote, ref: nil, isRemoteRoot: true,
                              children: build(items, idPrefix: "R:" + remote + "/"))
        }
    }

    /// 返回某分支所有上级目录节点的 id，用于默认展开当前分支所在目录。
    public static func ancestorIDs(of ref: BranchRef) -> [String] {
        let components = (ref.isRemote ? ref.branchName : ref.name).split(separator: "/").map(String.init).dropLast()
        let base = ref.isRemote ? "R:" + (ref.remote ?? "") + "/" : "L:"
        var ids: [String] = ref.isRemote ? ["R:" + (ref.remote ?? "")] : []
        var path = ""
        for component in components {
            path = path.isEmpty ? component : path + "/" + component
            ids.append(base + path)
        }
        return ids
    }

    private static func build(_ items: [(String, BranchRef)], idPrefix: String) -> [BranchNode] {
        final class Folder {
            var folders: [String: Folder] = [:]
            var leaves: [(String, BranchRef)] = []
        }
        let root = Folder()
        for (name, ref) in items {
            let components = name.split(separator: "/").map(String.init)
            var folder = root
            for component in components.dropLast() {
                if let next = folder.folders[component] {
                    folder = next
                } else {
                    let next = Folder()
                    folder.folders[component] = next
                    folder = next
                }
            }
            folder.leaves.append((components.last ?? name, ref))
        }
        func convert(_ folder: Folder, path: String) -> [BranchNode] {
            let compare: (String, String) -> Bool = { $0.localizedStandardCompare($1) == .orderedAscending }
            var nodes: [BranchNode] = []
            var entries: [(String, BranchNode)] = folder.folders.map { name, child in
                let childPath = path.isEmpty ? name : path + "/" + name
                return (name, BranchNode(id: idPrefix + childPath, name: name, ref: nil, isRemoteRoot: false,
                                         children: convert(child, path: childPath)))
            }
            entries += folder.leaves.map { name, ref in
                (name, BranchNode(id: ref.fullName, name: name, ref: ref, isRemoteRoot: false, children: nil))
            }
            entries.sort { lhs, rhs in
                if (lhs.1.ref?.isHead == true) != (rhs.1.ref?.isHead == true) { return lhs.1.ref?.isHead == true }
                return compare(lhs.0, rhs.0)
            }
            nodes = entries.map(\.1)
            return nodes
        }
        return convert(root, path: "")
    }
}
