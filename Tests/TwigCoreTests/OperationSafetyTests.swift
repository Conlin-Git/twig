import AppKit
import Combine
import SwiftUI
import XCTest
@testable import TwigCore
@testable import Twig

@MainActor
final class OperationSafetyTests: OffscreenUITestCase {
    private func controller(_ repo: RepositoryModel) async throws -> NSWindow {
        let controller = WorkspaceWindowController.make()
        controller.workspace.attach(repo)
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        addTeardownBlock { @MainActor in controller.close() }
        try await settle(window)
        return window
    }

    private func buttons(_ window: NSWindow?) -> [NSButton] { descendants(window?.contentView).compactMap { $0 as? NSButton } }

    // MARK: - 并发

    func testSnapshotsReadDuringAWriteAreDiscarded() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        let repo = try await model(directory)
        repo.isActive = true
        var seen: [[String]] = []
        let observation = repo.$status.sink { seen.append($0.all.map(\.path)) }
        defer { observation.cancel() }
        await repo.perform("Writing…") {
            try write("temporary", to: "midway.txt", in: directory)
            // 写操作途中窗口激活等触发的刷新会读到中间状态。
            let refresh = Task { await repo.refresh(.status) }
            await refresh.value
            try FileManager.default.removeItem(at: directory.appendingPathComponent("midway.txt"))
            try write("final", to: "result.txt", in: directory)
        }
        XCTAssertEqual(repo.status.all.map(\.path), ["result.txt"])
        XCTAssertFalse(seen.contains { $0.contains("midway.txt") }, "\(seen)")
        repo.shutdown()
    }

    func testRevealWaitsForTheCommitInsteadOfForgettingIt() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        try await git(["switch", "-qc", "side"], in: directory)
        try await commit("hidden", in: directory)
        let hidden = try await git(["rev-parse", "HEAD"], in: directory)
        try await git(["switch", "-q", "main"], in: directory)
        try await git(["merge", "-q", "--no-ff", "side", "-m", "merge"], in: directory)
        try await git(["branch", "-D", "side"], in: directory)
        let repo = try await model(directory)
        repo.setAllMergesCollapsed(true)
        try await waitUntil { repo.commits.count == 2 }
        // 紧接着又有折叠切换时，定位仍应落到目标提交。
        repo.reveal(sha: hidden)
        repo.setAllMergesCollapsed(false)
        try await waitUntil { repo.selectedCommitSHA == hidden }
        XCTAssertEqual(repo.takeScrollRequest(), hidden)
        XCTAssertNil(repo.takeScrollRequest())
    }

    // MARK: - 提交说明

    func testSquashMessageIsSuggestedOncePerSquash() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        for name in ["one", "two"] {
            try await git(["switch", "-qc", name, "main"], in: directory)
            try write(name, to: name + ".txt", in: directory)
            try await commit("add " + name, in: directory)
        }
        try await git(["switch", "-q", "main"], in: directory)
        let repo = try await model(directory)
        try await git(["merge", "--squash", "one"], in: directory)
        await repo.refresh()
        XCTAssertFalse(repo.commitSubject.isEmpty)
        repo.commitSubject = ""
        repo.commitDescription = ""
        await repo.refresh()
        XCTAssertEqual(repo.commitSubject, "", "A cleared suggestion stays cleared")
        repo.commitSubject = "Squash one"
        await repo.commit()
        XCTAssertNil(repo.failure)
        try await git(["merge", "--squash", "two"], in: directory)
        await repo.refresh()
        XCTAssertTrue(repo.commitDescription.contains("add two") || repo.commitSubject.contains("two") || !repo.commitSubject.isEmpty)
    }

    func testAmendPrefillIsRemovedWhenTurnedOff() async throws {
        let directory = try await repository()
        try await git(["commit", "-qm", "Subject", "-m", "Body", "--allow-empty"], in: directory)
        let repo = try await model(directory)
        repo.amend = true
        try await waitUntil { repo.commitSubject == "Subject" }
        XCTAssertEqual(repo.commitDescription, "Body")
        repo.amend = false
        XCTAssertEqual(repo.commitSubject + repo.commitDescription, "")
        repo.amend = true
        try await waitUntil { repo.commitSubject == "Subject" }
        repo.commitSubject = "Edited"
        repo.amend = false
        XCTAssertEqual(repo.commitSubject, "Edited", "Edited text is kept")
        // 只写了正文时不覆盖。
        repo.commitSubject = ""
        repo.commitDescription = "Draft body"
        repo.amend = true
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(repo.commitSubject, "")
        XCTAssertEqual(repo.commitDescription, "Draft body")
    }

    func testSubjectReturnMovesToDescription() async throws {
        let directory = try await repository()
        let repo = try await model(directory)
        let window = try await window(ChangesView(repo: repo, selection: repo.changeSelectionSignal), width: 900, height: 600)
        let fields = all(NSTextField.self, in: window)
        let subject = try XCTUnwrap(fields.first { $0.placeholderString == "Commit subject" })
        let description = try XCTUnwrap(fields.first { $0.placeholderString == "Description" })
        window.makeFirstResponder(subject)
        try await settle(window)
        XCTAssertNotNil(subject.currentEditor())
        (window.firstResponder as? NSTextView)?.insertNewline(nil)
        try await waitUntil { description.currentEditor() != nil }
    }

    // MARK: - 失败时的界面

    func testFailedOperationsDoNotLeaveTheHistory() async throws {
        let directory = try await repository()
        try write("base", to: "a.txt", in: directory)
        try await commit("base", in: directory)
        try write("next", to: "a.txt", in: directory)
        try await commit("next", in: directory)
        try write("local", to: "a.txt", in: directory)
        let repo = try await model(directory)
        repo.section = .commits
        // 本地改动会被覆盖，git 拒绝执行。
        await repo.revert(repo.commits[0], mainline: nil, commitChanges: false)
        XCTAssertNotNil(repo.failure)
        XCTAssertEqual(repo.section, .commits)
        repo.failure = nil
        try await git(["checkout", "-q", "--", "a.txt"], in: directory)
        await repo.refresh()
        await repo.revert(repo.commits[0], mainline: nil, commitChanges: false)
        XCTAssertNil(repo.failure)
        XCTAssertEqual(repo.section, .changes)
    }

    func testErrorsNameTheFailingCommand() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        let repo = try await model(directory)
        try await git(["remote", "add", "origin", directory.appendingPathComponent("missing").path], in: directory)
        await repo.refresh()
        let target = try XCTUnwrap(repo.headTarget)
        await repo.createTag("v1", at: target, message: "", pushToAllRemotes: true)
        let message = try XCTUnwrap(repo.failure?.message)
        XCTAssertTrue(message.contains("git push exited with code"), message)
        XCTAssertEqual(repo.tags.map(\.name), ["v1"])
        let output = try XCTUnwrap(repo.activities.first { $0.failed }?.output)
        XCTAssertEqual(output.components(separatedBy: "git push exited with code").count, 2, output)
    }

    func testFailureIsShownAfterOrInsideTheOpenSheet() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        repo.sheet = .newBranch(try XCTUnwrap(repo.headTarget))
        try await waitUntil { window.attachedSheet != nil }
        repo.failure = .init(title: "Fetch failed", message: "offline")
        try await waitUntil("An error during a sheet is presented on it") { window.attachedSheet?.attachedSheet != nil }
        repo.failure = nil
        try await waitUntil { window.attachedSheet?.attachedSheet == nil }
        // 弹窗关闭的同时出错：弹窗消失后显示错误。
        repo.sheet = nil
        repo.failure = .init(title: "Create failed", message: "exists")
        try await waitUntil {
            window.attachedSheet.map { self.descendants($0.contentView).contains { ($0 as? NSTextView)?.string.contains("exists") == true
                || ($0 as? NSTextField)?.stringValue.contains("exists") == true } || $0.frame.width >= 560 } ?? false
        }
        repo.failure = nil
        try await waitUntil { window.attachedSheet == nil }
    }

    // MARK: - 确认与破坏性操作

    func testDestructiveConfirmationDefaultsToCancel() async throws {
        let directory = try await repository()
        try write("base", to: "a.txt", in: directory)
        try await commit("base", in: directory)
        try write("changed", to: "a.txt", in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        for (characters, code) in [("\r", UInt16(36)), ("\u{1b}", 53)] {
            let discarding = Task { await repo.discard(repo.status.unstaged) }
            try await waitUntil { window.attachedSheet != nil }
            let alert = try XCTUnwrap(window.attachedSheet)
            let discard = try XCTUnwrap(buttons(alert).first { $0.title == "Discard" })
            XCTAssertTrue(discard.hasDestructiveAction)
            XCTAssertNotEqual(discard.keyEquivalent, "\r")
            if characters == "\r" {
                XCTAssertEqual(alert.defaultButtonCell?.title, "Cancel")
                buttons(alert).first { $0.title == "Cancel" }?.performClick(nil)
            } else {
                XCTAssertTrue(try XCTUnwrap(alert.contentView).performKeyEquivalent(with: key(characters, code: code, in: alert)))
            }
            await discarding.value
            XCTAssertEqual(repo.status.unstaged.count, 1)
        }
        let discarding = Task { await repo.discard(repo.status.unstaged) }
        try await waitUntil { window.attachedSheet != nil }
        buttons(window.attachedSheet).first { $0.title == "Discard" }?.performClick(nil)
        await discarding.value
        XCTAssertTrue(repo.status.isEmpty)
    }

    func testRemoteBranchDeletionAsksFirstAndMentionsTheRemote() async throws {
        let remote = try folder()
        try await git(["init", "-q", "--bare"], in: remote)
        let directory = try await repository()
        try await commit("base", in: directory)
        try await git(["remote", "add", "origin", remote.path], in: directory)
        try await git(["switch", "-qc", "topic"], in: directory)
        try await commit("topic", in: directory)
        try await git(["push", "-qu", "origin", "topic"], in: directory)
        try await commit("only local", in: directory)
        try await git(["switch", "-q", "main"], in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        func text(_ alert: NSWindow?) -> String { descendants(alert?.contentView).compactMap { ($0 as? NSTextField)?.stringValue }.joined(separator: "\n") }
        let remoteRef = try XCTUnwrap(repo.branches.first { $0.name == "origin/topic" })
        let deletingRemote = Task { await repo.deleteRemoteBranch(remoteRef) }
        try await waitUntil { window.attachedSheet != nil }
        buttons(window.attachedSheet).first { $0.title == "Cancel" }?.performClick(nil)
        await deletingRemote.value
        XCTAssertTrue(repo.branches.contains { $0.name == "origin/topic" })

        let local = try XCTUnwrap(repo.localBranches.first { $0.name == "topic" })
        let deleting = Task { await repo.deleteBranch(local, alsoRemote: true) }
        try await waitUntil { window.attachedSheet != nil }
        XCTAssertTrue(text(window.attachedSheet).contains("origin/topic"), text(window.attachedSheet))
        buttons(window.attachedSheet).first { $0.title == "Delete anyway" }?.performClick(nil)
        await deleting.value
        XCTAssertEqual(repo.branches.map(\.name), ["main"])
    }

    func testInputSheetsFocusTheirMainField() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        try await git(["branch", "topic"], in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        let target = try XCTUnwrap(repo.headTarget), topic = try XCTUnwrap(repo.localBranches.first { $0.name == "topic" })
        for (sheet, expected) in [(RepositoryModel.Sheet.newBranch(target), ""), (.renameBranch(topic), "topic"), (.newTag(target), ""),
                                  (.ignore("*.log"), "*.log"), (.remote(nil), "origin"), (.newWorktree(nil), "")] {
            repo.sheet = sheet
            try await waitUntil(sheet.id) {
                guard let editor = window.attachedSheet?.firstResponder as? NSTextView, editor.isEditable else { return false }
                if case .ignore = sheet { return !editor.isFieldEditor }
                return editor.isFieldEditor
            }
            let editor = try XCTUnwrap(window.attachedSheet?.firstResponder as? NSTextView)
            try await waitUntil(sheet.id) { editor.string == expected }
            if case .renameBranch = sheet { XCTAssertEqual(editor.selectedRange().length, 5, "The old name is selected") }
            if case .ignore = sheet {
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
                editor.insertNewline(nil)
                editor.insertText("*.tmp", replacementRange: editor.selectedRange())
                XCTAssertEqual(editor.string, "*.log\n*.tmp")
                XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent(".gitignore").path))
            }
            repo.sheet = nil
            try await waitUntil { window.attachedSheet == nil }
        }
    }

    func testSheetsConfirmDestructiveActionsAndWaitWhileBusy() async throws {
        var performed = 0, answer = false, asked = 0
        // SheetFrame 是所有操作弹窗的框架，直接验证它。
        func frame(destructive: Bool) -> some View {
            SheetFrame(title: "Reset", subtitle: "", actionTitle: "Reset", actionDisabled: false, isDestructive: destructive,
                       confirmation: { asked += 1; return answer }, action: { performed += 1 }) { Text("x") }
        }
        let destructive = try await self.window(frame(destructive: true), width: 480, height: 160)
        XCTAssertFalse(try answersReturn(destructive), "Return must not run a destructive action")
        try await settle(destructive)
        XCTAssertEqual(asked, 0)
        // 二次确认被拒绝时不执行，弹窗留着；同意后才执行。
        let confirmed = try await self.window(frame(destructive: false), width: 480, height: 160)
        XCTAssertTrue(try answersReturn(confirmed))
        try await waitUntil { asked == 1 }
        try await settle(confirmed)
        XCTAssertEqual(performed, 0)
        answer = true
        XCTAssertTrue(try answersReturn(confirmed))
        try await waitUntil { performed == 1 }
        XCTAssertEqual(asked, 2)

        var fetched = 0
        let plain = SheetFrame(title: "Fetch", subtitle: "", actionTitle: "Fetch", actionDisabled: false, action: { fetched += 1 }) { Text("x") }
        let busy = try await self.window(plain.environment(\.repositoryBusy, true))
        _ = try answersReturn(busy)
        try await settle(busy)
        XCTAssertEqual(fetched, 0, "Input stays in the sheet while the repository is busy")
        let idle = try await self.window(plain)
        XCTAssertTrue(try answersReturn(idle))
        try await waitUntil { fetched == 1 }
    }

    func testResetAndPushSheetsTurnDestructive() async throws {
        let directory = try await repository()
        try await commit("one", in: directory)
        try await git(["remote", "add", "origin", directory.path], in: directory)
        let repo = try await model(directory)
        for mode in ResetMode.allCases {
            let sheet = try await window(ResetSheet(repo: repo, commit: repo.commits[0], mode: mode), width: 520, height: 320)
            XCTAssertEqual(try answersReturn(sheet), mode != .hard, "\(mode)")
        }
        try await waitUntil { !repo.isBusy }
        let push = try await window(PushSheet(repo: repo, force: true), width: 520, height: 360)
        XCTAssertFalse(try answersReturn(push))
    }

    // MARK: - 取消远程操作

    func testCancellingAStuckFetchReleasesTheRepository() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        // 用一个永不返回的 ssh 命令模拟卡住的网络。
        let script = directory.appendingPathComponent(".git/stuck.sh")
        try "#!/bin/sh\necho $$ > '\(directory.path)/.git/stuck.pid'\ntrap '' TERM\nwhile :; do sleep 1; done\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await git(["config", "core.sshCommand", script.path], in: directory)
        try await git(["remote", "add", "origin", "ssh://example.invalid/repo.git"], in: directory)
        let repo = try await model(directory)
        let fetching = Task { await repo.fetch(remote: "origin") }
        let pid = directory.appendingPathComponent(".git/stuck.pid")
        try await waitUntil { (try? String(contentsOf: pid, encoding: .utf8))?.isEmpty == false }
        XCTAssertTrue(repo.canCancelActivity)
        XCTAssertTrue(repo.isBusy)
        repo.cancelActivity()
        XCTAssertFalse(repo.canCancelActivity)
        await fetching.value
        XCTAssertFalse(repo.isBusy)
        XCTAssertNil(repo.failure, "Cancelling is not an error")
        let entry = try XCTUnwrap(repo.activities.first { $0.name == "Fetching origin…" })
        XCTAssertEqual(entry.state, "Cancelled")
        let process = try XCTUnwrap(pid_t(String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntil("The helper process is gone") { kill(process, 0) != 0 }
        // 占用已释放，可以继续操作。
        let created = await repo.perform("Local…") { try await Git.run(["branch", "after"], in: directory) }
        XCTAssertTrue(created)
        XCTAssertFalse(repo.canCancelActivity)
    }

    func testCancellingPullStopsTheTransferButNeverTheCheckout() async throws {
        let remote = try await repository()
        try await commit("base", in: remote)
        let directory = try folder().appendingPathComponent("clone")
        try await git(["clone", "-q", remote.path, directory.path], in: remote)
        for (key, value) in [("user.name", "Twig"), ("user.email", "t@example.invalid"), ("core.hooksPath", "/dev/null")] { try await git(["config", key, value], in: directory) }
        for index in 0..<20 { try write("new \(index)", to: "folder\(index)/file.slow", in: remote) }
        try write("*.slow filter=slow\n", to: ".gitattributes", in: remote)
        try await commit("update", in: remote)
        let tip = try await git(["rev-parse", "HEAD"], in: remote)
        // 检出每个文件都要一会儿，取消恰好落在写入工作区的途中。
        try await git(["config", "filter.slow.smudge", "sleep 0.1; cat"], in: directory)
        let repo = try await model(directory)
        try write("local", to: "notes.txt", in: directory)
        let pulling = Task { await repo.pull(remote: nil, branch: nil, rebase: false) }
        try await waitUntil { FileManager.default.fileExists(atPath: directory.appendingPathComponent("folder3/file.slow").path) }
        repo.cancelActivity()
        await pulling.value
        XCTAssertNil(repo.failure)
        XCTAssertEqual(repo.headSHA, tip, "A pull that is already updating files runs to completion")
        XCTAssertEqual(repo.status.all.map(\.path), ["notes.txt"])
        XCTAssertEqual(repo.activities.first { $0.name == "Pulling…" }?.state, "Completed")

        // 传输阶段卡住时可以取消，工作区保持原样，忽略 SIGTERM 的 ssh 也会被结束。
        let script = directory.appendingPathComponent(".git/stuck.sh"), pid = directory.appendingPathComponent(".git/stuck.pid")
        try "#!/bin/sh\necho $$ > '\(pid.path)'\ntrap '' TERM\nwhile :; do sleep 1; done\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        try await git(["config", "core.sshCommand", script.path], in: directory)
        try await git(["remote", "set-url", "origin", "ssh://example.invalid/repo.git"], in: directory)
        await repo.refresh()
        let stuck = Task { await repo.pull(remote: nil, branch: nil, rebase: false) }
        try await waitUntil { (try? String(contentsOf: pid, encoding: .utf8))?.isEmpty == false }
        repo.cancelActivity()
        await stuck.value
        XCTAssertNil(repo.failure)
        XCTAssertFalse(repo.isBusy)
        XCTAssertEqual(repo.headSHA, tip)
        XCTAssertEqual(repo.activities.first { $0.name == "Pulling…" }?.state, "Cancelled")
        let process = try XCTUnwrap(pid_t(String(contentsOf: pid, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        try await waitUntil { kill(process, 0) != 0 }
    }

    // MARK: - 确认期间状态变化

    func testStashOperationsRejectAShiftedIndex() async throws {
        let directory = try await repository()
        try write("base", to: "a.txt", in: directory)
        try await commit("base", in: directory)
        try write("old", to: "a.txt", in: directory)
        try await git(["stash", "push", "-qm", "old"], in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        let old = try XCTUnwrap(repo.stashes.first)
        let deleting = Task { await repo.deleteStash(old) }
        try await waitUntil { window.attachedSheet != nil }
        // 确认框开着时，终端里又存了一份。
        try write("new", to: "a.txt", in: directory)
        try await git(["stash", "push", "-qm", "new"], in: directory)
        buttons(window.attachedSheet).first { $0.title == "Delete" }?.performClick(nil)
        await deleting.value
        XCTAssertTrue(repo.failure?.message.contains("stash list changed") == true, repo.failure?.message ?? "")
        XCTAssertEqual(repo.stashes.map(\.title), ["new", "old"])
        repo.failure = nil
        await repo.applyStash(old, deleteAfterApplying: true)
        XCTAssertNotNil(repo.failure)
        XCTAssertEqual(repo.stashes.count, 2)
        repo.failure = nil
        await repo.applyStash(try XCTUnwrap(repo.stashes.last), deleteAfterApplying: true)
        XCTAssertNil(repo.failure)
        XCTAssertEqual(repo.stashes.map(\.title), ["new"])
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent("a.txt"), encoding: .utf8), "old")
    }

    func testAbortOnlyAppliesToTheConfirmedOperation() async throws {
        let directory = try await repository()
        try write("base", to: "a.txt", in: directory)
        try await commit("base", in: directory)
        for name in ["one", "two"] {
            try await git(["switch", "-qc", name, "main"], in: directory)
            try write(name, to: "a.txt", in: directory)
            try await commit(name, in: directory)
        }
        try await git(["switch", "-q", "main"], in: directory)
        try write("main", to: "a.txt", in: directory)
        try await commit("main", in: directory)
        try await git(["merge", "one"], in: directory, allowed: [1])
        let repo = try await model(directory)
        let window = try await controller(repo)
        let aborting = Task { await repo.abortOperation() }
        try await waitUntil { window.attachedSheet != nil }
        try await git(["merge", "--abort"], in: directory)
        try await git(["merge", "two"], in: directory, allowed: [1])
        await repo.refresh()
        try XCTUnwrap(buttons(window.attachedSheet).first { $0.title.hasPrefix("Abort") }).performClick(nil)
        await aborting.value
        XCTAssertNotNil(repo.failure)
        XCTAssertTrue(repo.isMerging, "The other merge is left alone")
    }

    func testConfirmationSurvivesTheClosingSheet() async throws {
        let directory = try await repository()
        try await commit("base", in: directory)
        try await git(["switch", "-qc", "topic"], in: directory)
        try await commit("only here", in: directory)
        try await git(["switch", "-q", "main"], in: directory)
        let repo = try await model(directory)
        let window = try await controller(repo)
        let topic = try XCTUnwrap(repo.localBranches.first { $0.name == "topic" })
        repo.sheet = .deleteBranch(topic)
        try await waitUntil { window.attachedSheet != nil }
        // 与弹窗按钮相同的顺序：先关闭弹窗，再执行；git 很快回答“未合并”。
        repo.sheet = nil
        let deleting = Task { await repo.deleteBranch(topic, alsoRemote: false) }
        try await waitUntil { self.buttons(window.attachedSheet).contains { $0.title == "Delete anyway" } }
        try await Task.sleep(for: .milliseconds(600))
        try XCTUnwrap(buttons(window.attachedSheet).first { $0.title == "Delete anyway" }).performClick(nil)
        await deleting.value
        XCTAssertEqual(repo.localBranches.map(\.name), ["main"])
    }

    func testUnreadableCommitShowsAReasonInsteadOfSpinning() async throws {
        let directory = try await repository()
        try write("1", to: "a.txt", in: directory)
        try await commit("first", in: directory)
        try write("2", to: "a.txt", in: directory)
        try await commit("second", in: directory)
        let repo = try await model(directory)
        // 删掉提交的树对象，模拟损坏的仓库。
        let tree = try await git(["rev-parse", "HEAD^{tree}"], in: directory)
        let object = directory.appendingPathComponent(".git/objects/\(tree.prefix(2))/\(tree.dropFirst(2))")
        let backup = try Data(contentsOf: object)
        try FileManager.default.removeItem(at: object)
        repo.section = .commits
        repo.selectedCommitSHA = repo.commits[0].sha
        repo.reloadCommitDetail()
        try await waitUntil { repo.commitDetailFailure?.sha == repo.commits[0].sha }
        XCTAssertFalse(repo.commitDetailFailure?.message.isEmpty ?? true)
        try backup.write(to: object)
        repo.reloadCommitDetail()
        try await waitUntil { repo.commitDetail?.files.first?.path == "a.txt" }
        XCTAssertNil(repo.commitDetailFailure)
    }

    // MARK: - 其他

    func testGitMessagesStayEnglishWithoutTouchingTheEncoding() {
        let chinese = ShellEnvironment.withEnglishMessages(["LANG": "zh_CN.UTF-8", "LC_CTYPE": "zh_CN.UTF-8", "HOME": "/x"])
        XCTAssertEqual(chinese, ["LANG": "zh_CN.UTF-8", "LC_CTYPE": "zh_CN.UTF-8", "HOME": "/x", "LC_MESSAGES": "C"])
        let override = ShellEnvironment.withEnglishMessages(["LANG": "C", "LC_ALL": "de_DE.UTF-8", "LC_TIME": "C"])
        XCTAssertEqual(override, ["LANG": "de_DE.UTF-8", "LC_MESSAGES": "C"])
        XCTAssertEqual(ShellEnvironment.withEnglishMessages([:]), ["LANG": "en_US.UTF-8", "LC_MESSAGES": "C"])
        XCTAssertEqual(ShellEnvironment.shared["LC_MESSAGES"], "C")
        XCTAssertNil(ShellEnvironment.shared["LC_ALL"])
    }

    func testStoppedWatcherAndClosedTabStayQuiet() async throws {
        let directory = try folder()
        var events = 0
        let watcher = DirectoryWatcher(paths: [directory.path]) { _, _ in events += 1 }
        try write("1", to: "a.txt", in: directory)
        try await waitUntil { events > 0 }
        watcher.stop()
        watcher.stop()
        let count = events
        try write("2", to: "b.txt", in: directory)
        try await Task.sleep(for: .milliseconds(900))
        XCTAssertEqual(events, count)
    }

    func testMergePanesToggleOnClickAndCopySourceText() async throws {
        let directory = try await repository()
        try write("head\n\tshared\nbase\ntail\n", to: "a.txt", in: directory)
        try await commit("base", in: directory)
        try await git(["switch", "-qc", "side"], in: directory)
        try write("head\n\tshared\n\ttheirs 1\n\ttheirs 2\ntail\n", to: "a.txt", in: directory)
        try await commit("side", in: directory)
        try await git(["switch", "-q", "main"], in: directory)
        try write("head\n\tshared\n\tours\ntail\n", to: "a.txt", in: directory)
        try await commit("main", in: directory)
        try await git(["merge", "side"], in: directory, allowed: [1])
        let repo = try await model(directory)
        let file = try XCTUnwrap(repo.conflictedFiles.first)
        let window = try await window(MergeToolSheet(repo: repo, file: file), width: 1100, height: 700)
        func pane(_ label: String) -> CodePane? { all(CodePane.self, in: window).first { $0.text.accessibilityLabel() == label } }
        try await waitUntil { pane("Theirs")?.text.rows.count == 5 && pane("Result")?.text.rows.count == 4 }
        let theirs = try XCTUnwrap(pane("Theirs")), result = try XCTUnwrap(pane("Result"))
        theirs.text.selectAll(nil)
        theirs.text.copy(nil)
        XCTAssertEqual(copied, "head\n\tshared\n\ttheirs 1\n\ttheirs 2\ntail")
        result.text.selectAll(nil)
        result.text.copy(nil)
        XCTAssertEqual(copied, "head\n\tshared\ntail", "The unresolved placeholder is not part of the file")
        func click(row: Int) throws {
            let y = theirs.gutter.convert(NSPoint(x: 0, y: CGFloat(row) * 17 + 8), from: theirs.text).y
            theirs.gutter.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: 12, y: y), in: theirs.gutter))
        }
        try click(row: 0)
        try await settle(window)
        XCTAssertEqual(result.text.rows.count, 4, "Ordinary lines do nothing")
        try click(row: 3)
        try await waitUntil { result.text.rows.map(\.text) == ["head", "\tshared", "\ttheirs 1", "\ttheirs 2", "tail"] }
        theirs.text.onClick?(2)
        try await waitUntil { result.text.rows.count == 4 }
    }
}
