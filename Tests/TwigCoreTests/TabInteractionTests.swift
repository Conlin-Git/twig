import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class TabInteractionTests: OffscreenUITestCase {
    private func infos(_ names: [String]) async throws -> [RepositoryInfo] {
        var result: [RepositoryInfo] = []
        for name in names { result.append(try await RepositoryInfo.resolve(try await repository(name).path)) }
        return result
    }

    private func names(_ workspace: WorkspaceModel) -> [String] { workspace.repositories.map(\.info.name) }

    private func controller(_ names: [String]) async throws -> WorkspaceWindowController {
        let controller = WorkspaceWindowController.make()
        controller.workspace.add(try await infos(names))
        controller.window?.placeQuietly()
        controller.window?.orderBack(nil)
        addTeardownBlock { @MainActor in controller.close() }
        return controller
    }

    func testReorderingKeepsSelectionAndClampsTheTarget() async throws {
        let workspace = WorkspaceModel()
        workspace.add(try await infos(["a", "b", "c", "d"]))
        let ids = workspace.repositories.map(\.id)
        workspace.select(ids[1])
        workspace.moveRepository(id: ids[0], to: 2)
        XCTAssertEqual(names(workspace), ["b", "a", "c", "d"])
        workspace.moveRepository(id: ids[3], to: 0)
        XCTAssertEqual(names(workspace), ["d", "b", "a", "c"])
        workspace.moveRepository(id: ids[3], to: 99)
        XCTAssertEqual(names(workspace), ["b", "a", "c", "d"])
        workspace.moveRepository(id: ids[1], to: -5)
        XCTAssertEqual(names(workspace), ["b", "a", "c", "d"])
        // 自己的左右两个插入点都等于不动，不会重复发布。
        var updates = 0
        let observation = workspace.objectWillChange.sink { updates += 1 }
        workspace.moveRepository(id: ids[0], to: 1)
        workspace.moveRepository(id: ids[0], to: 2)
        workspace.moveRepository(id: UUID(), to: 0)
        XCTAssertEqual(updates, 0)
        observation.cancel()
        XCTAssertEqual(workspace.selectedID, ids[1])
        XCTAssertEqual(workspace.repositories.filter(\.isActive).map(\.id), [ids[1]])
    }

    func testClosingPublishesOnlyConsistentSelections() async throws {
        let workspace = WorkspaceModel()
        workspace.add(try await infos(["a", "b", "c", "d"]))
        let ids = workspace.repositories.map(\.id)
        var states: [(tabs: [UUID], selected: UUID?)] = []
        let observation = workspace.$repositories.combineLatest(workspace.$selectedID).dropFirst().sink { states.append(($0.map(\.id), $1)) }
        defer { observation.cancel() }
        workspace.select(ids[1])
        workspace.close(ids[1])
        XCTAssertEqual(workspace.selectedID, ids[2])
        workspace.select(ids[3])
        workspace.close(ids[3])
        XCTAssertEqual(workspace.selectedID, ids[2])
        for state in states { XCTAssertTrue(state.selected.map(state.tabs.contains) ?? false, "Selection must always be one of the tabs") }
        workspace.closeToRight(of: ids[0])
        XCTAssertEqual(names(workspace), ["a"])
        XCTAssertEqual(workspace.selectedID, ids[0])
        workspace.closeOthers(ids[0])
        XCTAssertEqual(names(workspace), ["a"])
        workspace.close(ids[0])
        XCTAssertNil(workspace.selectedID)
    }

    func testDropPositionFollowsTabMidpointsWithoutOscillating() {
        let frames = TabFrames(), ids = (0..<3).map { _ in UUID() }
        // 宽度不同的标签：窄、宽、窄。
        func layout(_ order: [UUID]) {
            let widths = [ids[0]: CGFloat(100), ids[1]: 300, ids[2]: 100]
            var x: CGFloat = 0
            for id in order { frames.values[id] = CGRect(x: x, y: 0, width: widths[id]!, height: 24); x += widths[id]! + 1 }
        }
        var order = ids
        layout(order)
        func drag(to x: CGFloat) {
            let target = frames.insertionIndex(at: x, in: order), from = order.firstIndex(of: ids[0])!
            let destination = from < target ? target - 1 : target
            order.insert(order.remove(at: from), at: destination)
            layout(order)
        }
        drag(to: 240)
        XCTAssertEqual(order, ids)
        drag(to: 255)
        XCTAssertEqual(order, [ids[1], ids[0], ids[2]])
        // 指针停在原处继续收到更新时，顺序保持不变。
        for _ in 0..<5 { drag(to: 255) }
        XCTAssertEqual(order, [ids[1], ids[0], ids[2]])
        drag(to: 480)
        XCTAssertEqual(order, [ids[1], ids[2], ids[0]])
        drag(to: 10)
        XCTAssertEqual(order, ids)
    }

    func testDragSessionReordersInsertsAcrossWindowsAndRestoresOnEscape() async throws {
        let first = try await controller(["a", "b", "c"]), second = try await controller(["x", "y"])
        let ids = first.workspace.repositories.map(\.id)
        func start(_ id: UUID) { TabDrag.start(id) }

        start(ids[0])
        XCTAssertTrue(TabDrag.accepts(first.workspace, reordering: true))
        XCTAssertFalse(TabDrag.accepts(first.workspace, reordering: false), "The activity card only takes tabs from other windows")
        TabDrag.reorder(in: first.workspace, to: 3)
        XCTAssertEqual(names(first.workspace), ["b", "c", "a"])
        TabDrag.ended(at: .zero, dropped: false, cancelled: true)
        XCTAssertEqual(names(first.workspace), ["a", "b", "c"])
        XCTAssertFalse(TabDrag.accepts(first.workspace, reordering: true))

        start(ids[2])
        TabDrag.reorder(in: first.workspace, to: 0)
        TabDrag.ended(at: .zero, dropped: false, cancelled: true)
        XCTAssertEqual(names(first.workspace), ["a", "b", "c"])

        start(ids[1])
        XCTAssertTrue(TabDrag.accepts(second.workspace, reordering: false))
        TabDrag.reorder(in: second.workspace, to: 1)
        XCTAssertEqual(names(second.workspace), ["x", "y"], "Another window waits for the drop")
        XCTAssertTrue(TabDrag.drop(into: second.workspace, at: 1))
        TabDrag.ended(at: .zero, dropped: true)
        try await waitUntil { self.names(second.workspace) == ["x", "b", "y"] }
        XCTAssertEqual(names(first.workspace), ["a", "c"])
        XCTAssertEqual(second.workspace.selectedID, ids[1])

        // 落在工作区窗口上不拆出，落在别处（即使有设置面板）拆成新窗口。
        let frame = try XCTUnwrap(first.window?.frame)
        start(ids[0])
        TabDrag.ended(at: NSPoint(x: frame.midX, y: frame.midY), dropped: false)
        XCTAssertEqual(names(first.workspace), ["a", "c"])
        let panel = NSPanel(contentRect: NSRect(x: -30000, y: -30000, width: 200, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        panel.placeQuietly()
        panel.setFrameOrigin(NSPoint(x: -30000, y: -30000))
        panel.orderBack(nil)
        XCTAssertTrue(panel.frame.contains(NSPoint(x: -29900, y: -29900)))
        defer { panel.orderOut(nil) }
        let count = WorkspaceWindowController.all.count
        start(ids[0])
        TabDrag.ended(at: NSPoint(x: -29900, y: -29900), dropped: false)
        XCTAssertEqual(WorkspaceWindowController.all.count, count + 1)
        XCTAssertEqual(names(first.workspace), ["c"])
        let torn = try XCTUnwrap(WorkspaceWindowController.all.last)
        XCTAssertEqual(names(torn.workspace), ["a"])
        // 拖走最后一个标签后原窗口关闭。
        WorkspaceWindowController.moveRepository(ids[0], to: first.workspace, at: 0)
        XCTAssertEqual(names(first.workspace), ["a", "c"])
        XCTAssertFalse(WorkspaceWindowController.all.contains { $0 === torn })
    }

    func testMiddleClickTargetsOnlyJoinMiddleButtonEvents() async throws {
        let controller = try await controller(["first", "second", "third"])
        let window = try XCTUnwrap(controller.window)
        try await settle(window)
        let targets = all(MiddleClickTarget.Target.self, in: window)
        XCTAssertEqual(targets.count, 3)
        // 中键：按下和松开都在标签上才关闭；普通事件不参与命中。
        XCTAssertNil(targets[0].hitTest(.zero))
        let third = try XCTUnwrap(targets.max { $0.convert($0.bounds, to: nil).minX < $1.convert($1.bounds, to: nil).minX })
        func middle(_ type: CGEventType, at point: NSPoint) throws -> NSEvent {
            let event = try XCTUnwrap(CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: .zero, mouseButton: .center))
            let position = window.convertPoint(toScreen: third.convert(point, to: nil))
            event.location = CGPoint(x: position.x, y: (NSScreen.screens.first?.frame.height ?? 0) - position.y)
            return try XCTUnwrap(NSEvent(cgEvent: event))
        }
        let inside = NSPoint(x: third.bounds.midX, y: third.bounds.midY)
        let up = try middle(.otherMouseUp, at: inside)
        XCTAssertEqual(up.buttonNumber, 2)
        third.otherMouseUp(with: up)
        XCTAssertEqual(controller.workspace.repositories.count, 3)
    }

    func testKeyboardShortcutsReachTheTabCommands() throws {
        let menu = MainMenu.make()
        let window = try XCTUnwrap(menu.item(withTitle: "Window")?.submenu)
        final class Receiver: NSObject {
            var received: [String] = []
            @objc func next(_ sender: Any?) { received.append("next") }
            @objc func previous(_ sender: Any?) { received.append("previous") }
        }
        let receiver = Receiver()
        for item in window.items where item.title.hasSuffix("Tab") && item.title.hasPrefix("Show") {
            item.target = receiver
            item.action = item.title == "Show Next Tab" ? #selector(Receiver.next(_:)) : #selector(Receiver.previous(_:))
        }
        XCTAssertEqual(window.items.filter { $0.title.hasPrefix("Show") && !$0.isHidden }.count, 2)
        func press(_ characters: String, _ ignoring: String, _ code: UInt16, _ modifiers: NSEvent.ModifierFlags) throws -> Bool {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: 0,
                                                       context: nil, characters: characters, charactersIgnoringModifiers: ignoring, isARepeat: false, keyCode: code))
            return window.performKeyEquivalent(with: event)
        }
        XCTAssertTrue(try press("}", "}", 30, [.command, .shift]))
        XCTAssertTrue(try press("{", "{", 33, [.command, .shift]))
        XCTAssertTrue(try press("\t", "\t", 48, [.control]))
        XCTAssertTrue(try press("\u{19}", "\u{19}", 48, [.control, .shift]))
        XCTAssertEqual(receiver.received, ["next", "previous", "next", "previous"])
    }

    func testClosingTheLastTabClosesItsOwnWindow() async throws {
        let first = try await controller(["one"]), second = try await controller(["two", "three"])
        WorkspaceWindowController.closeRepository(second.workspace.repositories[0].id, in: second.workspace)
        XCTAssertEqual(names(second.workspace), ["three"])
        WorkspaceWindowController.closeRepository(first.workspace.repositories[0].id, in: first.workspace)
        XCTAssertFalse(WorkspaceWindowController.all.contains { $0 === first })
        XCTAssertTrue(WorkspaceWindowController.all.contains { $0 === second })
        XCTAssertEqual(names(first.workspace), ["one"], "The tab list stays intact so the saved workspace keeps it")
    }
}
