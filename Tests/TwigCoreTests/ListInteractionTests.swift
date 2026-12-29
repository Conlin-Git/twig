import AppKit
import SwiftUI
import XCTest
@testable import TwigCore
@testable import Twig

@MainActor
final class ListInteractionTests: OffscreenUITestCase {
    private func controller(_ repo: RepositoryModel) async throws -> (controller: WorkspaceWindowController, window: NSWindow) {
        let controller = WorkspaceWindowController.make()
        controller.workspace.attach(repo)
        let window = try XCTUnwrap(controller.window)
        window.orderBack(nil)
        addTeardownBlock { @MainActor in controller.close() }
        try await settle(window)
        return (controller, window)
    }

    private func click(_ reference: String, in window: NSWindow, count: Int = 1) throws {
        window.contentView?.layoutSubtreeIfNeeded()
        let target = try XCTUnwrap(all(RowClickTarget.Target.self, in: window).first { $0.identifier?.rawValue == reference }, reference)
        target.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: target.bounds.midX, y: target.bounds.midY), in: target, clicks: count))
    }

    // MARK: - 侧边栏

    func testSidebarKeepsKeyboardFocusAndRevealsTheSameRowAgain() async throws {
        let directory = try await repository()
        try write("a", to: "a.txt", in: directory)
        try await commit("first", in: directory)
        try await git(["tag", "v1"], in: directory)
        try await git(["branch", "alpha"], in: directory)
        try await git(["branch", "beta"], in: directory)
        try write("changed", to: "a.txt", in: directory)
        try await git(["stash", "push", "-m", "work"], in: directory)
        try await commit("second", in: directory)
        let repo = try await model(directory)
        let (_, window) = try await controller(repo)

        try click("refs/heads/alpha", in: window)
        let table = try XCTUnwrap(window.firstResponder as? NSTableView, "The sidebar list takes the keyboard after a click")
        try await settle(window)
        XCTAssertEqual(repo.sidebarSelection, "refs/heads/alpha")
        table.keyDown(with: try arrow(NSDownArrowFunctionKey, code: 125, in: window))
        try await waitUntil { repo.sidebarSelection == "refs/heads/beta" }

        // 过滤时临时展开默认收起的 Tags。
        XCTAssertFalse(all(RowClickTarget.Target.self, in: window).contains { $0.identifier?.rawValue == "refs/tags/v1" })
        repo.branchFilter = "v1"
        try await waitUntil { self.all(RowClickTarget.Target.self, in: window).contains { $0.identifier?.rawValue == "refs/tags/v1" } }
        try click("refs/tags/v1", in: window)
        XCTAssertEqual(repo.section, .commits)
        let tagged = repo.selectedCommitSHA
        repo.section = .changes
        try await settle(window)
        XCTAssertEqual(repo.sidebarSelection, "refs/tags/v1")
        try click("refs/tags/v1", in: window)
        XCTAssertEqual(repo.section, .commits)
        XCTAssertEqual(repo.selectedCommitSHA, tagged)
        repo.branchFilter = ""
        try await settle(window)
        let stash = try XCTUnwrap(repo.stashes.first)
        try click("stash:" + stash.sha, in: window)
        XCTAssertEqual(repo.section, .commits)
        XCTAssertEqual(repo.selectedCommitSHA, stash.sha)
        repo.section = .changes
        try await settle(window)
        try click("stash:" + stash.sha, in: window)
        XCTAssertEqual(repo.section, .commits)
        XCTAssertEqual(repo.selectedCommitSHA, stash.sha)
        repo.includeStashHistory = false
        try await waitUntil { repo.commitPositions[stash.sha] == nil }
        try click("stash:" + stash.sha, in: window)
        XCTAssertEqual(repo.section, .stash(stash.sha))
    }

    func testSearchResultsSurviveLeavingTheSearchPage() async throws {
        let directory = try await repository()
        for index in 1...3 { try await commit("needle \(index)", in: directory) }
        try await commit("other", in: directory)
        let repo = try await model(directory)
        let search = repo.commitSearch
        search.query = "needle"
        search.search()
        try await waitUntil { search.results.count == 3 }
        let first = try await window(HistorySearchSidebar(repo: repo, selection: repo.historySelectionSignal, search: search), width: 260)
        let sha = search.results[1].id
        try click("search:" + sha, in: first)
        XCTAssertEqual(repo.selectedCommitSHA, sha)
        repo.section = .changes
        try click("search:" + sha, in: first)
        XCTAssertEqual(repo.section, .commits)
        first.contentView = nil
        XCTAssertEqual(search.results.count, 3)
        let again = try await window(HistorySearchSidebar(repo: repo, selection: repo.historySelectionSignal, search: search), width: 260)
        XCTAssertEqual(all(RowClickTarget.Target.self, in: again).count, 3)
        search.field = .author
        try await waitUntil { !search.loading }
        XCTAssertTrue(search.results.isEmpty)
    }

    func testSearchRefreshesInPlaceWhenReferencesChange() async throws {
        let directory = try await repository()
        for index in 1...60 { try await git(["commit", "-qm", "needle \(index)", "--allow-empty"], in: directory) }
        let repo = try await model(directory)
        let search = repo.commitSearch
        search.isVisible = true
        search.query = "needle"
        search.search()
        try await waitUntil { search.results.count == 50 && search.hasNext }
        search.turnPage(1)
        try await waitUntil { search.results.count == 10 }
        var emptied = false
        let observation = search.$results.dropFirst().sink { if $0.isEmpty { emptied = true } }
        defer { observation.cancel() }
        try await git(["commit", "-qm", "needle 61", "--allow-empty"], in: directory)
        await repo.refresh()
        try await waitUntil("The current page picks up the new commit") { search.results.count == 11 }
        XCTAssertEqual(search.offset, 50, "The page stays where it was")
        XCTAssertFalse(emptied)
        // 搜索页不在显示时先不查，回到搜索页再更新。
        search.isVisible = false
        try await git(["commit", "-qm", "needle 62", "--allow-empty"], in: directory)
        await repo.refresh()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(search.results.count, 11)
        search.isVisible = true
        try await waitUntil { search.results.count == 12 }
        // 提交变少、这一页已不存在时回到第一页。
        try await git(["reset", "-q", "--hard", "HEAD~20"], in: directory)
        await repo.refresh()
        try await waitUntil { search.offset == 0 && search.results.count == 42 }
        XCTAssertFalse(emptied)
        XCTAssertNil(search.error)
    }

    func testDetailWindowLabelsRemoteBranchesOfParents() async throws {
        let directory = try await repository()
        try await commit("first", in: directory)
        try await git(["update-ref", "refs/remotes/origin/main", "HEAD"], in: directory)
        try await git(["remote", "add", "origin", "."], in: directory)
        try await commit("second", in: directory)
        let repo = try await model(directory)
        let detail = RepositoryModel(info: repo.info)
        detail.showOnly(repo.commits[0], remoteRefs: Set(repo.branches.filter(\.isRemote).map(\.fullName)))
        detail.revealCommit(repo.commits[1].sha)
        try await waitUntil { detail.selectedCommit?.subject == "first" }
        XCTAssertEqual(detail.selectedCommit?.refs, [RefLabel(name: "origin/main", kind: .remote)])
    }

    // MARK: - 本地改动列表

    private func changesTable(_ files: [String]) async throws -> (repo: RepositoryModel, window: NSWindow, table: NSTableView) {
        let directory = try await repository()
        for file in files { try write(file, to: file, in: directory) }
        let repo = try await model(directory)
        let view = ChangesView(repo: repo, selection: repo.changeSelectionSignal)
        let window = try await window(view, width: 900, height: 600)
        let table = try XCTUnwrap(all(NSTableView.self, in: window).first { $0.accessibilityLabel() == "Unstaged files" })
        return (repo, window, table)
    }

    func testFolderRowsTakeFocusAndKeys() async throws {
        let (repo, window, table) = try await changesTable(["src/a.txt", "src/deep/b.txt", "top.txt"])
        XCTAssertEqual(table.numberOfRows, 5)
        let coordinator = try XCTUnwrap(table.delegate as? ChangeFileTable.Coordinator)
        window.makeFirstResponder(table)
        table.selectRowIndexes([4], byExtendingSelection: false)
        XCTAssertEqual(repo.selectedChangeIDs, ["U:top.txt"])
        try await waitUntil { repo.changeDiffSource != nil }
        // 选中文件夹不会清掉右侧的 diff。
        table.selectRowIndexes([0], byExtendingSelection: false)
        try await settle(window)
        XCTAssertEqual(table.selectedRowIndexes, [0])
        XCTAssertEqual(repo.selectedChangeIDs, ["U:top.txt"])
        table.keyDown(with: try arrow(NSLeftArrowFunctionKey, code: 123, in: window))
        try await waitUntil { table.numberOfRows == 2 }
        XCTAssertEqual(table.selectedRowIndexes, [0])
        table.keyDown(with: try key("\r", code: 36, in: window))
        try await waitUntil { table.numberOfRows == 5 }
        table.keyDown(with: try arrow(NSRightArrowFunctionKey, code: 124, in: window))
        XCTAssertEqual(table.selectedRow, 1)
        table.selectRowIndexes([2], byExtendingSelection: false)
        table.keyDown(with: try arrow(NSLeftArrowFunctionKey, code: 123, in: window))
        XCTAssertEqual(table.selectedRow, 1)
        // ⌘C 与右键菜单。
        XCTAssertTrue(NSApp.sendAction(#selector(NSText.copy(_:)), to: table, from: nil))
        XCTAssertEqual(copied, "src/deep")
        let menu = try XCTUnwrap(coordinator.menu(for: [0]))
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title), ["Stage Folder", "Discard Changes…", "Show in Finder", "Copy Full Path", "Copy Path"])
        (menu.item(withTitle: "Stage Folder") as? MenuAction)?.run()
        try await waitUntil { repo.status.staged.count == 2 && !repo.isBusy }
        XCTAssertEqual(Set(repo.status.staged.map(\.path)), ["src/a.txt", "src/deep/b.txt"])
        // 单击文件夹：表格获得焦点并展开 / 收起。
        let staged = try XCTUnwrap(all(NSTableView.self, in: window).first { $0.accessibilityLabel() == "Staged files" })
        try await waitUntil { staged.numberOfRows == 4 }
        window.makeFirstResponder(nil)
        staged.mouseDown(with: try mouse(.leftMouseDown, at: NSPoint(x: 60, y: staged.rect(ofRow: 0).midY), in: staged))
        XCTAssertTrue(window.firstResponder === staged)
        try await waitUntil { staged.numberOfRows == 1 }
    }

    func testFilteringNeverBlanksTheListAndIgnoresCollapsedFolders() async throws {
        let directory = try await repository()
        for file in ["src/common.txt", "src/note.md", "docs/common.md"] { try write(file, to: file, in: directory) }
        let repo = try await model(directory)
        repo.collapsedFolders = ["U|src", "U|docs"]
        func pane(_ filter: String, flat: Bool = false) -> FileListPane {
            FileListPane(repo: repo, selection: repo.changeSelectionSignal, staged: false, pathFilter: filter, flatPaths: flat)
        }
        let host = NSHostingView(rootView: pane(""))
        let window = try await window(EmptyView(), width: 400, height: 300)
        window.contentView = host
        try await settle(window)
        let table = try XCTUnwrap(all(NSTableView.self, in: window).first)
        XCTAssertEqual(table.numberOfRows, 2)
        var smallest = Int.max
        let sampler = Task { while !Task.isCancelled { smallest = min(smallest, table.numberOfRows); await Task.yield() } }
        host.rootView = pane("common")
        try await waitUntil { table.numberOfRows == 4 }
        host.rootView = pane("common", flat: true)
        try await waitUntil { table.numberOfRows == 2 }
        host.rootView = pane("note", flat: true)
        try await waitUntil { table.numberOfRows == 1 }
        host.rootView = pane("")
        try await waitUntil { table.numberOfRows == 2 }
        sampler.cancel()
        XCTAssertGreaterThanOrEqual(smallest, 1, "The list must not go through an empty state")
        XCTAssertEqual(repo.collapsedFolders, ["U|src", "U|docs"])
    }

    // MARK: - 提交列表

    func testCommitListKeyboard() async throws {
        let directory = try await repository()
        for index in 1...60 { try await git(["commit", "-qm", "commit \(index)", "--allow-empty"], in: directory) }
        try await git(["switch", "-qc", "side"], in: directory)
        try await git(["commit", "-qm", "side", "--allow-empty"], in: directory)
        try await git(["switch", "-q", "main"], in: directory)
        try await git(["merge", "-q", "--no-ff", "side", "-m", "merge"], in: directory)
        let repo = try await model(directory)
        repo.section = .commits
        XCTAssertEqual(repo.commits.count, 62)
        let window = try await window(CommitListView(repo: repo, selection: repo.historySelectionSignal), width: 900, height: 400)
        let scroll = try XCTUnwrap(all(NSScrollView.self, in: window).first)
        // SwiftUI 的焦点需要点一下列表。
        let point = NSPoint(x: 500, y: 11)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouse(type, at: point, in: try XCTUnwrap(scroll.documentView)))
        }
        try await settle(window)
        func press(_ value: Int, _ code: UInt16) async throws {
            window.sendEvent(try arrow(value, code: code, in: window))
            try await settle(window, 30)
        }
        repo.selectedCommitSHA = nil
        try await press(NSDownArrowFunctionKey, 125)
        XCTAssertEqual(repo.selectedCommitSHA, repo.commits[0].sha)
        let top = scroll.contentView.bounds.minY
        for _ in 0..<5 { try await press(NSDownArrowFunctionKey, 125) }
        XCTAssertEqual(repo.selectedCommitSHA, repo.commits[5].sha)
        XCTAssertEqual(scroll.contentView.bounds.minY, top, "Visible rows do not scroll the list")
        try await press(NSEndFunctionKey, 119)
        XCTAssertEqual(repo.selectedCommitSHA, repo.commits.last?.sha)
        try await settle(window)
        XCTAssertGreaterThan(scroll.contentView.bounds.minY, top)
        try await press(NSHomeFunctionKey, 115)
        XCTAssertEqual(repo.selectedCommitSHA, repo.commits[0].sha)
        let merge = repo.commits[0]
        XCTAssertEqual(merge.parents.count, 2)
        try await press(NSLeftArrowFunctionKey, 123)
        try await waitUntil { repo.isCollapsed(merge) && repo.commits.count == 61 }
        XCTAssertEqual(repo.selectedCommitSHA, merge.sha)
        try await press(NSRightArrowFunctionKey, 124)
        try await waitUntil { !repo.isCollapsed(merge) && repo.commits.count == 62 }
    }

    func testChangedFilesSkipFoldersAndKeepTheFilterAcrossCommits() async throws {
        let directory = try await repository()
        for file in ["one/a.txt", "one/b.txt", "two/c.txt"] { try write("1", to: file, in: directory) }
        try await commit("first", in: directory)
        for file in ["one/a.txt", "two/c.txt"] { try write("2", to: file, in: directory) }
        try await commit("second", in: directory)
        let repo = try await model(directory)
        repo.isActive = true
        repo.section = .commits
        repo.selectedCommitSHA = repo.commits[1].sha
        try await waitUntil { repo.commitDetail?.files.count == 3 }
        let view = CommitDetailView(repo: repo, selection: repo.historySelectionSignal, detail: repo.commitDetailSignal)
        let window = try await window(view, width: 900, height: 400)
        func table() -> NSTableView? { all(NSTableView.self, in: window).first }
        try await waitUntil { table()?.numberOfRows == 5 }
        let list = try XCTUnwrap(table())
        window.makeFirstResponder(list)
        XCTAssertEqual(repo.selectedCommitFileID, "S:one/a.txt")
        for expected in ["S:one/b.txt", "S:two/c.txt"] {
            list.keyDown(with: try arrow(NSDownArrowFunctionKey, code: 125, in: window))
            try await waitUntil(expected) { repo.selectedCommitFileID == expected }
        }
        XCTAssertNotNil(window)
        repo.shutdown()
    }

    func testDetailWindowLoadsOnlyItsCommit() async throws {
        let directory = try await repository()
        try write("1", to: "a.txt", in: directory)
        try await commit("first", in: directory)
        try write("2", to: "a.txt", in: directory)
        try await commit("second", in: directory)
        let repo = try await model(directory)
        let detail = RepositoryModel(info: repo.info), log = GitActivityLog()
        try await GitActivityLog.$current.withValue(log) {
            detail.showOnly(repo.commits[0])
            try await waitUntil { detail.commitDetail?.files.first?.path == "a.txt" }
            XCTAssertEqual(log.text, "$ git show")
            detail.revealCommit(repo.commits[1].sha)
            try await waitUntil { detail.commitDetail?.commit.subject == "first" }
        }
        XCTAssertEqual(log.text, "$ git show\n\n$ git log\n\n$ git show")
        XCTAssertFalse(detail.loaded)
        XCTAssertTrue(detail.branches.isEmpty)
    }
}
