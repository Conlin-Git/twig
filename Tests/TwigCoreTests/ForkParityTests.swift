import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class ForkParityTests: OffscreenUITestCase {
    func testFileHistoryWindowsFollowMovedTabAndCloseWithIt() async throws {
        let dir = try await repository()
        try write("base\n", to: "two words.md", in: dir)
        try await commit("first", in: dir)
        let initial = try await git(["rev-parse", "HEAD"], in: dir)
        try write("base\nanother\n", to: "two words.md", in: dir)
        try await commit("second", in: dir)
        let repo = try await model(dir)
        let head = try XCTUnwrap(repo.headSHA)
        let a = WorkspaceWindowController.make(), b = WorkspaceWindowController.make()
        defer { a.close(); b.close() }
        a.workspace.attach(repo)
        let history = FileHistoryWindow.show(repo, path: "two words.md", revision: head, blame: false)
        let blame = FileHistoryWindow.show(repo, path: "two words.md", revision: head, blame: true)
        let window = try XCTUnwrap(history.window)
        try await settle(window)
        XCTAssertNotNil(blame.window)
        XCTAssertTrue(window.styleMask.contains(.resizable))
        XCTAssertTrue(window.isVisible)
        XCTAssertNil(a.window?.attachedSheet)
        XCTAssertNil(repo.sheet)
        XCTAssertEqual(repo.selectedCommitSHA, head)
        b.workspace.attach(try XCTUnwrap(a.workspace.detach(repo.id)))
        let second = try await repository()
        try await commit("other", in: second)
        b.workspace.attach(try await model(second))
        XCTAssertFalse(b.selected === repo)
        blame.reveal(initial)
        XCTAssertTrue(b.selected === repo)
        XCTAssertEqual(repo.selectedCommitSHA, initial)
        XCTAssertTrue(window.isVisible)
        b.workspace.close(repo.id)
        XCTAssertFalse(window.isVisible)
        XCTAssertFalse(blame.window?.isVisible == true)
    }

    func testIgnorePreviewAndMultilineAppend() async throws {
        let dir = try await repository()
        let file = dir.appendingPathComponent(".gitignore")
        try write("existing\r\n", to: ".gitignore", in: dir)
        let rules = IgnoreRule.patterns("*.tmp\r\n!keep.tmp\n/Build/\n")
        XCTAssertEqual(rules, ["*.tmp", "!keep.tmp", "/Build/"])
        let paths = ["keep.tmp", "one.tmp", "Build/测试.txt", "a/sp ace.tmp", "a/b.md"]
        for path in paths { try write("data", to: path, in: dir) }
        let matches = try await IgnoreRule.preview(rules, untracked: paths)
        XCTAssertEqual(matches, ["one.tmp", "Build/测试.txt", "a/sp ace.tmp"])
        XCTAssertEqual(try Data(contentsOf: file), Data("existing\r\n".utf8))
        XCTAssertThrowsError(try IgnoreRule.append("file\n*.md", toFile: file))
        try IgnoreRule.appendPatterns(rules, toFile: file)
        try IgnoreRule.appendPatterns(rules, toFile: file)
        XCTAssertEqual(try Data(contentsOf: file), Data("existing\r\n*.tmp\r\n!keep.tmp\r\n/Build/\r\n".utf8))
        let ignored = try await git(["check-ignore", "--"] + paths, in: dir)
        XCTAssertEqual(ignored.components(separatedBy: "\n"), matches)
    }

    func testSingleIgnoreRuleCanOverrideAnEarlierException() async throws {
        let dir = try await repository()
        let file = dir.appendingPathComponent(".gitignore")
        try write("*.tmp\n!keep.tmp\n", to: ".gitignore", in: dir)
        try write("data", to: "keep.tmp", in: dir)
        let matches = try await IgnoreRule.preview(["*.tmp"], untracked: ["keep.tmp"])
        XCTAssertEqual(matches, ["keep.tmp"])
        try IgnoreRule.appendPatterns(["*.tmp"], toFile: file)
        try IgnoreRule.appendPatterns(["*.tmp"], toFile: file)
        let ignored = try await git(["check-ignore", "--", "keep.tmp"], in: dir, allowed: [0, 1])
        XCTAssertEqual(ignored, "keep.tmp")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "*.tmp\n!keep.tmp\n*.tmp\n")
    }

    func testFilteredStageCannotRecurseIntoReplacementDirectory() async throws {
        let dir = try await repository()
        try write("original", to: "config", in: dir)
        try await commit("base", in: dir)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("config"))
        try write("private", to: "config/private.txt", in: dir)
        try write("visible", to: "config/public.txt", in: dir)
        let repo = try await model(dir)
        let tracked = WorkingFileDisplay(version: 1, filter: "", flat: false, hideUntracked: true)
        await repo.stage(tracked.matching(repo.status.unstaged))
        XCTAssertNil(repo.failure)
        XCTAssertEqual(repo.status.staged.map(\.path), ["config"])
        XCTAssertEqual(Set(repo.status.unstaged.map(\.path)), ["config/private.txt", "config/public.txt"])
        await repo.unstageAll()
        await repo.stage(repo.status.unstaged.filter { $0.path != "config/private.txt" })
        XCTAssertNil(repo.failure)
        XCTAssertEqual(Set(repo.status.staged.map(\.path)), ["config", "config/public.txt"])
        XCTAssertEqual(repo.status.unstaged.map(\.path), ["config/private.txt"])
        // 恢复旧文件必须先移除同名目录里的暂存项，不能静默撤回未选中文件。
        await repo.unstage(repo.status.staged.filter { $0.path == "config" })
        XCTAssertNotNil(repo.failure)
        XCTAssertEqual(Set(repo.status.staged.map(\.path)), ["config", "config/public.txt"])
    }

    func testReplacingDirectoryWithFileRequiresSelectingAffectedDeletions() async throws {
        let dir = try await repository()
        try write("a", to: "folder/a", in: dir)
        try write("b", to: "folder/b", in: dir)
        try await commit("base", in: dir)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("folder"))
        try write("replacement", to: "folder", in: dir)
        let repo = try await model(dir)
        await repo.stage(repo.status.unstaged.filter { $0.path == "folder" })
        XCTAssertNotNil(repo.failure)
        XCTAssertTrue(repo.status.staged.isEmpty)
        repo.failure = nil
        await repo.stage(repo.status.unstaged)
        XCTAssertNil(repo.failure)
        XCTAssertEqual(Set(repo.status.staged.map(\.path)), ["folder", "folder/a", "folder/b"])
        await repo.unstageAll()
        XCTAssertNil(repo.failure)
        XCTAssertTrue(repo.status.staged.isEmpty)
        XCTAssertEqual(Set(repo.status.unstaged.map(\.path)), ["folder", "folder/a", "folder/b"])
    }

    func testQuickStashLeavesUntrackedFilesAndUpdatesHistory() async throws {
        let dir = try await repository()
        try write("base", to: "file", in: dir)
        try await commit("base", in: dir)
        try write("new", to: "new", in: dir)
        let repo = try await model(dir)
        XCTAssertFalse(repo.canQuickStash)
        try write("revision", to: "file", in: dir)
        await repo.refresh()
        XCTAssertTrue(repo.canQuickStash)
        let controller = WorkspaceWindowController.make()
        defer { controller.close() }
        controller.workspace.attach(repo)
        controller.quickStash(nil)
        try await waitUntil { !repo.isBusy && repo.stashes.count == 1 }
        XCTAssertEqual(repo.status.unstaged.map(\.path), ["new"])
        XCTAssertEqual(repo.commits.count, 2)
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("file"), encoding: .utf8), "base")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("new"), encoding: .utf8), "new")
    }

    func testViewMenuShortcutsFollowActiveRepository() async throws {
        let dir = try await repository()
        try write("one", to: "file", in: dir)
        try await commit("first", in: dir)
        let initial = try await git(["rev-parse", "HEAD"], in: dir)
        try write("two", to: "file", in: dir)
        try await commit("second", in: dir)
        let repo = try await model(dir)
        let controller = WorkspaceWindowController.make()
        defer { controller.close() }
        let menu = MainMenu.make()
        let view = try XCTUnwrap(menu.item(withTitle: "View")?.submenu)
        let details = try XCTUnwrap(view.item(withTitle: "Commit Details")?.submenu)
        let head = try XCTUnwrap(view.item(withTitle: "Show HEAD"))
        XCTAssertFalse(controller.validateMenuItem(head))
        controller.workspace.attach(repo)
        func click(_ menu: NSMenu, _ title: String) throws {
            let item = try XCTUnwrap(menu.item(withTitle: title))
            XCTAssertTrue(controller.validateMenuItem(item), title)
            XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: controller, from: item))
        }
        XCTAssertEqual(menu.item(withTitle: "File")?.submenu?.item(withTitle: "Quick Launch…")?.keyEquivalentModifierMask, [.command])
        XCTAssertEqual(head.keyEquivalent, "0")
        repo.selectHistoryRow(initial)
        try click(view, "Show HEAD")
        XCTAssertEqual(repo.section, .commits)
        XCTAssertEqual(repo.selectedCommitSHA, repo.headSHA)
        try click(details, "Hide Commit Details")
        XCTAssertTrue(repo.detailsCollapsed)
        for (offset, mode) in [RepositoryModel.DetailMode.commit, .changes, .tree].enumerated() {
            let title = ["Summary", "Changes", "File Tree"][offset]
            let item = try XCTUnwrap(details.item(withTitle: title))
            XCTAssertEqual(item.keyEquivalent, "\(offset + 1)")
            XCTAssertEqual(item.keyEquivalentModifierMask, [.option, .command])
            try click(details, title)
            XCTAssertFalse(repo.detailsCollapsed)
            try await waitUntil { repo.commitDetail?.mode == mode }
            XCTAssertTrue(controller.validateMenuItem(item))
            XCTAssertEqual(item.state, .on)
            if mode == .commit {
                XCTAssertEqual(repo.commitDetail?.files.map(\.path), ["file"])
                XCTAssertEqual(repo.commitDetail?.committerEmail, "t@example.invalid")
                XCTAssertNotNil(repo.commitDetail?.committedAt)
            }
        }
        try click(view, "Filter Current Branch")
        XCTAssertEqual(repo.filteredRefs, ["HEAD"])
        XCTAssertFalse(controller.validateMenuItem(try XCTUnwrap(view.item(withTitle: "Show Lost Commits (Reflog)"))))
        try click(view, "Filter Current Branch")
        XCTAssertTrue(repo.filteredRefs.isEmpty)
        try click(view, "Hide Tags")
        XCTAssertFalse(repo.showTagBadges)
        let maintenance = try XCTUnwrap(menu.item(withTitle: "Repository")?.submenu)
        try click(maintenance, "Commit")
        XCTAssertEqual(repo.section, .changes)
        XCTAssertTrue(repo.focusCommitSubject)
        XCTAssertEqual(repo.commits.count, 2)
        try click(maintenance, "Add .gitignore…")
        guard case .ignore("") = repo.sheet else { return XCTFail("Expected pattern editor") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(".gitignore").path))
    }

    func testStashesShowOneNodeEachWithoutHidingRealReferences() async throws {
        let dir = try await repository()
        try write("base", to: "file", in: dir)
        try await commit("base", in: dir)
        for title in ["first", "second"] {
            try write(title, to: "file", in: dir)
            try write("same index", to: "res/翻译.strings", in: dir)
            try await git(["add", "res/翻译.strings"], in: dir)
            try write(title, to: "other", in: dir)
            try await git(["stash", "push", "-u", "-m", title], in: dir)
        }
        let repo = try await model(dir)
        let head = try XCTUnwrap(repo.headSHA)
        XCTAssertEqual(repo.selectedCommitSHA, head)
        XCTAssertEqual(repo.stashes.count, 2)
        XCTAssertEqual(Set(repo.commits.map(\.sha)), Set(repo.stashes.map(\.sha) + [head]))
        XCTAssertEqual(repo.graph.map(\.sha), repo.commits.map(\.sha))
        let stash = try XCTUnwrap(repo.stashes.first)
        XCTAssertEqual(repo.graph.first { $0.sha == stash.sha }?.parents, [head])
        let index = try await git(["rev-parse", "stash@{0}^2"], in: dir)
        try await git(["branch", "retained", index], in: dir)
        await repo.refresh()
        XCTAssertNotNil(repo.commitPositions[index])
        XCTAssertEqual(repo.graph.first { $0.sha == stash.sha }?.parents, [head])
        repo.selectedCommitFileID = nil
        repo.revealCommit(stash.sha)
        try await waitUntil { repo.commitDetail?.commit.sha == stash.sha }
        XCTAssertEqual(repo.commitDetail?.files.map(\.path), ["file", "res/翻译.strings"])
        XCTAssertEqual(repo.selectedCommitFileID, "S:res/翻译.strings")
        HistoryCommand.hideStashes.perform(in: repo)
        try await waitUntil { repo.commits.count == 2 }
        XCTAssertEqual(repo.selectedCommitSHA, head)
        XCTAssertNotNil(repo.commitPositions[index])
    }

    func testHiddenUntrackedFilesAreExcludedFromFolderAndBulkTransfers() async throws {
        let dir = try await repository()
        try write("base", to: "src/one.txt", in: dir)
        try write("base", to: "src/two.md", in: dir)
        try await commit("base", in: dir)
        for file in ["src/one.txt", "src/two.md", "src/三.txt"] { try write("edit", to: file, in: dir) }
        let repo = try await model(dir)
        let display = WorkingFileDisplay(version: 1, filter: ".txt", flat: false, hideUntracked: true)
        XCTAssertEqual(display.matching(repo.status.unstaged).map(\.path), ["src/one.txt"])
        let pane = FileListPane(repo: repo, selection: repo.changeSelectionSignal, staged: false,
                                pathFilter: ".txt", flatPaths: false, hideUntracked: true)
        let host = try await window(pane)
        let table = try XCTUnwrap(all(NSTableView.self, in: host).first)
        try await waitUntil { table.numberOfRows == 2 }
        let coordinator = try XCTUnwrap(table.delegate as? ChangeFileTable.Coordinator)
        let fileMenu = try XCTUnwrap(coordinator.menu(for: [1]))
        XCTAssertNil(fileMenu.item(withTitle: "Stage All"))
        try XCTUnwrap(fileMenu.item(withTitle: "Stage Matches") as? MenuAction).run()
        try await waitUntil { repo.status.staged.count == 1 && !repo.isBusy }
        XCTAssertEqual(repo.status.staged.map(\.path), ["src/one.txt"])
        await repo.unstageAll()
        try await waitUntil { table.isEnabled && table.numberOfRows == 2 }
        let menu = try XCTUnwrap(coordinator.menu(for: [0]))
        try XCTUnwrap(menu.item(withTitle: "Stage Folder") as? MenuAction).run()
        try await waitUntil { repo.status.staged.count == 1 && !repo.isBusy }
        XCTAssertEqual(repo.status.staged.map(\.path), ["src/one.txt"])
        XCTAssertEqual(Set(repo.status.unstaged.map(\.path)), ["src/two.md", "src/三.txt"])
        XCTAssertEqual(CommitComposer.title(staged: 1, amend: false), "Commit 1 File")
        XCTAssertEqual(CommitComposer.title(staged: 3, amend: false), "Commit 3 Files")
        XCTAssertEqual(CommitComposer.title(staged: 3, amend: true), "Amend")
    }
}
