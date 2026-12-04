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
