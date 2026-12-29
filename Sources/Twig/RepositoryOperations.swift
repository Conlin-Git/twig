import AppKit
import TwigCore
import UniformTypeIdentifiers

/// 与 Fork 对齐的分支、标签、提交、储藏、远程和文件操作。命令参数统一来自 TwigCore 的 GitCommand（有真实仓库测试）。
extension RepositoryModel {
    // MARK: - 状态

    var tracking: (local: BranchRef, upstream: BranchRef)? {
        guard let current = currentBranch, let upstream = upstreamRemote(of: current) else { return nil }
        return (current, upstream)
    }

    /// 本地分支的上游远程分支（上游已删除时为 nil）。
    func upstreamRemote(of ref: BranchRef) -> BranchRef? {
        guard !ref.isRemote, !ref.upstreamGone, let upstream = ref.upstream else { return nil }
        return branches.first { $0.isRemote && $0.name == upstream }
    }

    var remoteBranches: [BranchRef] { branches.filter(\.isRemote) }

    /// Repository › New Branch / New Tag 的起点：当前 HEAD。
    var headTarget: Target? {
        guard let headSHA else { return nil }
        return Target(revision: headSHA, label: headBranch ?? String(headSHA.prefix(7)), sha: headSHA)
    }

    /// 用完整引用区分同名分支、远程分支和标签。
    func target(_ ref: BranchRef) -> Target { Target(revision: ref.fullName, label: ref.name, sha: ref.sha) }
    func target(_ tag: TagRef) -> Target { Target(revision: "refs/tags/" + tag.name, label: tag.name, sha: tag.sha) }
    func target(_ commit: Commit) -> Target { Target(revision: commit.sha, label: commit.shortSHA, sha: commit.sha) }

    /// 冲突、变基 edit 等需要用户处理时切到 Local Changes 并选中第一个冲突文件；
    /// 这时 git 的非零退出是预期中的，不弹错误窗口（与 Fork 一致，用提示条代替）。
    func showConflictsIfAny() {
        guard isMerging || !conflictedFiles.isEmpty else { return }
        section = .changes
        if let first = conflictedFiles.first { selectedChangeIDs = [first.id] }
    }

    /// 显示这个仓库的窗口；已有弹窗时取最上层的弹窗。
    private func hostWindow() async -> NSWindow? {
        let controller = WorkspaceWindowController.all.first { $0.workspace.repositories.contains { $0 === self } }
        var window = controller?.window ?? NSApp.keyWindow
        // 操作弹窗已关闭但动画还没结束时，挂在它上面的确认框会跟着消失，先等它收起。
        for _ in 0..<40 where sheet == nil && window?.attachedSheet != nil { try? await Task.sleep(for: .milliseconds(25)) }
        while let sheet = window?.attachedSheet { window = sheet }
        return window
    }

