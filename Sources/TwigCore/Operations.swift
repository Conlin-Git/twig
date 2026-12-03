import Foundation

// 与 Fork 对齐的 git 操作。所有命令参数都在这里生成，界面层只负责收集选项，
// 这样每条命令都能在单元测试里对真实仓库执行并核对结果。

/// Fork 的 Reset 三种模式。
public enum ResetMode: String, CaseIterable, Identifiable, Sendable {
    case soft, mixed, hard

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .soft: "Soft"
        case .mixed: "Mixed"
        case .hard: "Hard"
        }
    }

    public var detail: String {
        switch self {
        case .soft: "Keep all changes, staged"
        case .mixed: "Keep working copy but reset index"
        case .hard: "Discard all changes"
        }
    }
}

/// 正在进行、需要 Continue / Abort 的 git 操作。
public enum OperationKind: String, Sendable {
    case merge, rebase, cherryPick, revert, applyMailbox

    public var title: String {
        switch self {
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .cherryPick: "Cherry-pick"
        case .revert: "Revert"
        case .applyMailbox: "Apply Patch"
        }
    }

    /// git 子命令；merge 没有 --continue（提交即完成），--abort 用 merge。
    var command: String {
        switch self {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        case .applyMailbox: "am"
        }
    }

    public var canSkip: Bool { self != .merge }
}

/// 从 git 目录里的状态文件判断正在进行的操作（与 git status 的判断顺序一致）。
public struct OperationState: Equatable, Sendable {
    public let kind: OperationKind
    /// 对方提交：MERGE_HEAD / CHERRY_PICK_HEAD / REVERT_HEAD / REBASE_HEAD。
    public let head: String?
    /// 变基中的分支（head-name 去掉 refs/heads/）。
    public let branch: String?
    /// 变基目标提交。
    public let onto: String?
    public let step: Int?
    public let total: Int?

    public init(kind: OperationKind, head: String? = nil, branch: String? = nil, onto: String? = nil,
                step: Int? = nil, total: Int? = nil) {
        self.kind = kind
        self.head = head
        self.branch = branch
        self.onto = onto
        self.step = step
        self.total = total
    }

    public static func detect(gitDirectory: URL) -> OperationState? {
        let fm = FileManager.default
        func read(_ name: String) -> String? {
            guard let text = try? String(contentsOf: gitDirectory.appendingPathComponent(name), encoding: .utf8) else { return nil }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        func exists(_ name: String) -> Bool { fm.fileExists(atPath: gitDirectory.appendingPathComponent(name).path) }
        func shortBranch(_ name: String?) -> String? {
            guard let name, name != "detached HEAD" else { return nil }
            return name.hasPrefix("refs/heads/") ? String(name.dropFirst("refs/heads/".count)) : name
        }

        if exists("rebase-merge") {
            return OperationState(kind: .rebase, head: read("REBASE_HEAD"), branch: shortBranch(read("rebase-merge/head-name")),
                                  onto: read("rebase-merge/onto"), step: read("rebase-merge/msgnum").flatMap { Int($0) },
                                  total: read("rebase-merge/end").flatMap { Int($0) })
        }
        if exists("rebase-apply") {
            if exists("rebase-apply/applying") {
                return OperationState(kind: .applyMailbox, step: read("rebase-apply/next").flatMap { Int($0) },
                                      total: read("rebase-apply/last").flatMap { Int($0) })
            }
            return OperationState(kind: .rebase, head: read("REBASE_HEAD"), branch: shortBranch(read("rebase-apply/head-name")),
                                  onto: read("rebase-apply/onto"), step: read("rebase-apply/next").flatMap { Int($0) },
                                  total: read("rebase-apply/last").flatMap { Int($0) })
        }
        if let head = read("MERGE_HEAD") {
            return OperationState(kind: .merge, head: head.components(separatedBy: "\n").first)
        }
        if let head = read("CHERRY_PICK_HEAD") { return OperationState(kind: .cherryPick, head: head) }
        if let head = read("REVERT_HEAD") { return OperationState(kind: .revert, head: head) }
        return nil
    }
}

/// 交互式变基每一行的动作（Fork 的 Interactive Rebase 面板）。
public enum RebaseAction: String, CaseIterable, Identifiable, Sendable {
    case pick, reword, edit, squash, fixup, drop

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .pick: "Pick"
        case .reword: "Reword"
        case .edit: "Edit"
        case .squash: "Squash"
        case .fixup: "Fixup"
        case .drop: "Drop"
        }
    }

    /// 并入上一条（更早的）提交。
    public var combinesWithPrevious: Bool { self == .squash || self == .fixup }
}

