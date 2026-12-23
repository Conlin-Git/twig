import AppKit
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class WorkspaceSwitcherTests: XCTestCase {
    private func click(_ title: String, in switcher: WorkspaceSwitcher) throws {
        switcher.menuNeedsUpdate(switcher.menu)
        let item = try XCTUnwrap(switcher.menu.item(withTitle: title))
        XCTAssertTrue(item.isEnabled)
        XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
    }

    private func waitFor(_ predicate: () -> Bool) async throws {
        for _ in 0..<100 where !predicate() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate())
    }

    func testProgressiveNineRepositoryOpenPreservesOrderSelectionAndReuse() async throws {
        _ = NSApplication.shared
        let quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        defer { AppDelegate.shared.quiet = quiet }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var infos = [RepositoryInfo]()
        for index in 0..<9 {
            let dir = root.appendingPathComponent("repo-\(index)")
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await Git.run(["init", "-q"], in: dir)
            infos.append(try await RepositoryInfo.resolve(dir.path))
        }
        let opening = WorkspaceOpening(placement: .newWindow, target: nil)
        opening.receive(infos[6], at: 6)
        let window = try XCTUnwrap(WorkspaceWindowController.containing([infos[6].root]))
        defer { window.window?.close() }
        XCTAssertEqual(window.workspace.repositories.count, 1)
        for i in [8, 1, 0, 4, 3, 5, 2, 7] { opening.receive(infos[i], at: i) }
        opening.receive(infos[3], at: 9)
        opening.finish()
        XCTAssertEqual(window.workspace.repositories.map(\.directory), infos.map(\.root))
        XCTAssertEqual(window.workspace.selected?.directory, infos[0].root)
        let count = WorkspaceWindowController.all.count
        let repeated = WorkspaceOpening(placement: .newWindow, target: nil)
        for i in infos.indices.reversed() { repeated.receive(infos[i], at: i) }
        window.workspace.select(window.workspace.repositories[4].id)
        repeated.finish()
        XCTAssertEqual(window.workspace.selected?.directory, infos[4].root)
        XCTAssertEqual(WorkspaceWindowController.all.count, count)
    }

    func testWorkspaceSnapshotsAcrossWindowsAndEmptyTabLists() async throws {
        _ = NSApplication.shared
        let suite = "twig-workspaces-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let catalog = WorkspaceCatalog(defaults: defaults)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { defaults.removePersistentDomain(forName: suite); try? FileManager.default.removeItem(at: root) }

        var infos: [RepositoryInfo] = []
        for name in ["first", "second"] {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            _ = try await Git.run(["init", "-q"], in: dir)
            infos.append(try await RepositoryInfo.resolve(dir.path))
        }
        let home = catalog.entries[0].id
        catalog.save(home, paths: [infos[0].root.path], selected: infos[0].root.path)
        let model = WorkspaceModel()
        let main = WorkspaceSwitcher(.init("main"), window: nil, model: model, catalog: catalog)
        defer { main.finish() }
        try click("Home", in: main)
        try await waitFor { model.selected?.directory == infos[0].root }

        let otherModel = WorkspaceModel()
        let other = WorkspaceSwitcher(.init("other"), window: nil, model: otherModel, catalog: catalog)
        otherModel.add([infos[1]])
        try click("Work", in: other)
        try await waitFor { other.label == "Work" }
        try click("Home", in: other)
        try await waitFor { otherModel.selected?.directory == infos[1].root }
        other.finish()
        XCTAssertEqual(catalog.entries[0].paths, [infos[0].root.path])

        model.close(try XCTUnwrap(model.selectedID))
        try click("Work", in: main)
        try await waitFor { main.label == "Work" }
        try click("Home", in: main)
        try await waitFor { main.label == "Home" }
        XCTAssertNil(model.selected)
        XCTAssertEqual(WorkspaceCatalog(defaults: defaults).entries[0].paths, [])
    }

    private func fixture(_ names: [String]) async throws -> (catalog: WorkspaceCatalog, infos: [RepositoryInfo], root: URL) {
        _ = NSApplication.shared
        let quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        let suite = "twig-workspaces-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        addTeardownBlock { @MainActor in
            AppDelegate.shared.quiet = quiet
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: root)
        }
        var infos: [RepositoryInfo] = []
        for name in names {
            let dir = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try await Git.run(["init", "-q"], in: dir)
            infos.append(try await RepositoryInfo.resolve(dir.path))
        }
        return (WorkspaceCatalog(defaults: defaults), infos, root)
    }

    func testOpeningOneRepositoryOnColdStartKeepsTheSavedTabs() async throws {
        let (catalog, infos, _) = try await fixture(["a", "b", "c"])
        let home = catalog.entries[0].id, saved = [infos[0].root.path, infos[1].root.path]
        catalog.save(home, paths: saved, selected: saved[1])
        let model = WorkspaceModel()
        let switcher = WorkspaceSwitcher(.init("cold"), window: nil, model: model, catalog: catalog)
        model.add([infos[2]])
        model.close(try XCTUnwrap(model.selectedID))
        model.add([infos[2]])
        XCTAssertEqual(catalog.entries[0].paths, saved)
        switcher.menuNeedsUpdate(switcher.menu)
        XCTAssertEqual(switcher.menu.item(withTitle: "Home")?.state, .off, "Temporary tabs are not the Home workspace")
        // 主动选择 Home 后载入原来的标签，此后正常保存。
        try click("Home", in: switcher)
        try await waitFor { model.repositories.map(\.directory.path) == saved }
        XCTAssertEqual(model.selected?.directory.path, saved[1])
        model.add([infos[2]])
        XCTAssertEqual(catalog.entries[0].paths, saved + [infos[2].root.path])
        switcher.finish()
    }

    func testDefaultWorkspaceIsRestoredOnce() async throws {
        let (catalog, infos, _) = try await fixture(["a", "b"])
        let saved = infos.map(\.root.path)
        catalog.save(catalog.entries[0].id, paths: saved, selected: saved[1])
        let model = WorkspaceModel()
        let switcher = WorkspaceSwitcher(.init("restore"), window: nil, model: model, catalog: catalog)
        XCTAssertTrue(switcher.restoreDefault())
        try await waitFor { model.repositories.count == 2 }
        XCTAssertEqual(model.selected?.directory.path, saved[1])
        XCTAssertFalse(switcher.restoreDefault())
        // 第二个窗口不会再恢复一份。
        let other = WorkspaceSwitcher(.init("second"), window: nil, model: WorkspaceModel(), catalog: catalog)
        XCTAssertFalse(other.restoreDefault())
        other.finish()
        switcher.finish()
        XCTAssertEqual(catalog.entries[0].paths, saved)
    }

    func testMissingFoldersAreSkippedWhileTheRestOpens() async throws {
        let (catalog, infos, root) = try await fixture(["a", "b"])
        let gone = root.appendingPathComponent("gone").path, offline = "/Volumes/Twig Missing \(UUID().uuidString)/repo"
        catalog.save(catalog.entries[0].id, paths: [gone, infos[0].root.path, offline, infos[1].root.path], selected: gone)
        let model = WorkspaceModel()
        let switcher = WorkspaceSwitcher(.init("missing"), window: nil, model: model, catalog: catalog)
        try click("Home", in: switcher)
        try await waitFor { model.repositories.count == 2 }
        XCTAssertEqual(model.repositories.map(\.directory), infos.map(\.root))
        XCTAssertNotNil(model.selected)
        // 删掉的目录不再保留；未挂载磁盘上的路径留着，下次挂载后还能打开。
        XCTAssertEqual(catalog.entries[0].paths, infos.map(\.root.path) + [offline])
        switcher.finish()
    }

    func testRepositoriesThatOnlyFailRightNowStayInTheWorkspace() async throws {
        let (catalog, infos, root) = try await fixture(["a", "b"])
        // git 对这些目录都会失败：.git 暂时不可读，等同于 git 不可用或没有访问权限。
        let saved = infos.map(\.root.path), hidden = root.appendingPathComponent("hidden.git")
        for path in saved { try FileManager.default.moveItem(atPath: path + "/.git", toPath: hidden.path + (path as NSString).lastPathComponent) }
        catalog.save(catalog.entries[0].id, paths: saved, selected: saved[0])
        let model = WorkspaceModel()
        let switcher = WorkspaceSwitcher(.init("broken"), window: nil, model: model, catalog: catalog)
        XCTAssertTrue(switcher.restoreDefault())
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(model.repositories.isEmpty)
        XCTAssertEqual(catalog.entries[0].paths, saved, "A temporary failure must not erase the workspace")
        // 恢复正常后手动打开，再关闭：按普通标签处理，不重复也不残留。
        for path in saved { try FileManager.default.moveItem(atPath: hidden.path + (path as NSString).lastPathComponent, toPath: path + "/.git") }
        model.add([infos[0]])
        XCTAssertEqual(catalog.entries[0].paths, saved)
        model.close(try XCTUnwrap(model.selectedID))
        XCTAssertEqual(catalog.entries[0].paths, [saved[1]])
        switcher.finish()

        XCTAssertTrue(WorkspaceSwitcher.wasDeleted(root.appendingPathComponent("no/such/repo").path))
        XCTAssertFalse(WorkspaceSwitcher.wasDeleted(saved[0]))
        XCTAssertFalse(WorkspaceSwitcher.wasDeleted("/Volumes/Twig-\(UUID().uuidString)/work/repo"))
        let mount = root.appendingPathComponent("mount")
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        XCTAssertFalse(WorkspaceSwitcher.wasDeleted(mount.appendingPathComponent("repo").path), "An empty folder can be an unmounted volume")
    }

    func testRepositoriesOpenedDuringRestoreAreMerged() async throws {
        let (catalog, infos, _) = try await fixture(["a", "b", "c"])
        let saved = infos[0...1].map(\.root.path)
        catalog.save(catalog.entries[0].id, paths: saved, selected: saved[0])
        let model = WorkspaceModel()
        let switcher = WorkspaceSwitcher(.init("merge"), window: nil, model: model, catalog: catalog)
        XCTAssertTrue(switcher.restoreDefault())
        model.add([infos[2], infos[1]])
        try await waitFor { model.repositories.count == 3 }
        XCTAssertEqual(model.repositories.map(\.info.name), ["a", "b", "c"])
        XCTAssertEqual(model.selected?.info.name, "c", "The tab the user just opened stays selected")
        try await waitFor { catalog.entries[0].paths == saved + [infos[2].root.path] }
        model.close(try XCTUnwrap(model.selectedID))
        XCTAssertEqual(catalog.entries[0].paths, saved)
        switcher.finish()
    }

    func testMovingEveryTabMovesTheWorkspaceToThatWindow() async throws {
        let (catalog, infos, _) = try await fixture(["a", "b", "c"])
        func open(_ name: String) -> (WorkspaceModel, WorkspaceSwitcher) {
            let model = WorkspaceModel()
            return (model, WorkspaceSwitcher(.init(name), window: nil, model: model, catalog: catalog))
        }
        let (ownerModel, owner) = open("owner")
        ownerModel.add([infos[0]])
        XCTAssertEqual(catalog.entries[0].paths, [infos[0].root.path])
        let (unrelatedModel, unrelated) = open("unrelated"), (targetModel, target) = open("target")
        unrelatedModel.add([infos[1]])
        targetModel.add([infos[2]])
        // 还有标签时不移交。
        owner.handOffWriting(to: target)
        XCTAssertEqual(catalog.entries[0].paths, [infos[0].root.path])
        targetModel.attach(try XCTUnwrap(ownerModel.detach(try XCTUnwrap(ownerModel.selectedID))))
        owner.handOffWriting(to: target)
        owner.finish()
        XCTAssertEqual(catalog.entries[0].paths, [infos[2].root.path, infos[0].root.path])
        unrelatedModel.close(try XCTUnwrap(unrelatedModel.selectedID))
        XCTAssertEqual(catalog.entries[0].paths, [infos[2].root.path, infos[0].root.path], "An unrelated window never takes over")
        unrelated.finish()
        target.finish()
    }

    func testSavingMovesToTheNextWindowOfTheSameWorkspace() async throws {
        let (catalog, infos, _) = try await fixture(["a", "b", "c"])
        let home = catalog.entries[0].id
        catalog.save(home, paths: [infos[0].root.path], selected: nil)
        func open(_ name: String) -> (WorkspaceModel, WorkspaceSwitcher) {
            let model = WorkspaceModel()
            return (model, WorkspaceSwitcher(.init(name), window: nil, model: model, catalog: catalog))
        }
        let (firstModel, first) = open("first"), (secondModel, second) = open("second"), (adHocModel, adHoc) = open("adhoc")
        try click("Home", in: first)
        try await waitFor { firstModel.repositories.count == 1 }
        adHocModel.add([infos[2]])
        try click("Home", in: second)
        try await waitFor { secondModel.repositories.count == 1 }
        secondModel.add([infos[1]])
        XCTAssertEqual(catalog.entries[0].paths, [infos[0].root.path], "The first window still owns the workspace")
        first.finish()
        XCTAssertEqual(catalog.entries[0].paths, [infos[0].root.path, infos[1].root.path])
        secondModel.close(try XCTUnwrap(secondModel.repositories.first?.id))
        XCTAssertEqual(catalog.entries[0].paths, [infos[1].root.path])
        // 只剩临时窗口时不接手，工作区保留最后的标签。
        second.finish()
        adHocModel.add([infos[0]])
        adHoc.finish()
        XCTAssertEqual(catalog.entries[0].paths, [infos[1].root.path])
    }

    func testConfigureSheetInlineEditingAndFolderMenu() async throws {
        _ = NSApplication.shared
        let suite = "twig-workspace-editor-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let catalog = WorkspaceCatalog(defaults: defaults)
        let model = WorkspaceModel()
        let window = NSWindow(contentRect: .init(x: -8000, y: -8000, width: 700, height: 450),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let switcher = WorkspaceSwitcher(.init("editor"), window: window, model: model, catalog: catalog)
        defer { switcher.finish(); window.close() }
        window.placeQuietly()
        window.orderBack(nil)
        try click("Configure…", in: switcher)
        let sheet = try XCTUnwrap(window.attachedSheet)
        let view = try XCTUnwrap(sheet.contentView)
        func descendants(_ v: NSView) -> [NSView] { [v] + v.subviews.flatMap(descendants) }
        let children = descendants(view)
        let table = try XCTUnwrap(children.compactMap { $0 as? NSTableView }.first)
        let buttons = children.compactMap { $0 as? NSButton }
        let add = try XCTUnwrap(buttons.first { $0.toolTip == "Add workspace" })
        let remove = try XCTUnwrap(buttons.first { $0.toolTip == "Remove workspace" })
        let close = try XCTUnwrap(children.compactMap { $0 as? NSButton }.first { $0.title == "Close" })
        XCTAssertEqual(view.frame.size, NSSize(width: 300, height: 320))
        XCTAssertEqual(table.selectedRow, 0)
        XCTAssertFalse(remove.isEnabled)
        XCTAssertFalse(switcher.showsIndicator)
        try await waitFor { sheet.isVisible }
        add.performClick(nil)
        XCTAssertEqual(table.numberOfRows, 3, "Add action must insert a workspace")
        XCTAssertEqual(table.editedRow, 2)
        let editor = try XCTUnwrap(sheet.firstResponder as? NSTextView)
        editor.string = "Clients/Studio"
        sheet.makeFirstResponder(table)
        try await waitFor { catalog.entries.last?.name == "Clients/Studio" }
        switcher.menuNeedsUpdate(switcher.menu)
        XCTAssertEqual(switcher.menu.items.first?.title, "Workspaces:")
        XCTAssertNotNil(switcher.menu.item(withTitle: "Clients")?.submenu?.item(withTitle: "Studio"))
        XCTAssertTrue(remove.isEnabled)
        remove.performClick(nil)
        XCTAssertEqual(catalog.entries.map(\.name), ["Home", "Work"])
        close.performClick(nil)
        try await waitFor { window.attachedSheet == nil }
    }
}
