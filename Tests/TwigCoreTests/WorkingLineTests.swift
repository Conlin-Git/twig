import XCTest
@testable import TwigCore

final class WorkingLineTests: XCTestCase {
    func testMultiHunkSelectionBothDirectionsAndStaleProtection() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q"], in: directory)
        let path = "sample.txt", file = directory.appendingPathComponent(path)
        let middle = (1...36).map { "row-\($0)\n" }.joined()
        let base = "first\n" + middle + "last\n"
        let edited = "FIRST\nnew\n" + middle + "LAST\n"
        try base.write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["add", "-A"], in: directory)
        try await Git.run(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "core.hooksPath=/dev/null",
                           "-c", "commit.gpgsign=false", "commit", "-qm", "base"], in: directory)
        try edited.write(to: file, atomically: true, encoding: .utf8)
        let working = FileDiffSource(FileChange(path: path, kind: .modified, staged: false), scope: .changes, in: directory)
        let staged = FileDiffSource(FileChange(path: path, kind: .modified, staged: true), scope: .changes, in: directory)
        func selection(_ text: Set<String>, source: FileDiffSource, options: DiffDisplayOptions) async throws -> WorkingPatch {
            let preview = try await source.preview(options: options)
            let ids = Set(preview.filter { text.contains($0.text) && ($0.kind == .added || $0.kind == .removed) }.map(\.id))
            XCTAssertEqual(ids.count, text.count)
            return try XCTUnwrap(WorkingPatch(lineIDs: ids, in: preview))
        }
        for options in [DiffDisplayOptions(context: 2), DiffDisplayOptions(context: 0)] {
            let patch = try await selection(["new", "last"], source: working, options: options)
            try await working.transfer(patch, options: options)
            let afterStage = try await Git.run(["show", ":" + path], in: directory)
            XCTAssertEqual(afterStage.text, "first\nnew\n" + middle)
            XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)
            let undo = try await selection(["new", "last"], source: staged, options: options)
            try await staged.transfer(undo, options: options)
            let afterUnstage = try await Git.run(["show", ":" + path], in: directory)
            XCTAssertEqual(afterUnstage.text, base)

            let old = try await selection(["FIRST", "LAST"], source: working, options: options)
            try (edited + "else\n").write(to: file, atomically: true, encoding: .utf8)
            do { try await working.transfer(old, options: options); XCTFail("The full multi-hunk operation should fail.") }
            catch { XCTAssertTrue(error.localizedDescription.contains("no longer matches")) }
            let afterFailure = try await Git.run(["show", ":" + path], in: directory)
            XCTAssertEqual(afterFailure.text, base)
            try edited.write(to: file, atomically: true, encoding: .utf8)
        }
        // Reversing just one side of a replacement retains every other staged edit.
        try await Git.run(["add", "-A"], in: directory)
        let undoAdded = try await selection(["FIRST"], source: staged, options: .init())
        try await staged.transfer(undoAdded, options: .init())
        let afterOneSide = try await Git.run(["show", ":" + path], in: directory)
        XCTAssertEqual(afterOneSide.text, "new\n" + middle + "LAST\n")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)
    }

    func testPartiallyAddedAndDeletedFilesPreserveOtherLinesAndMode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q"], in: directory)
        let path = "引号\" tabs\t.txt", file = directory.appendingPathComponent(path)
        let complete = "one\ntwo\nthree\n"
        try complete.write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        func move(_ content: Set<String>, _ kind: ChangeKind, staged: Bool) async throws {
            let source = FileDiffSource(FileChange(path: path, kind: kind, staged: staged), scope: .changes, in: directory)
            let preview = try await source.preview()
            let ids = Set(preview.filter { content.contains($0.text) }.map(\.id))
            XCTAssertEqual(ids.count, content.count)
            let selection = try XCTUnwrap(WorkingPatch(lineIDs: ids, in: preview))
            try await source.transfer(selection, options: .init())
        }
        try await move(["two", "three"], .untracked, staged: false)
        var content = try await Git.run(["show", ":" + path], in: directory).text
        XCTAssertEqual(content, "two\nthree\n")
        let mode = try await Git.run(["ls-files", "--stage"], in: directory).text
        XCTAssertTrue(mode.hasPrefix("100755 "))
        try await move(["three"], .added, staged: true)
        content = try await Git.run(["show", ":" + path], in: directory).text
        XCTAssertEqual(content, "two\n")
        try await move(["two"], .added, staged: true)
        let empty = try await Git.run(["ls-files", "-z"], in: directory).data
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), complete)

        try await Git.run(["add", "-A"], in: directory)
        try await Git.run(["-c", "user.name=T", "-c", "user.email=t@t", "-c", "core.hooksPath=/dev/null",
                           "-c", "commit.gpgsign=false", "commit", "-qm", "base"], in: directory)
        try FileManager.default.removeItem(at: file)
        try await move(["two"], .deleted, staged: false)
        content = try await Git.run(["show", ":" + path], in: directory).text
        XCTAssertEqual(content, "one\nthree\n")
        try await move(["one", "three"], .deleted, staged: false)
        let removed = try await Git.run(["ls-files", "-z"], in: directory).data
        XCTAssertTrue(removed.isEmpty)
        try await move(["two"], .deleted, staged: true)
        content = try await Git.run(["show", ":" + path], in: directory).text
        XCTAssertEqual(content, "two\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
