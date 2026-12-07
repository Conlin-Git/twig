import AppKit
import SwiftUI
import XCTest
import TwigCore
@testable import Twig

@MainActor
final class WorkingFileFilterTests: XCTestCase {
    func testFilteredTableAndFullPathSelection() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("folder"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q"], in: directory)
        for file in ["folder/common.txt", "folder/note.md", "common.txt"] {
            try Data(file.utf8).write(to: directory.appendingPathComponent(file))
        }
        let repo = RepositoryModel(info: try await RepositoryInfo.resolve(directory.path))
        await repo.refresh()
        let host = NSHostingView(rootView: FileListPane(repo: repo, selection: repo.changeSelectionSignal, staged: false, pathFilter: "common", flatPaths: true))
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 480, height: 300),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        func table(_ view: NSView) -> NSTableView? {
            if let t = view as? NSTableView { return t }
            return view.subviews.compactMap { table($0) }.first
        }
        func waitForRows(_ count: Int) async throws -> NSTableView {
            for _ in 0..<100 {
                host.layoutSubtreeIfNeeded()
                if let t = table(host), t.numberOfRows == count { return t }
                try await Task.sleep(for: .milliseconds(20))
            }
            return try XCTUnwrap(table(host).flatMap { $0.numberOfRows == count ? $0 : nil }, "Expected \(count) visible rows")
        }
        let flat = try await waitForRows(2)
        flat.selectRowIndexes([0, 1], byExtendingSelection: false)
        XCTAssertEqual(repo.selectedChangeIDs, ["U:common.txt", "U:folder/common.txt"])
        host.rootView = FileListPane(repo: repo, selection: repo.changeSelectionSignal, staged: false, pathFilter: "common", flatPaths: false)
        let tree = try await waitForRows(3)
        XCTAssertEqual(tree.selectedRowIndexes.count, 2)
        host.rootView = FileListPane(repo: repo, selection: repo.changeSelectionSignal, staged: false, pathFilter: "note", flatPaths: true)
        let single = try await waitForRows(1)
        XCTAssertTrue(single.selectedRowIndexes.isEmpty)
        single.selectRowIndexes([0], byExtendingSelection: false)
        XCTAssertEqual(repo.selectedChangeIDs, ["U:folder/note.md"])
    }
}