public struct RebaseItem: Identifiable, Hashable, Sendable {
    public let sha: String
    public let subject: String
    /// 原提交说明（reword 时作为初始文本）。
    public let message: String
    public var action: RebaseAction
    /// reword 的新说明。
    public var newMessage: String

    public init(sha: String, subject: String, message: String, action: RebaseAction = .pick, newMessage: String? = nil) {
        self.sha = sha
        self.subject = subject
        self.message = message
        self.action = action
        self.newMessage = newMessage ?? message
    }

    public var id: String { sha }
}

public enum InteractiveRebase {
    /// `git rev-list` 参数：与 git 自己生成 todo 时选取的提交一致（排除合并提交和上游已有的等价提交），旧的在前。
    public static func revListArguments(base: String) -> [String] {
        ["rev-list", "--reverse", "--topo-order", "--no-merges", "--right-only", "--cherry-pick", "\(base)...HEAD"]
    }

    /// 检查动作组合是否合法（items 旧的在前），合法时返回 nil。
    public static func validate(_ items: [RebaseItem]) -> String? {
        guard !items.isEmpty else { return "There are no commits to rebase." }
        var hasTarget = false
        for item in items {
            if item.action.combinesWithPrevious && !hasTarget {
                return "'\(item.subject)' cannot be squashed: there is no earlier commit to combine it with."
            }
            if item.action == .reword, item.newMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "The new message for '\(item.subject)' is empty."
            }
            if item.action != .drop { hasTarget = true }
        }
        return nil
    }

    /// 生成 todo 文件内容（items 旧的在前）。reword 用 pick + exec amend 实现，
    /// 新说明写在 `messageFile(index)` 指向的文件里，因此不需要交互式编辑器。
    public static func todo(_ items: [RebaseItem], messageFile: (Int) -> String) -> String {
        var lines: [String] = []
        for (index, item) in items.enumerated() {
            let subject = item.subject.replacingOccurrences(of: "\n", with: " ")
            switch item.action {
            case .reword:
                lines.append("pick \(item.sha) \(subject)")
                lines.append("exec git commit --amend --allow-empty --no-verify --cleanup=strip -q -F \(shellQuote(messageFile(index)))")
            default:
                lines.append("\(item.action.rawValue) \(item.sha) \(subject)")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    /// 读取 base 之后可变基的提交（旧的在前）。
    public static func load(base: String, in directory: URL) async throws -> [RebaseItem] {
        let list = try await Git.run(revListArguments(base: base), in: directory, readOnly: true).text
        let shas = list.split(separator: "\n").map(String.init)
        guard !shas.isEmpty else { return [] }
        let log = try await Git.run(["show", "-s", "-z", "--format=%H%x1f%s%x1f%B"] + shas, in: directory, readOnly: true)
        var byHash: [String: RebaseItem] = [:]
        for record in log.data.split(separator: 0) {
            let fields = String(decoding: record, as: UTF8.self).trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard fields.count >= 3 else { continue }
            let message = fields[2...].joined(separator: "\u{1f}").trimmingCharacters(in: .whitespacesAndNewlines)
            byHash[fields[0]] = RebaseItem(sha: fields[0], subject: fields[1], message: message)
        }
        return shas.compactMap { byHash[$0] }
    }

    /// 用生成的 todo 执行 `git rebase -i`：GIT_SEQUENCE_EDITOR 把 todo 复制到 git 给出的位置。
    /// 冲突或 edit 停下时 git 以非零退出，调用方根据 OperationState 显示 Continue / Abort。
    public static func run(_ items: [RebaseItem], base: String, updateRefs: Bool, in directory: URL) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("twig-rebase-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        // reword 的 exec 在 rebase 过程中执行；冲突停下后用户可能稍后才 Continue，所以说明文件放在 git 目录下保留到下次变基。
        let gitDirectory = try await Git.run(["rev-parse", "--absolute-git-dir"], in: directory, readOnly: true).text
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let messages = URL(fileURLWithPath: gitDirectory).appendingPathComponent("twig-rebase-messages")
        try? FileManager.default.removeItem(at: messages)
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        for (index, item) in items.enumerated() where item.action == .reword {
            try (item.newMessage.trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
                .write(to: messages.appendingPathComponent("\(index).txt"), atomically: true, encoding: .utf8)
        }
        let todoFile = folder.appendingPathComponent("todo")
        try todo(items) { messages.appendingPathComponent("\($0).txt").path }.write(to: todoFile, atomically: true, encoding: .utf8)
        try await Git.run(GitCommand.interactiveRebase(base: base, updateRefs: updateRefs), in: directory,
                          environment: ["GIT_SEQUENCE_EDITOR": "cp " + shellQuote(todoFile.path)])
    }

    public static func shellQuote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// `git for-each-ref refs/tags`
public struct TagRef: Identifiable, Hashable, Sendable {
    public let name: String
    /// 指向的提交（附注标签取解引用后的提交）。
    public let sha: String
    public let annotated: Bool
    public let subject: String

    public var id: String { "refs/tags/" + name }
}

public enum TagParser {
    public static let format = "%(refname)%1f%(objectname)%1f%(*objectname)%1f%(objecttype)%1f%(contents:subject)"

    public static func parse(_ text: String) -> [TagRef] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 5, fields[0].hasPrefix("refs/tags/") else { return nil }
            let annotated = fields[3] == "tag"
            return TagRef(name: String(fields[0].dropFirst("refs/tags/".count)),
                          sha: annotated && !fields[2].isEmpty ? fields[2] : fields[1],
                          annotated: annotated,
                          subject: annotated ? fields[4...].joined(separator: "\u{1f}") : "")
        }
    }
}

/// `git stash list`
public struct StashEntry: Identifiable, Hashable, Sendable {
    /// stash@{0}
    public let ref: String
    public let sha: String
    public let date: Date
    /// 如 “On main: message”、“WIP on main: abc123 subject”。
    public let message: String

    public var id: String { ref }

    public var index: Int { Int(ref.dropFirst("stash@{".count).dropLast()) ?? 0 }

    /// 去掉 “On main: ” 前缀后的说明。
    public var title: String {
        for prefix in ["On ", "WIP on "] where message.hasPrefix(prefix) {
            if let colon = message.range(of: ": ") { return String(message[colon.upperBound...]) }
        }
        return message
    }
}

public enum StashParser {
    public static let format = "%gd%x1f%H%x1f%ct%x1f%gs"

    public static func parse(_ text: String) -> [StashEntry] {
        text.split(separator: "\n").compactMap { line in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 4, fields[0].hasPrefix("stash@{") else { return nil }
            return StashEntry(ref: fields[0], sha: fields[1], date: Date(timeIntervalSince1970: TimeInterval(fields[2]) ?? 0),
                              message: fields[3...].joined(separator: "\u{1f}"))
        }
    }
}

/// 分支 / 标签名校验，规则同 `git check-ref-format --branch`。
public enum RefName {
    public static func validationError(_ name: String) -> String? {
        if name.isEmpty { return "Name is empty." }
        if name == "@" { return "'@' is not a valid name." }
        if name.hasPrefix("-") { return "Name cannot start with '-'." }
        if name.hasPrefix("/") || name.hasSuffix("/") { return "Name cannot start or end with '/'." }
        if name.hasSuffix(".") { return "Name cannot end with '.'." }
        if name.contains("..") { return "Name cannot contain '..'." }
        if name.contains("//") { return "Name cannot contain '//'." }
        if name.contains("@{") { return "Name cannot contain '@{'." }
        for scalar in name.unicodeScalars where scalar.value < 0x20 || scalar.value == 0x7f {
            return "Name cannot contain control characters."
        }
        if let bad = name.first(where: { " ~^:?*[\\".contains($0) }) { return "Name cannot contain '\(bad)'." }
        for component in name.split(separator: "/") {
            if component.hasPrefix(".") { return "A name component cannot start with '.'." }
            if component.hasSuffix(".lock") { return "A name component cannot end with '.lock'." }
        }
        return nil
    }
}

/// 各项操作的 git 参数。
public enum GitCommand {
    // MARK: 分支

    /// 新建分支；`checkout` 为 true 时同时切换过去（Fork 的 Check out after create）。
    public static func createBranch(_ name: String, at start: String, checkout: Bool) -> [String] {
        checkout ? ["switch", "-c", name, start] : ["branch", name, start]
    }

    public static func renameBranch(_ old: String, to new: String) -> [String] { ["branch", "-m", old, new] }

    public static func deleteBranch(_ name: String, force: Bool) -> [String] { ["branch", force ? "-D" : "-d", name] }

    /// 删除远程分支；用完整引用名，避免与同名标签混淆。
    public static func deleteRemoteBranch(remote: String, branch: String) -> [String] {
        ["push", remote, "--delete", "refs/heads/" + branch]
    }

    /// Tracking › 远程分支：设置上游。
    public static func setUpstream(_ local: String, to upstream: String) -> [String] {
        ["branch", "--set-upstream-to=" + upstream, local]
    }

    /// Tracking › Remove tracking reference。
    public static func unsetUpstream(_ local: String) -> [String] { ["branch", "--unset-upstream", local] }

    /// Fast-Forward 非当前分支到其上游：从本地的远程跟踪引用快进，不是快进时 git 拒绝更新。
    public static func fastForward(_ local: String, toRemoteRef remoteFullName: String) -> [String] {
        ["fetch", ".", "\(remoteFullName):refs/heads/\(local)"]
    }

    /// Fast-Forward 当前分支到上游。
    public static func fastForwardHead(to upstream: String) -> [String] { ["merge", "--ff-only", upstream] }

    public static func checkoutDetached(_ revision: String) -> [String] { ["switch", "--detach", revision] }

    // MARK: 标签

    /// Message 为空时创建轻量标签，否则创建附注标签（说明从 stdin 读入）。
    public static func createTag(_ name: String, at revision: String, annotated: Bool) -> [String] {
        annotated ? ["tag", "-a", name, "-F", "-", revision] : ["tag", name, revision]
    }

    public static func deleteTag(_ name: String) -> [String] { ["tag", "-d", name] }

    public static func pushTag(_ name: String, remote: String) -> [String] { ["push", remote, "refs/tags/" + name] }

    public static func deleteRemoteTag(_ name: String, remote: String) -> [String] {
        ["push", remote, "--delete", "refs/tags/" + name]
    }

    // MARK: 提交

    public static func reset(_ mode: ResetMode, to revision: String) -> [String] { ["reset", "--" + mode.rawValue, revision] }

    /// mainline：合并提交以第几个父提交为主线（相对于该父提交计算补丁），普通提交为 nil。
    /// appendOrigin：Append origin to commit message（-x）。
    public static func cherryPick(_ sha: String, mainline: Int?, commit: Bool, appendOrigin: Bool) -> [String] {
        ["cherry-pick"] + (mainline.map { ["-m", String($0)] } ?? []) + (commit ? [] : ["--no-commit"])
            + (appendOrigin && commit ? ["-x"] : []) + [sha]
    }

    public static func revert(_ sha: String, mainline: Int?, commit: Bool) -> [String] {
        ["revert", "--no-edit"] + (mainline.map { ["-m", String($0)] } ?? []) + (commit ? [] : ["--no-commit"]) + [sha]
    }

    /// 预判 cherry-pick / revert 是否冲突：三方合并 base→theirs 到 HEAD（需要 git 2.40+；退出码 1 表示冲突）。
    /// cherry-pick：base 为父提交、theirs 为该提交；revert：base 为该提交、theirs 为父提交。
    public static func mergeTreeCheck(base: String, theirs: String) -> [String] {
        ["merge-tree", "--write-tree", "--quiet", "--merge-base=" + base, "HEAD", theirs]
    }

    /// Rebase：Update dependent branches（--update-refs），Stash and reapply local changes（--autostash）。
    public static func rebase(onto revision: String, updateRefs: Bool, autostash: Bool) -> [String] {
        ["rebase"] + (updateRefs ? ["--update-refs"] : []) + (autostash ? ["--autostash"] : []) + [revision]
    }

    public static func interactiveRebase(base: String, updateRefs: Bool) -> [String] {
        ["rebase", "-i"] + (updateRefs ? ["--update-refs"] : []) + [base]
    }

    public static func formatPatch(_ sha: String) -> [String] { ["format-patch", "-1", "--stdout", "--binary", sha] }

    /// Apply Patch：补丁从 stdin 读入，应用到工作区。
    public static let applyPatch = ["apply", "-"]

    public static func continueOperation(_ kind: OperationKind) -> [String]? {
        kind == .merge ? nil : [kind.command, "--continue"]
    }

    public static func skipOperation(_ kind: OperationKind) -> [String]? {
        kind.canSkip ? [kind.command, "--skip"] : nil
    }

    public static func abortOperation(_ kind: OperationKind) -> [String] { [kind.command, "--abort"] }

    // MARK: 储藏

    /// withPaths：只储藏选中的文件（Stash N Files…），路径从 stdin 读入。
    public static func stash(message: String, withPaths: Bool) -> [String] {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return ["stash", "push"] + (trimmed.isEmpty ? [] : ["-m", trimmed])
            + (withPaths ? ["--pathspec-from-file=-", "--pathspec-file-nul"] : [])
    }

    public static func stashApply(_ ref: String) -> [String] { ["stash", "apply", ref] }
    public static func stashPop(_ ref: String) -> [String] { ["stash", "pop", ref] }
    public static func stashDrop(_ ref: String) -> [String] { ["stash", "drop", ref] }
    /// Rename stash 的第一步：以新说明把同一个储藏提交再存一次（放在最前面），之后删掉旧条目。
    public static func stashStore(_ sha: String, message: String) -> [String] { ["stash", "store", "-m", message, sha] }

    // MARK: 远程

    public static func addRemote(_ name: String, url: String) -> [String] { ["remote", "add", name, url] }
    public static func renameRemote(_ old: String, to new: String) -> [String] { ["remote", "rename", old, new] }
    public static func setRemoteURL(_ name: String, url: String) -> [String] { ["remote", "set-url", name, url] }
    public static func removeRemote(_ name: String) -> [String] { ["remote", "remove", name] }
    /// remote 为 nil 时 Fetch all remotes。
    public static func fetch(remote: String?) -> [String] { ["fetch"] + (remote.map { [$0] } ?? ["--all"]) }

    // MARK: 推送 / 拉取

    public static func push(local: String, remote: String, remoteBranch: String, setUpstream: Bool,
                            force: Bool, tags: Bool) -> [String] {
        ["push"] + (setUpstream ? ["--set-upstream"] : []) + (force ? ["--force-with-lease"] : []) + (tags ? ["--tags"] : [])
            + [remote, "refs/heads/\(local):refs/heads/\(remoteBranch)"]
    }

    public static func pull(remote: String?, branch: String?, rebase: Bool, autostash: Bool) -> [String] {
        var arguments = ["pull", "--no-edit", rebase ? "--rebase" : "--no-rebase"]
        if autostash { arguments.append("--autostash") }
        if let remote, let branch { arguments += [remote, branch] }
        return arguments
    }

    // MARK: 本地改动

    /// Discard Changes（未暂存的已跟踪文件）：恢复为暂存区里的版本，路径从 stdin 读入。
    public static let discardUnstaged = ["restore", "--worktree", "--pathspec-from-file=-", "--pathspec-file-nul"]

    /// Compare to Local Changes：提交与工作区比较。
    public static func diffNameStatus(base: String) -> [String] {
        ["diff", "--name-status", "-z", "-M", "--no-ext-diff", base, "--"]
    }

    public static func diffFile(base: String, paths: [String]) -> [String] {
        ["--literal-pathspecs", "diff", "-M", "--no-ext-diff", base, "--"] + paths
    }
}

/// 写入 .gitignore 的规则（Fork 的 Ignore 子菜单）。
public enum IgnoreRule {
    /// 忽略单个文件（相对仓库根目录、锚定到根目录）。
    public static func file(_ path: String) -> String { "/" + escape(path) }

    /// 忽略同扩展名的全部文件。
    public static func fileExtension(_ path: String) -> String? {
        let ext = (path as NSString).pathExtension
        return ext.isEmpty ? nil : "*." + escape(ext)
    }

    /// 转义 gitignore 通配字符和行首的 # / !。
    static func escape(_ text: String) -> String {
        var result = ""
        for character in text {
            if "*?[]\\".contains(character) { result.append("\\") }
            result.append(character)
        }
        if result.hasPrefix("#") || result.hasPrefix("!") { result = "\\" + result }
        if result.hasSuffix(" ") { result = String(result.dropLast()) + "\\ " }
        return result
    }

    /// 把规则追加到已有内容末尾（保证换行，不重复添加）。
    public static func append(_ rule: String, to content: String) -> String {
        let lines = content.components(separatedBy: "\n")
        if lines.contains(rule) { return content }
        var result = content
        if !result.isEmpty && !result.hasSuffix("\n") { result += "\n" }
        return result + rule + "\n"
    }
}

// MARK: - Worktree

/// `git worktree list --porcelain -z` 的一项。
public struct Worktree: Identifiable, Hashable, Sendable {
    public let path: String
    public let head: String?
    /// 检出的分支（refs/heads/ 之后的部分），分离 HEAD 时为 nil。
    public let branch: String?
    /// 主工作树（列表第一项）。
    public let isMain: Bool
    public let isBare: Bool
    public let isLocked: Bool
    /// 目录已不存在，可以 prune。
    public let isPrunable: Bool

    public var id: String { path }
    public var name: String { (path as NSString).lastPathComponent }
}

public enum WorktreeParser {
    public static let arguments = ["worktree", "list", "--porcelain", "-z"]

    public static func parse(_ data: Data) -> [Worktree] {
        var result: [Worktree] = []
        var fields: [String] = []
        func flush() {
            guard let first = fields.first, first.hasPrefix("worktree ") else { fields = []; return }
            var head: String?, branch: String?
            var bare = false, locked = false, prunable = false
            for field in fields.dropFirst() {
                if field.hasPrefix("HEAD ") { head = String(field.dropFirst(5)) }
                else if field.hasPrefix("branch ") {
                    let ref = String(field.dropFirst(7))
                    branch = ref.hasPrefix("refs/heads/") ? String(ref.dropFirst("refs/heads/".count)) : ref
                }
                else if field == "bare" { bare = true }
                else if field == "locked" || field.hasPrefix("locked ") { locked = true }
                else if field == "prunable" || field.hasPrefix("prunable ") { prunable = true }
            }
            result.append(Worktree(path: String(first.dropFirst("worktree ".count)), head: head, branch: branch,
                                   isMain: result.isEmpty, isBare: bare, isLocked: locked, isPrunable: prunable))
            fields = []
        }
        for chunk in data.split(separator: 0, omittingEmptySubsequences: false) {
            let field = String(decoding: chunk, as: UTF8.self)
            if field.isEmpty { flush() } else { fields.append(field) }
        }
        flush()
        return result
    }

    /// 新工作树的默认位置（与 Fork 一致）：主工作树旁的 “仓库名-worktrees” 目录下，以分支名命名（/ 换成 -）。
    public static func defaultPath(mainWorktree: String, branch: String) -> String {
        let parent = (mainWorktree as NSString).deletingLastPathComponent
        let repo = (mainWorktree as NSString).lastPathComponent
        let folder = (parent as NSString).appendingPathComponent(repo + "-worktrees")
        return (folder as NSString).appendingPathComponent(branch.replacingOccurrences(of: "/", with: "-"))
    }
}

extension GitCommand {
    /// Checkout as Worktree / New Worktree：在 path 检出已有的本地分支。
    public static func addWorktree(path: String, branch: String) -> [String] { ["worktree", "add", path, branch] }

    /// 新建分支并检出到新的工作树；start 为远程分支时 track 为 true，新分支跟踪它。
    public static func addWorktree(path: String, newBranch: String, start: String, track: Bool) -> [String] {
        ["worktree", "add"] + (track ? ["--track"] : []) + ["-b", newBranch, path, start]
    }

    /// Delete worktree：有未提交改动时 git 拒绝，需要 force。
    public static func removeWorktree(path: String, force: Bool) -> [String] {
        ["worktree", "remove"] + (force ? ["--force"] : []) + [path]
    }

    public static let pruneWorktrees = ["worktree", "prune"]
}
