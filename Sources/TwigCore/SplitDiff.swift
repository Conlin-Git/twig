/// 一个改动块内的删除与新增按顺序对齐；行末换行提示留在对应版本一侧。
public struct SplitDiffRow: Identifiable, Sendable {
    public struct Side: Sendable {
        public let line: DiffLine
        public var note: String?
    }
    public let id: Int
    public let before: Side?
    public let after: Side?
    public let heading: DiffLine?

    public static func rows(_ lines: [DiffLine]) -> [Self] {
        var result: [Self] = [], removed: [Side] = [], added: [Side] = []
        var lastEdit: DiffLine.Kind?
        func flush() {
            for index in 0..<max(removed.count, added.count) {
                let old = index < removed.count ? removed[index] : nil
                let new = index < added.count ? added[index] : nil
                let id = index < removed.count ? removed[index].line.id : added[index].line.id
                result.append(Self(id: id, before: old, after: new, heading: nil))
            }
            removed.removeAll(keepingCapacity: true)
            added.removeAll(keepingCapacity: true)
            lastEdit = nil
        }
        for line in lines {
            switch line.kind {
            case .removed:
                if !added.isEmpty { flush() }
                removed.append(Side(line: line))
                lastEdit = .removed
            case .added:
                added.append(Side(line: line))
                lastEdit = .added
            case .meta where line.text.hasPrefix("\\") && lastEdit != nil:
                if lastEdit == .removed { removed[removed.count - 1].note = line.text }
                else { added[added.count - 1].note = line.text }
            case .context:
                flush()
                let side = Side(line: line)
                result.append(Self(id: line.id, before: side, after: side, heading: nil))
            case .hunk, .meta:
                flush()
                result.append(Self(id: line.id, before: nil, after: nil, heading: line))
            }
        }
        flush()
        return result
    }
}

extension FileTree {
    public static func matchingFiles(_ files: [FileChange], query: String) -> [FileChange] {
        guard !query.isEmpty else { return files }
        var matched: [FileChange] = []
        for file in files {
            if Task.isCancelled { return [] }
            if file.path.localizedCaseInsensitiveContains(query) || file.oldPath?.localizedCaseInsensitiveContains(query) == true {
                matched.append(file)
            }
        }
        return matched
    }

    public static func displayRows(_ files: [FileChange], matching query: String, flat: Bool) -> [FileTreeRow] {
        let matched = matchingFiles(files, query: query)
        if !flat { return rows(for: matched) }
        return matched.map { FileTreeRow(id: $0.id, depth: 0, name: $0.path, kind: .file($0)) }
    }
}
