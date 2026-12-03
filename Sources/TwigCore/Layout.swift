import Foundation

// MARK: - 提交图

public struct GraphRow: Sendable, Hashable {
    public let sha: String
    public let column: Int
    /// 进入本行时每条泳道等待的提交。
    public let before: [String?]
    /// 离开本行时每条泳道等待的提交。
    public let after: [String?]
    public let parents: [String]

    public var isMerge: Bool { parents.count > 1 }

    /// 本行实际占用的泳道数：Fork 的提交标题紧跟在本行最右侧的泳道之后。
    public var usedColumns: Int {
        let lastBefore = before.lastIndex { $0 != nil } ?? -1
        let lastAfter = after.lastIndex { $0 != nil } ?? -1
        return max(lastBefore, lastAfter, column) + 1
    }
}

public enum CommitGraph {
    public static func layout(_ commits: [Commit]) -> (rows: [GraphRow], width: Int) {
        var lanes: [String?] = []
        var rows: [GraphRow] = []
        var width = 1
        rows.reserveCapacity(commits.count)
        for commit in commits {
            let before = lanes
            var column = lanes.firstIndex { $0 == commit.sha }
            if column == nil {
                if let free = lanes.firstIndex(where: { $0 == nil }) {
                    column = free
                } else {
                    lanes.append(nil)
                    column = lanes.count - 1
                }
            }
            let node = column!
            for index in lanes.indices where lanes[index] == commit.sha { lanes[index] = nil }
            lanes[node] = commit.parents.first
            for parent in commit.parents.dropFirst() where !lanes.contains(where: { $0 == parent }) {
                if let free = lanes.firstIndex(where: { $0 == nil }) {
                    lanes[free] = parent
                } else {
                    lanes.append(parent)
                }
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }
            rows.append(GraphRow(sha: commit.sha, column: node, before: before, after: lanes, parents: commit.parents))
            width = max(width, before.count, lanes.count, node + 1)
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
        var parents: [String: [String]] = [:]
        var children: [String: [String]] = [:]
        for commit in commits {
            parents[commit.sha] = commit.parents
            for parent in commit.parents { children[parent, default: []].append(commit.sha) }
        }
        func ancestors(_ start: [String]) -> Set<String> {
            var seen = Set<String>()
            var stack = start.filter { parents[$0] != nil }
            while let sha = stack.popLast() {
                guard seen.insert(sha).inserted else { continue }
                stack += (parents[sha] ?? []).filter { parents[$0] != nil && !seen.contains($0) }
            }
            return seen
        }
        var hidden = Set<String>()
        for merge in commits where collapsed.contains(merge.sha) && merge.parents.count > 1 && !hidden.contains(merge.sha) {
            let candidates = ancestors(Array(merge.parents.dropFirst())).subtracting(ancestors([merge.parents[0]]))
            for commit in commits where candidates.contains(commit.sha) && !protected.contains(commit.sha) {
                let kids = children[commit.sha] ?? []
                if kids.allSatisfy({ $0 == merge.sha || hidden.contains($0) }) { hidden.insert(commit.sha) }
            }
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
            entries.sort { compare($0.0, $1.0) }
            nodes = entries.map(\.1)
            return nodes
        }
        return convert(root, path: "")
    }
}
