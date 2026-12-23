import AppKit
import XCTest
import TwigCore
@testable import Twig

@MainActor final class ActivityToolbarTests: XCTestCase {
    func testActivityIncludesFailingCommandWithoutCopyingBlobContents() async throws {
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        try await Git.run(["init", "-q"], in: repo)
        let text = "private blob contents"
        let blob = try await Git.run(["hash-object", "-w", "--stdin"], in: repo, input: text)
        let sha = blob.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let log = GitActivityLog()
        do {
            try await GitActivityLog.$current.withValue(log) {
                try await Git.run(["cat-file", "blob", sha], in: repo, readOnly: true)
                try await Git.run(["checkout", "missing-branch"], in: repo)
            }
            XCTFail("Expected checkout to fail")
        } catch let error as GitError {
            let transcript = log.transcript(endingWith: error)
            XCTAssertTrue(transcript.contains("$ git cat-file"))
            XCTAssertTrue(transcript.contains("$ git checkout missing-branch"))
            XCTAssertFalse(transcript.contains(text))
            XCTAssertEqual(transcript.components(separatedBy: error.localizedDescription).count, 2)
        }
    }

    func testBottomRowOfRepositoryCardReceivesMouseEvents() async throws {
        _ = NSApplication.shared
        let quiet = AppDelegate.shared.quiet
        AppDelegate.shared.quiet = true
        defer { AppDelegate.shared.quiet = quiet }
        let controller = WorkspaceWindowController.make()
        defer { controller.close() }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try await Git.run(["init", "-q"], in: folder)
        let model = RepositoryModel(info: try await RepositoryInfo.resolve(folder.path))
        controller.workspace.attach(model)
        defer { controller.workspace.close(model.id) }
        let window = try XCTUnwrap(controller.window)
        window.setFrameOrigin(NSPoint(x: -4000, y: -4000))
        window.placeQuietly()
        window.orderBack(nil)
        let frame = try XCTUnwrap(window.contentView?.superview)
        frame.layoutSubtreeIfNeeded()
        let card = try XCTUnwrap(window.toolbar?.items.first { $0.itemIdentifier.rawValue == "twig.activity" }?.view)
        // Both the activity icon and the branch name sit in the bottom quarter of the card.
        for x in [CGFloat(21), card.bounds.midX] {
            let point = card.convert(CGPoint(x: x, y: card.bounds.height * 0.75), to: frame)
            let hit = try XCTUnwrap(frame.hitTest(point))
            XCTAssertTrue(hit === card || hit.isDescendant(of: card))
        }
    }

    func testOpenInIsOneMenuWithApplicationIconsAndEditorGroup() async throws {
        _ = NSApplication.shared
        let repo = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: repo) }
        try await Git.run(["init", "-q"], in: repo)
        let workspace = WorkspaceModel()
        let openIn = OpenInToolbarItem(.init("test.openIn"), workspace: workspace)
        openIn.validate()
        XCTAssertFalse(openIn.isEnabled)
        let model = RepositoryModel(info: try await RepositoryInfo.resolve(repo.path))
        workspace.attach(model)
        defer { workspace.close(model.id) }
        openIn.validate()
        openIn.menuNeedsUpdate(openIn.menu)
        XCTAssertFalse(openIn.showsIndicator)
        XCTAssertTrue(openIn.isEnabled)
        let items = openIn.menu.items
        XCTAssertEqual(items.prefix(2).map(\.title), ["Open in Terminal", "Open in Finder"])
        for item in items where !item.isSeparatorItem {
            XCTAssertNotNil(item.image)
            XCTAssertNotNil(item.action)
        }
        if items.count > 2 { XCTAssertTrue(items[2].isSeparatorItem) }
    }
}