    /// 在仓库窗口上确认，不阻塞主线程。破坏性操作由 Cancel 响应 Return 和 Esc，随手按回车不会执行。
    func confirm(_ title: String, _ message: String, _ action: String, destructive: Bool = false) async -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: action)
        let cancel = alert.addButton(withTitle: "Cancel")
        if destructive {
            alert.buttons[0].hasDestructiveAction = true
            alert.buttons[0].keyEquivalent = ""
            cancel.keyEquivalent = "\r"
            alert.layout()
            let escape = NSButton(frame: .zero)
            escape.isTransparent = true
            escape.setAccessibilityElement(false)
            escape.keyEquivalent = "\u{1b}"
            escape.target = cancel
            escape.action = #selector(NSButton.performClick(_:))
            alert.window.contentView?.addSubview(escape)
        }
        guard let hostWindow = await hostWindow() else { return AppDelegate.shared.quiet ? false : alert.runModal() == .alertFirstButtonReturn }
        return await alert.beginSheetModal(for: hostWindow) == .alertFirstButtonReturn
    }

    private func copy(_ text: String) { Clipboard.copy(text) }

    // MARK: - Fetch / Pull / Push

    func fetch(remote: String?) async {
        await perform(remote.map { "Fetching \($0)…" } ?? "Fetching…", cancellable: true) {
            try await Git.run(GitCommand.fetch(remote: remote), in: directory)
        }
    }

    /// Quick Pull：从上游拉取，不弹窗。
    func quickPull() async {
        guard currentBranch?.upstream != nil, currentBranch?.upstreamGone == false else { sheet = .pull; return }
        await pull(remote: nil, branch: nil, rebase: false)
    }

    /// Quick Push：推送到上游；没有上游时打开 Push 弹窗。
    func quickPush() async {
        guard let (local, upstream) = tracking, let remote = upstream.remote else { sheet = .push; return }
        await push(local: local.name, remote: remote, remoteBranch: upstream.branchName, setUpstream: false)
    }

    // MARK: - 分支

    func createBranch(_ name: String, at target: Target, checkout: Bool) async {
        await perform("Creating branch \(name)…") {
            try await Git.run(GitCommand.createBranch(name, at: target.revision, checkout: checkout), in: directory)
        }
    }

    func renameBranch(_ ref: BranchRef, to name: String) async {
        await perform("Renaming \(ref.name)…") {
            try await Git.run(GitCommand.renameBranch(ref.name, to: name), in: directory)
        }
    }

    /// 删除本地分支（可同时删除上游远程分支）。未完全合并时 git 拒绝，询问后强制删除。
    func deleteBranch(_ ref: BranchRef, alsoRemote: Bool) async {
        let upstream = alsoRemote ? upstreamRemote(of: ref) : nil
        var notMerged = false
        await perform("Deleting \(ref.name)…", cancellable: upstream != nil) {
            do {
                try await Git.run(GitCommand.deleteBranch(ref.name, force: false), in: directory)
            } catch let error as GitError where error.output.contains("not fully merged") {
                notMerged = true
                return
            }
            if let upstream, let remote = upstream.remote {
                try await Git.run(GitCommand.deleteRemoteBranch(remote: remote, branch: upstream.branchName), in: directory)
            }
        }
        let remoteNote = upstream.map { " The remote branch '\($0.name)' will also be deleted." } ?? ""
        guard notMerged, await confirm("Branch '\(ref.name)' is not fully merged.",
                                       "Deleting it will lose the commits that are only on this branch." + remoteNote, "Delete anyway",
                                       destructive: true) else { return }
        await perform("Deleting \(ref.name)…", cancellable: upstream != nil) {
            // 确认期间分支可能有了新提交，那些提交不在刚才确认的范围内。
            let tip = try await Git.run(["rev-parse", "--verify", "refs/heads/" + ref.name], in: directory, readOnly: true)
            guard tip.text.trimmingCharacters(in: .newlines) == ref.sha else {
                throw NSError(domain: "Twig.Branch", code: 1, userInfo: [NSLocalizedDescriptionKey: "The branch changed. Review it and try again."])
            }
            try await Git.run(GitCommand.deleteBranch(ref.name, force: true), in: directory)
            if let upstream, let remote = upstream.remote {
                try await Git.run(GitCommand.deleteRemoteBranch(remote: remote, branch: upstream.branchName), in: directory)
            }
        }
    }

    func deleteRemoteBranch(_ ref: BranchRef) async {
        guard let remote = ref.remote, await confirm("Delete remote branch '\(ref.name)'?",
                                                     "The branch will be deleted from the remote repository.", "Delete",
                                                     destructive: true) else { return }
        await perform("Deleting \(ref.name)…", cancellable: true) {
            try await Git.run(GitCommand.deleteRemoteBranch(remote: remote, branch: ref.branchName), in: directory)
        }
    }

    func setUpstream(_ ref: BranchRef, to upstream: BranchRef?) async {
        await perform("Updating tracking of \(ref.name)…") {
            if let upstream {
                try await Git.run(GitCommand.setUpstream(ref.name, to: upstream.name), in: directory)
            } else {
                try await Git.run(GitCommand.unsetUpstream(ref.name), in: directory)
            }
        }
    }

    /// Fast-Forward 'x' to 'origin/x'。
    func fastForward(_ ref: BranchRef) async {
        guard let upstream = upstreamRemote(of: ref) else { return }
        await perform("Fast-forwarding \(ref.name)…") {
            if ref.isHead {
                try await Git.run(GitCommand.fastForwardHead(to: upstream.name), in: directory)
            } else {
                try await Git.run(GitCommand.fastForward(ref.name, toRemoteRef: upstream.fullName), in: directory)
            }
        }
    }

    func checkoutDetached(_ target: Target) async {
        guard !isBusy, !isMerging else { return }
        guard await confirm("Checkout '\(target.label)'?",
                            "You will be in 'detached HEAD' state. Commits made there do not belong to any branch.", "Checkout")
        else { return }
        await perform("Checking out \(target.label)…") {
            try await Git.run(GitCommand.checkoutDetached(target.sha), in: directory)
        }
    }

    // MARK: - 标签

    func createTag(_ name: String, at target: Target, message: String, pushToAllRemotes: Bool) async {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        await perform("Creating tag \(name)…", cancellable: pushToAllRemotes) {
            try await Git.run(GitCommand.createTag(name, at: target.sha, annotated: !trimmed.isEmpty), in: directory,
                              input: trimmed.isEmpty ? nil : trimmed + "\n")
            if pushToAllRemotes {
                for remote in remotes { try await Git.run(GitCommand.pushTag(name, remote: remote), in: directory) }
            }
        }
    }

    func pushTag(_ tag: TagRef, to remote: String) async {
        await perform("Pushing \(tag.name) to \(remote)…", cancellable: true) {
            try await Git.run(GitCommand.pushTag(tag.name, remote: remote), in: directory)
        }
    }

    /// 删除标签；勾选 “Delete tag from remote repositories” 时从每个远程删除（远程本来没有该标签不算失败）。
    func deleteTag(_ tag: TagRef, fromRemotes: Bool) async {
        await perform("Deleting tag \(tag.name)…", cancellable: fromRemotes) {
            if fromRemotes {
                for remote in remotes {
                    do {
                        try await Git.run(GitCommand.deleteRemoteTag(tag.name, remote: remote), in: directory)
                    } catch let error as GitError where error.output.contains("remote ref does not exist") {}
                }
            }
            try await Git.run(GitCommand.deleteTag(tag.name), in: directory)
        }
    }

    // MARK: - 合并 / 变基

    func rebase(onto target: Target, updateRefs: Bool, autostash: Bool) async {
        let ok = await perform("Rebasing onto \(target.label)…", mayConflict: true) {
            try await Git.run(GitCommand.rebase(onto: target.revision, updateRefs: updateRefs, autostash: autostash), in: directory)
        }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func interactiveRebase(_ items: [RebaseItem], plan: InteractiveRebase.Plan, updateRefs: Bool) async {
        let ok = await perform("Rebasing…", mayConflict: true) {
            try await InteractiveRebase.run(items, plan: plan, updateRefs: updateRefs, in: directory)
        }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func continueOperation() async {
        guard let kind = mergeState?.kind, let arguments = GitCommand.continueOperation(kind) else { return }
        let ok = await perform("Continuing \(kind.title.lowercased())…", mayConflict: true) {
            try verifyDisplayedOperation()
            try await Git.run(arguments, in: directory)
        }
        if mergeState == nil { commitSubject = ""; commitDescription = "" }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func skipOperation() async {
        guard let kind = mergeState?.kind, let arguments = GitCommand.skipOperation(kind) else { return }
        let ok = await perform("Skipping…", mayConflict: true) {
            try verifyDisplayedOperation()
            try await Git.run(arguments, in: directory)
        }
        if mergeState == nil { commitSubject = ""; commitDescription = "" }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func abortOperation() async {
        guard let kind = mergeState?.kind else { return }
        let expected = displayedOperation
        guard await confirm("Do you want to abort the \(kind.title.lowercased())?", "All uncommitted changes will be lost.",
                            "Abort \(kind.title.lowercased())", destructive: true) else { return }
        let aborted = await perform("Aborting \(kind.title.lowercased())…") {
            try verifyDisplayedOperation(expected)
            try await Git.run(GitCommand.abortOperation(kind), in: directory)
        }
        if aborted { commitSubject = ""; commitDescription = "" }
    }

    // MARK: - 提交

    func reset(to commit: Commit, mode: ResetMode) async {
        await perform("Resetting to \(commit.shortSHA)…") {
            try await Git.run(GitCommand.reset(mode, to: commit.sha), in: directory)
        }
    }

    /// 预判 cherry-pick / revert 是否会冲突（需要 git 2.40+；不支持时返回 nil）。
    func willConflict(_ commit: Commit, mainline: Int, revert: Bool) async -> Bool? {
        let parentIndex = max(mainline - 1, 0)
        guard parentIndex < commit.parents.count else { return nil }
        let parent = commit.parents[parentIndex]
        let arguments = revert ? GitCommand.mergeTreeCheck(base: commit.sha, theirs: parent)
                               : GitCommand.mergeTreeCheck(base: parent, theirs: commit.sha)
        guard let output = try? await Git.run(arguments, in: directory, readOnly: true, allowedStatus: [0, 1]) else { return nil }
        return output.status == 1
    }

    func cherryPick(_ commit: Commit, mainline: Int?, commitChanges: Bool, appendOrigin: Bool) async {
        let ok = await perform("Cherry-picking \(commit.shortSHA)…", mayConflict: true) {
            try await Git.run(GitCommand.cherryPick(commit.sha, mainline: mainline, commit: commitChanges, appendOrigin: appendOrigin),
                              in: directory)
        }
        if ok, !commitChanges { section = .changes }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func revert(_ commit: Commit, mainline: Int?, commitChanges: Bool) async {
        let ok = await perform("Reverting \(commit.shortSHA)…", mayConflict: true) {
            try await Git.run(GitCommand.revert(commit.sha, mainline: mainline, commit: commitChanges), in: directory)
        }
        if ok, !commitChanges { section = .changes }
        if ok || enteredConflict { showConflictsIfAny() }
    }

    func copySHA(_ commit: Commit) { copy(commit.sha) }

    func prepareCommitEdit(_ commit: Commit, parent: String, action: RebaseAction) async {
        do {
            let sha: String
            if action.combinesWithPrevious {
                sha = try await Git.run(["rev-parse", "--verify", parent + "^{commit}^"], in: directory, readOnly: true)
                    .text.trimmingCharacters(in: .newlines)
            } else {
                sha = parent
            }
            sheet = .editCommit(.init(revision: sha, label: String(sha.prefix(7)), sha: sha), commit.sha, action)
        } catch { failure = Failure(title: "Edit Commit", message: error.localizedDescription) }
    }

    func copyCommitInfo(_ commit: Commit) async {
        do {
            let info = try await Git.run(["show", "-s", "--no-show-signature", "--format=fuller", commit.sha, "--"],
                                         in: directory, readOnly: true)
            copy(info.text)
        } catch { failure = Failure(title: "Copy Commit Info", message: error.localizedDescription) }
    }

    /// 完整的提交说明（标题和正文）。
    func copyCommitMessage(_ commit: Commit) async {
        do {
            let message = try await Git.run(["show", "-s", "--no-show-signature", "--format=%B", commit.sha, "--"], in: directory, readOnly: true)
            copy(message.text.trimmingCharacters(in: .whitespacesAndNewlines))
        } catch { failure = Failure(title: "Copy Commit Message", message: error.localizedDescription) }
    }

    func savePatch(_ commit: Commit) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.patchFileName(commit.subject)
        panel.allowedContentTypes = [UTType(filenameExtension: "patch") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await perform("Saving patch…") {
                let output = try await Git.run(GitCommand.formatPatch(commit.sha), in: directory, readOnly: true)
                try output.data.write(to: url)
            }
        }
    }

    static func patchFileName(_ subject: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_."))
        let cleaned = subject.unicodeScalars.map { allowed.contains($0) ? String($0) : "-" }.joined()
            .split(separator: "-").joined(separator: "-")
        return (cleaned.isEmpty ? "changes" : String(cleaned.prefix(60))) + ".patch"
    }

    /// Repository › Apply Patch…：把补丁应用到工作区。
    func applyPatch() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let ok = await perform("Applying patch…") {
                let text = try String(contentsOf: url, encoding: .utf8)
                try await Git.run(GitCommand.applyPatch, in: directory, input: text)
            }
            if ok { section = .changes }
        }
    }

    // MARK: - 储藏

    /// Save Stash：files 为空时储藏全部改动。Stage new files 勾选时先暂存未跟踪文件，让它们一起进入储藏。
    func saveStash(message: String, files: [FileChange], stageNewFiles: Bool) async {
        let scope = files.isEmpty ? status.all : files
        let untracked = scope.filter { $0.kind == .untracked }.map(\.path)
        // 不暂存新文件时，未跟踪文件不在 git 的索引里，不能作为 stash 的路径。
        let paths = Array(Set(files.filter { stageNewFiles || $0.kind != .untracked }
            .flatMap { [$0.oldPath, $0.path].compactMap { $0 } }))
        guard files.isEmpty || !paths.isEmpty else {
            failure = Failure(title: "Saving stash failed", message: "The selected files are new. Check “Stage new files” to stash them.")
            return
        }
        await perform("Saving stash…") {
            if stageNewFiles, !untracked.isEmpty {
                try await Git.run(["add", "--pathspec-from-file=-", "--pathspec-file-nul"], in: directory,
                                  input: Self.pathspec(untracked))
            }
            try await Git.run(GitCommand.stash(message: message, withPaths: !files.isEmpty), in: directory,
                              input: files.isEmpty ? nil : Self.pathspec(paths))
        }
    }

    func applyStash(_ stash: StashEntry, deleteAfterApplying: Bool) async {
        let ok = await perform("Applying stash…", mayConflict: true) {
            try await stash.verify(in: directory)
            try await Git.run(deleteAfterApplying ? GitCommand.stashPop(stash.ref) : GitCommand.stashApply(stash.ref),
                              in: directory)
        }
        guard ok || enteredConflict else { return }
        section = .changes
        showConflictsIfAny()
    }

    func renameStash(_ stash: StashEntry, to message: String) async {
        await perform("Renaming stash…") {
            try await StashRename.run(stash, message: message, in: directory)
        }
    }

    func deleteStash(_ stash: StashEntry) async {
        guard await confirm("Delete stash '\(stash.title)'?", "The stashed changes will be lost.", "Delete", destructive: true) else { return }
        await perform("Deleting stash…") {
            try await stash.verify(in: directory)
            try await Git.run(GitCommand.stashDrop(stash.ref), in: directory)
        }
    }

    // MARK: - 远程

    func saveRemote(original: String?, name: String, url: String) async {
        let currentURL: String?
        if let original {
            currentURL = try? await Git.run(["remote", "get-url", original], in: directory, readOnly: true).text
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            currentURL = nil
        }
        await perform(original == nil ? "Adding remote \(name)…" : "Saving remote \(name)…", cancellable: original == nil) {
            guard let original else {
                try await Git.run(GitCommand.addRemote(name, url: url), in: directory)
                try await Git.run(GitCommand.fetch(remote: name), in: directory)
                return
            }
            if original != name { try await Git.run(GitCommand.renameRemote(original, to: name), in: directory) }
            if currentURL != url { try await Git.run(GitCommand.setRemoteURL(name, url: url), in: directory) }
        }
    }

    func remoteURL(_ name: String) async -> String {
        (try? await Git.run(["remote", "get-url", name], in: directory, readOnly: true).text
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? ""
    }

    func deleteRemote(_ name: String) async {
        guard await confirm("Delete remote '\(name)'?", "Its remote-tracking branches will be removed too.", "Delete",
                            destructive: true) else { return }
        await perform("Deleting remote \(name)…") {
            try await Git.run(GitCommand.removeRemote(name), in: directory)
        }
    }

    // MARK: - 本地文件

    /// Discard Changes…（未暂存）：已跟踪文件恢复为暂存区版本，未跟踪文件移到废纸篓。
    func discard(_ files: [FileChange]) async {
        let selected = files.filter { !$0.staged && $0.kind != .conflicted }
        guard !selected.isEmpty, await confirm("Do you want to discard all your changes in the selected files?",
                                               "All uncommitted changes will be lost.", "Discard", destructive: true) else { return }
        // 确认期间已暂存或状态变了的文件不再处理，例如刚加入暂存区的新文件不该移到废纸篓。
        let current = Set(status.unstaged), targets = selected.filter(current.contains)
        guard !targets.isEmpty else { return }
        let untracked = targets.filter { $0.kind == .untracked }
        let tracked = targets.filter { $0.kind != .untracked }.map(\.path)
        await perform("Discarding changes…") {
            if !tracked.isEmpty {
                try await Git.run(GitCommand.discardUnstaged, in: directory, input: Self.pathspec(tracked))
            }
            for file in untracked {
                try FileManager.default.trashItem(at: directory.appendingPathComponent(file.path), resultingItemURL: nil)
            }
        }
    }

    func stageAll() async { await stage(status.unstaged, allChanges: true) }
    func unstageAll() async { await unstage(status.staged) }

    /// 把规则追加到仓库根目录的 .gitignore。
    func ignore(_ pattern: String) async {
        guard !pattern.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        await ignore(patterns: [pattern])
    }

    func ignore(patterns: [String]) async {
        guard !patterns.isEmpty else { return }
        await perform("Updating .gitignore…") {
            let url = directory.appendingPathComponent(".gitignore")
            try await Task.detached { try IgnoreRule.appendPatterns(patterns, toFile: url) }.value
        }
    }

    func open(_ files: [FileChange]) {
        for file in files { NSWorkspace.shared.open(directory.appendingPathComponent(file.path)) }
    }

    func openExternalDiff(_ files: [FileChange], staged: Bool) async {
        do {
            var tool = ""
            for key in ["diff.guitool", "diff.tool"] {
                let value = try await Git.run(["config", "--get", key], in: directory, readOnly: true, allowedStatus: [0, 1])
                tool = value.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !tool.isEmpty { break }
            }
            guard !tool.isEmpty else {
                failure = Failure(title: "External Diff", message: "Set diff.guitool or diff.tool in your Git configuration, then try again.")
                return
            }
            let arguments = ["--literal-pathspecs", "difftool", "--no-prompt", "--tool=" + tool] + (staged ? ["--cached"] : [])
            try await Git.run(arguments + ["--"] + files.flatMap { [$0.path, $0.oldPath].compactMap { $0 } }, in: directory, readOnly: true)
        } catch { failure = Failure(title: "External Diff", message: error.localizedDescription) }
    }

    func copyPaths(_ files: [FileChange]) { copy(files.map(\.path).joined(separator: "\n")) }

    /// Save as Patch…（本地改动）：已暂存的用 --cached，未暂存的用工作区 diff，未跟踪文件与 /dev/null 比较。
    func savePatch(_ files: [FileChange]) {
        guard !files.isEmpty else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = files.count == 1 ? files[0].fileName + ".patch" : "changes.patch"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            await perform("Saving patch…") {
                var patch = Data()
                let staged = files.filter(\.staged).flatMap { [$0.oldPath, $0.path].compactMap { $0 } }
                let unstaged = files.filter { !$0.staged && $0.kind != .untracked }.map(\.path)
                if !staged.isEmpty {
                    patch += try await Git.run(["--literal-pathspecs", "diff", "--cached", "--binary", "--no-ext-diff", "-M", "--"] + staged, in: directory,
                                               readOnly: true).data
                }
                if !unstaged.isEmpty {
                    patch += try await Git.run(["--literal-pathspecs", "diff", "--binary", "--no-ext-diff", "--"] + unstaged, in: directory, readOnly: true).data
                }
                for file in files where file.kind == .untracked {
                    patch += try await Git.run(["diff", "--binary", "--no-ext-diff", "--no-index", "--", "/dev/null", file.path],
                                               in: directory, readOnly: true, allowedStatus: [0, 1]).data
                }
                try patch.write(to: url)
            }
        }
    }

    // MARK: - Compare to Local Changes

    func compareFiles(_ commit: Commit) async -> [FileChange] {
        guard let output = try? await Git.run(GitCommand.diffNameStatus(base: commit.sha), in: directory, readOnly: true) else { return [] }
        return await Task.detached { NameStatusParser.parse(output.data) }.value
    }
}

// MARK: - Worktree

extension RepositoryModel {
    private static func canonical(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    /// 侧边栏 Worktrees 列出的工作树：除当前打开的这个以外的全部（与 Fork 一致），不含裸仓库。
    var otherWorktrees: [Worktree] {
        let current = Self.canonical(directory.path)
        return worktrees.filter { !$0.isBare && Self.canonical($0.path) != current }
    }

    var mainWorktreePath: String { worktrees.first?.path ?? directory.path }

    /// 分支已在其他工作树检出时返回那个工作树（git 不允许同一分支检出两次）。
    func worktree(checkingOut branch: String) -> Worktree? {
        otherWorktrees.first { $0.branch == branch }
    }

    func defaultWorktreePath(for branch: String) -> String {
        WorktreeParser.defaultPath(mainWorktree: mainWorktreePath, branch: branch)
    }

    /// 新建工作树：existing 为已有本地分支；否则新建 newBranch（从 start 开始，start 为远程分支时跟踪它）。
    func addWorktree(path: String, existing: String?, newBranch: String?, start: String, track: Bool) async {
        await perform("Creating worktree…") {
            if let existing {
                try await Git.run(GitCommand.addWorktree(path: path, branch: existing), in: directory)
            } else if let newBranch {
                try await Git.run(GitCommand.addWorktree(path: path, newBranch: newBranch, start: start, track: track), in: directory)
            }
        }
    }

    /// Open 'name'：在当前窗口新开一个标签。
    func openWorktree(_ worktree: Worktree) {
        let window = WorkspaceWindowController.all.first { $0.workspace.repositories.contains { $0 === self } }
        AppDelegate.shared.open(OpenRequest(paths: [worktree.path], placement: .currentWindow), into: window)
    }

    func copyPath(_ worktree: Worktree) { copy(worktree.path) }

    /// Delete worktree：确认后 `git worktree remove`；有未提交改动时再次确认后强制删除。打开着的同一工作树标签会关闭。
    func deleteWorktree(_ worktree: Worktree) async {
        guard await confirm("Delete worktree '\(worktree.name)'", "Do you want to delete worktree '\(worktree.path)'?", "Delete",
                            destructive: true) else { return }
        var dirty = false
        await perform("Deleting worktree…") {
            do {
                try await Git.run(GitCommand.removeWorktree(path: worktree.path, force: false), in: directory)
            } catch let error as GitError where error.output.contains("modified or untracked files") || error.output.contains("--force") {
                dirty = true
            }
        }
        if dirty {
            guard await confirm("Worktree '\(worktree.name)' contains modified or untracked files.",
                                "Deleting it will lose these changes.", "Delete anyway", destructive: true) else { return }
            await perform("Deleting worktree…") {
                try await Git.run(GitCommand.removeWorktree(path: worktree.path, force: true), in: directory)
            }
        }
        if !FileManager.default.fileExists(atPath: worktree.path) {
            let path = Self.canonical(worktree.path)
            for controller in WorkspaceWindowController.all {
                let removed = controller.workspace.repositories.filter { Self.canonical($0.directory.path) == path }
                // 目录已删除，工作区里也不再保留它。
                for repo in removed { controller.workspace.close(repo.id) }
                if !removed.isEmpty, controller.workspace.repositories.isEmpty { controller.window?.performClose(nil) }
            }
        }
    }
}

extension RepositoryModel {
    func discardPatch(_ patch: WorkingPatch, from source: FileDiffSource, options: DiffDisplayOptions) async {
        guard selectedChange == source.file, !isBusy, !source.file.staged else { return }
        let scope = patch.lineCount.map { "\($0) selected line(s)" } ?? "the selected hunk"
        guard await confirm("Discard " + scope + "?", "This removes these changes from " + source.file.path + " in the working tree.",
                            "Discard Changes", destructive: true) else { return }
        await perform("Discarding changes…") {
            try await source.discard(patch, options: options)
        }
    }
}
