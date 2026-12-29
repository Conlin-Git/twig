import Darwin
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
    public struct Plan: Sendable {
        public let items: [RebaseItem]
        let base: String
        let baseSHA: String
        let headSHA: String
        let headRef: String
    }

    private static let changed = "The branch, base or commit list changed. Reopen Interactive Rebase and review the new plan."

    /// `git rev-list` 参数：与 git 自己生成 todo 时选取的提交一致（排除合并提交和上游已有的等价提交），旧的在前。
    public static func revListArguments(base: String, head: String = "HEAD") -> [String] {
        ["rev-list", "--reverse", "--topo-order", "--no-merges", "--right-only", "--cherry-pick", "\(base)...\(head)"]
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

    private static func revisions(base: String, in directory: URL) async throws -> (headRef: String, headSHA: String, baseSHA: String) {
        let ref = try await Git.run(["symbolic-ref", "-q", "HEAD"], in: directory, readOnly: true, allowedStatus: [0, 1])
        let output = try await Git.run(["rev-parse", "--revs-only", "--end-of-options", "HEAD", base + "^{commit}"],
                                       in: directory, readOnly: true)
        let shas = output.text.split(separator: "\n")
        guard shas.count == 2 else { throw error(changed) }
        return (ref.text.trimmingCharacters(in: .newlines), String(shas[0]), String(shas[1]))
    }

    /// 读取基点之后可变基的提交，以仓库快照固定分支、HEAD 与基点。
    public static func load(base: String, in directory: URL) async throws -> Plan {
        let (headRef, headSHA, baseSHA) = try await revisions(base: base, in: directory)
        let list = try await Git.run(revListArguments(base: baseSHA, head: headSHA), in: directory, readOnly: true).text
        let shas = list.split(separator: "\n").map(String.init)
        let log = shas.isEmpty ? Data() : try await Git.run(["show", "--stdin", "-s", "-z", "--format=%H%x1f%s%x1f%B"],
                                                           in: directory, input: list + "\n", readOnly: true).data
        var byHash: [String: RebaseItem] = [:]
        for record in log.split(separator: 0) {
            let fields = String(decoding: record, as: UTF8.self).trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard fields.count >= 3 else { continue }
            let message = fields[2...].joined(separator: "\u{1f}").trimmingCharacters(in: .whitespacesAndNewlines)
            byHash[fields[0]] = RebaseItem(sha: fields[0], subject: fields[1], message: message)
        }
        let items = shas.compactMap { byHash[$0] }
        guard items.count == shas.count else { throw error(changed) }
        return Plan(items: items, base: base, baseSHA: baseSHA, headSHA: headSHA, headRef: headRef)
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Twig.InteractiveRebase", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // Git 在 checkout 之前调用 sequence editor。此时再次核实 HEAD、分支和基点，
    // 只接受 Git 实际生成的 pick 集合，并把 update-ref 跟随原提交移动到用户选择的位置。
    private static let sequenceEditor = #"""
    set -eu
    changed() { echo "$TWIG_CHANGED" >&2; exit 1; }
    test "$(git symbolic-ref -q HEAD || :)" = "$TWIG_HEAD_REF" || changed
    test "$(git rev-parse --verify HEAD)" = "$TWIG_HEAD_SHA" || changed
    test "$(git rev-parse --verify --end-of-options "$TWIG_BASE^{commit}")" = "$TWIG_BASE_SHA" || changed
    /usr/bin/awk '
        FILENAME == ARGV[1] {
            if (NF == 0 || substr($1, 1, 1) == "#") next
            if ($1 == "pick" && !($2 in expected)) { original = $2; expected[original] = 1; next }
            if ($1 == "update-ref" && original != "") { refs[original] = refs[original] $0 "\n"; next }
            exit 1
        }
        $1 != "exec" {
            if (!($2 in expected)) exit 1
            delete expected[$2]
            if (last != "") printf "%s", refs[last]
            last = $2
        }
        { print }
        END {
            for (sha in expected) exit 1
            printf "%s", refs[last]
        }
    ' "$1" "$TWIG_PLAN" > "$TWIG_PLAN.checked" || changed
    /bin/cp -R "$TWIG_MESSAGES" "$TWIG_REBASE_DIR/twig-messages"
    /bin/cp "$TWIG_PLAN.checked" "$1"
    """#

    public static func run(_ items: [RebaseItem], plan: Plan, updateRefs: Bool, in directory: URL) async throws {
        if let message = validate(items) { throw error(message) }
        guard try await revisions(base: plan.base, in: directory) == (plan.headRef, plan.headSHA, plan.baseSHA) else {
            throw error(changed)
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("twig-rebase-\(UUID().uuidString)")
        let messages = folder.appendingPathComponent("messages")
        try FileManager.default.createDirectory(at: messages, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let path = try await Git.run(["rev-parse", "--path-format=absolute", "--git-path", "rebase-merge"],
                                     in: directory, readOnly: true).text
        let rebaseDirectory = URL(fileURLWithPath: String(path.dropLast()))
        for (index, item) in items.enumerated() where item.action == .reword {
            try (item.newMessage.trimmingCharacters(in: .whitespacesAndNewlines) + "\n")
                .write(to: messages.appendingPathComponent("\(index).txt"), atomically: true, encoding: .utf8)
        }
        let todoFile = folder.appendingPathComponent("todo")
        let editorFile = folder.appendingPathComponent("editor")
        let todoText = todo(items) { rebaseDirectory.appendingPathComponent("twig-messages/\($0).txt").path }
        try todoText.write(to: todoFile, atomically: true, encoding: .utf8)
        try sequenceEditor.write(to: editorFile, atomically: true, encoding: .utf8)
        // 固定 todo 语法和完整 SHA。用户可在表格中自行安排 fixup、squash 和顺序。
        let options = ["-c", "core.abbrev=\(plan.headSHA.count)", "-c", "core.commentChar=#",
                       "-c", "rebase.abbreviateCommands=false", "-c", "rebase.instructionFormat=%s",
                       "-c", "rebase.autoSquash=false", "-c", "rebase.rebaseMerges=false",
                       "-c", "rebase.updateRefs=\(updateRefs)"]
        try await Git.run(options + GitCommand.interactiveRebase(base: plan.baseSHA, updateRefs: updateRefs), in: directory,
                          environment: ["GIT_SEQUENCE_EDITOR": "/bin/sh " + shellQuote(editorFile.path),
                                        "TWIG_PLAN": todoFile.path, "TWIG_MESSAGES": messages.path,
                                        "TWIG_REBASE_DIR": rebaseDirectory.path, "TWIG_CHANGED": changed,
                                        "TWIG_HEAD_REF": plan.headRef, "TWIG_HEAD_SHA": plan.headSHA,
                                        "TWIG_BASE": plan.base, "TWIG_BASE_SHA": plan.baseSHA])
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

/// Git 的 files 后端通过 ref 锁串行化 stash 的存取和 reflog 清理。
/// 原地更新一条 reflog 的说明，保留所有对象、次序与记录元数据。
extension StashEntry {
    /// stash@{n} 会随新的储藏移位，列表又由所有工作树共用。按序号操作前确认它仍指向选中的那一份。
    public func verify(in directory: URL) async throws {
        let current = try await Git.run(["rev-parse", "--verify", "--quiet", ref], in: directory, readOnly: true, allowedStatus: [0, 1, 128])
        guard current.text.trimmingCharacters(in: .whitespacesAndNewlines) == sha else {
            throw NSError(domain: "Twig.Stash", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "The stash list changed. Refresh and choose the stash again."
            ])
        }
    }
}

public enum StashRename {
    private static func error(_ text: String) -> NSError {
        NSError(domain: "Twig.Stash", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    public static func run(_ stash: StashEntry, message: String, in directory: URL) async throws {
        let label = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, !label.utf8.contains(where: { $0 < 32 }) else {
            throw error("Enter a single-line stash name.")
        }
        let backend = try await Git.run(["config", "--get", "extensions.refStorage"], in: directory,
                                        readOnly: true, allowedStatus: [0, 1])
        guard backend.status == 1 || backend.text.trimmingCharacters(in: .newlines).lowercased() == "files" else {
            throw error("Renaming stashes requires a repository using Git's files reference format.")
        }
        let common = try await Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: directory, readOnly: true)
        let git = URL(fileURLWithPath: String(common.text.dropLast()))
        let refLock = git.appendingPathComponent("refs/stash.lock")
        let log = git.appendingPathComponent("logs/refs/stash")
        let logLock = log.appendingPathExtension("lock")
        // O_EXCL 风格的占锁失败时，不删除其他进程的锁。
        try Data().write(to: refLock, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: refLock) }
        try Data().write(to: logLock, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: logLock) }
        var data = try Data(contentsOf: log)
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        let index = stash.index
        let stale = error("The stash list changed. Refresh and choose the stash again.")
        guard lines.last?.isEmpty == true, index >= 0, index < lines.count - 1,
              stash.ref == "stash@{\(index)}" else { throw stale }
        let record = lines[lines.count - 2 - index]
        guard let tab = record.firstIndex(of: 9) else { throw stale }
        let header = record[..<tab].split(separator: 32, maxSplits: 2)
        let messageRange = (tab + 1)..<record.endIndex
        guard header.count == 3, header[1].elementsEqual(stash.sha.utf8),
              record[messageRange].elementsEqual(stash.message.utf8) else { throw stale }
        data.replaceSubrange(messageRange, with: label.utf8)
        try data.write(to: log, options: .atomic)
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

    /// 只追加新字节，保留已有编码、权限和其他进程写入的内容。
    public static func append(_ rule: String, toFile url: URL) throws {
        try appendPatterns([rule], toFile: url)
    }

    public static func patterns(_ input: String) -> [String] {
        input.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map(String.init)
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 用临时工作树交给 Git 解释通配、目录与否定规则。预览只针对当前未跟踪的路径。
    public static func preview(_ patterns: [String], untracked: [String]) async throws -> [String] {
        guard !patterns.isEmpty, !untracked.isEmpty else { return [] }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("twig-ignore-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q", "--template="], in: directory)
        try Task.checkCancellation()
        try appendPatterns(patterns, toFile: directory.appendingPathComponent(".gitignore"))
        let matches = try await Git.run(["-c", "core.excludesFile=/dev/null", "check-ignore", "--no-index", "-z", "--stdin"],
                                        in: directory, input: untracked.joined(separator: "\0") + "\0",
                                        readOnly: true, allowedStatus: [0, 1])
        return matches.text.split(separator: "\0").map(String.init)
    }

    public static func appendPatterns(_ patterns: [String], toFile url: URL) throws {
        guard !patterns.isEmpty, patterns.allSatisfy({ !$0.isEmpty && !$0.utf8.contains(where: { $0 == 10 || $0 == 13 || $0 == 0 }) }) else {
            throw NSError(domain: "Twig.Ignore", code: 1, userInfo: [NSLocalizedDescriptionKey: "Enter a single-line ignore pattern."])
        }
        let fd = Darwin.open(url.path, O_RDWR | O_CREAT | O_APPEND | O_NOFOLLOW | O_NONBLOCK, 0o666)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw POSIXError(.EINVAL) }
        guard flock(fd, LOCK_EX) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let data = try handle.readToEnd() ?? Data()
        if patterns.count == 1 {
            let bytes = Data(patterns[0].utf8)
            // 后面的反向规则可能已覆盖旧规则，此时再次追加才符合预览。
            for line in data.split(separator: 10).reversed() {
                let body = line.last == 13 ? line.dropLast() : line[...]
                if body.isEmpty || body.first == 35 { continue }
                if body.elementsEqual(bytes) { return }
                if (body.first == 33) != (bytes.first == 33) { break }
            }
        }
        let newline = data.lastIndex(of: 10).map { $0 > 0 && data[$0 - 1] == 13 } == true ? Data([13, 10]) : Data([10])
        var addition = !data.isEmpty && data.last != 10 ? newline : Data()
        // 多条模式按输入顺序作为整体追加，不能跳过用于覆盖前一条规则的重复模式。
        for pattern in patterns {
            addition.append(contentsOf: pattern.utf8)
            addition.append(newline)
        }
        if data.suffix(addition.count) == addition,
           data.count == addition.count || data[data.count - addition.count - 1] == 10 { return }
        try handle.write(contentsOf: addition)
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
