import Foundation

public enum ChangeKind: String, Sendable {
    case modified = "M", added = "A", deleted = "D", renamed = "R", copied = "C"
    case typeChanged = "T", untracked = "?", conflicted = "U"

    init(code: Character) {
        switch code {
        case "A": self = .added
        case "D": self = .deleted
        case "R": self = .renamed
        case "C": self = .copied
        case "T": self = .typeChanged
        case "U": self = .conflicted
        case "?": self = .untracked
        default: self = .modified
        }
    }
}

public struct FileChange: Identifiable, Hashable, Sendable {
    public let path: String
    public let oldPath: String?
    public let kind: ChangeKind
    public let staged: Bool
    /// 冲突文件的 porcelain 状态码（如 UU、AA、DU、UD），X 为我方（HEAD），Y 为对方（被合并的分支）。
    public let conflictCode: String?

    public init(path: String, oldPath: String? = nil, kind: ChangeKind, staged: Bool, conflictCode: String? = nil) {
        self.path = path
        self.oldPath = oldPath
        self.kind = kind
        self.staged = staged
        self.conflictCode = conflictCode
    }

    /// 冲突中某一方对文件做了什么：modified / added / deleted。
    public func conflictChange(ours: Bool) -> String {
        guard let code = conflictCode, code.count == 2 else { return "modified" }
        // AU / UA 在一侧没有 index stage，选择该侧的结果也是删除。
        if (ours && code == "UA") || (!ours && code == "AU") { return "deleted" }
        switch ours ? code.first! : code.last! {
        case "A": return "added"
        case "D": return "deleted"
        default: return "modified"
        }
    }

    public var id: String { (staged ? "S:" : "U:") + path }
    public var fileName: String { (path as NSString).lastPathComponent }
    public var directory: String { (path as NSString).deletingLastPathComponent }
}

public struct WorkingStatus: Equatable, Sendable {
    public var staged: [FileChange] { didSet { indexFiles() } }
    public var unstaged: [FileChange] { didSet { indexFiles() } }
    private var positions: [String: Int] = [:]
    public private(set) var changedPathCount = 0
    public private(set) var conflicts: [FileChange] = []

    public init(staged: [FileChange] = [], unstaged: [FileChange] = []) {
        self.staged = staged
        self.unstaged = unstaged
        indexFiles()
    }

    private mutating func indexFiles() {
        var paths = Set<String>()
        positions.removeAll(keepingCapacity: true)
        positions.reserveCapacity(unstaged.count + staged.count)
        for (i, file) in unstaged.enumerated() {
            positions[file.id] = i
            paths.insert(file.path)
        }
        for (i, file) in staged.enumerated() {
            positions[file.id] = unstaged.count + i
            paths.insert(file.path)
        }
        changedPathCount = paths.count
        conflicts = unstaged.filter { $0.kind == .conflicted }
    }

    private func file(at position: Int) -> FileChange {
        position < unstaged.count ? unstaged[position] : staged[position - unstaged.count]
    }

    public func firstSelected(_ ids: Set<String>) -> FileChange? {
        ids.lazy.compactMap { positions[$0] }.min().map(file(at:))
    }

    public func contains(id: String) -> Bool { positions[id] != nil }

    public func selected(_ ids: Set<String>, staged: Bool) -> [FileChange] {
        let files = staged ? self.staged : unstaged
        if ids.count > files.count / 2 { return files.filter { ids.contains($0.id) } }
        return ids.compactMap { positions[$0] }.sorted().map(file(at:)).filter { $0.staged == staged }
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.staged == rhs.staged && lhs.unstaged == rhs.unstaged
    }

    public var isEmpty: Bool { staged.isEmpty && unstaged.isEmpty }
    public var all: [FileChange] { unstaged + staged }
}

public struct BranchRef: Identifiable, Hashable, Sendable {
    /// 完整引用名，如 refs/heads/feature/x、refs/remotes/origin/feature/x。
    public let fullName: String
    /// 本地分支为 feature/x，远程分支为 origin/feature/x。
    public let name: String
    public let isRemote: Bool
    public let remote: String?
    public let upstream: String?
    public let ahead: Int
    public let behind: Int
    public let upstreamGone: Bool
    public let isHead: Bool
    public let sha: String

    public var id: String { fullName }

    /// 去掉远程名后的分支名。
    public var branchName: String {
        guard isRemote, let remote, name.hasPrefix(remote + "/") else { return name }
        return String(name.dropFirst(remote.count + 1))
    }
}

public struct RefLabel: Hashable, Sendable {
    public enum Kind: Sendable { case head, local, remote, tag }
    public let name: String
    public let kind: Kind

    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }
}

public struct Commit: Identifiable, Hashable, Sendable {
    public let sha: String
    public let parents: [String]
    public let author: String
    public let email: String
    public let date: Date
    public let refs: [RefLabel]
    public let subject: String
    /// 提交说明除标题外还有正文（Fork 在标题后显示 ↩）。
    public let hasBody: Bool

    public init(sha: String, parents: [String], author: String, email: String, date: Date, refs: [RefLabel], subject: String,
                hasBody: Bool = false) {
        self.sha = sha
        self.parents = parents
        self.author = author
        self.email = email
        self.date = date
        self.refs = refs
        self.subject = subject
        self.hasBody = hasBody
    }

    public var id: String { sha }
    public var shortSHA: String { String(sha.prefix(7)) }

    /// Conventional Commits 前缀（如 `fix(scope): `），Fork 把这段加粗显示。
    /// 与 `^[A-Za-z]+(\([^)]*\))?!?: ` 匹配的长度（字符数）；提交行每次绘制都会用到，手写扫描避免每行构造正则。
    public var subjectPrefixLength: Int {
        var index = subject.startIndex, count = 0
        func next() -> Character? {
            guard index < subject.endIndex else { return nil }
            defer { index = subject.index(after: index); count += 1 }
            return subject[index]
        }
        func isLetter(_ c: Character) -> Bool { c.asciiValue.map { (65...90).contains($0) || (97...122).contains($0) } ?? false }
        guard let first = next(), isLetter(first) else { return 0 }
        var c = next()
        while let letter = c, isLetter(letter) { c = next() }
        if c == "(" {
            c = next()
            while let inner = c, inner != ")" { c = next() }
            guard c == ")" else { return 0 }
            c = next()
        }
        if c == "!" { c = next() }
        guard c == ":", next() == " " else { return 0 }
        return count
    }
}
