import XCTest
@testable import TwigCore

final class WorkingHunkTests: XCTestCase {
    func testTransferRoundTripAndStaleHunk() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await Git.run(["init", "-q"], in: directory)
        try await Git.run(["config", "core.autocrlf", "false"], in: directory)
        try await Git.run(["config", "diff.noprefix", "true"], in: directory)
        let path = "变更 [a]\t.txt"
        let file = directory.appendingPathComponent(path)
        let middle = (1...25).map { "line \($0)\r\n" }.joined()
        let original = "first\r\n" + middle + "last"
        let edited = "FIRST\r\n" + middle + "LAST\t!"
        try original.write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["add", "-A"], in: directory)
        try await Git.run(["-c", "user.name=Twig", "-c", "user.email=twig@example.invalid", "-c", "core.hooksPath=/dev/null",
                           "-c", "commit.gpgsign=false", "commit", "-qm", "base"], in: directory)
        try edited.write(to: file, atomically: true, encoding: .utf8)
        let working = FileDiffSource(FileChange(path: path, kind: .modified, staged: false), scope: .changes, in: directory)
        let staged = FileDiffSource(FileChange(path: path, kind: .modified, staged: true), scope: .changes, in: directory)
        let options = DiffDisplayOptions(context: 2)
        let lines = try await working.preview(options: options)
        let headings = lines.filter { $0.kind == .hunk }
        XCTAssertEqual(headings.count, 2)
        let last = try XCTUnwrap(headings.last)
        let hunk = try XCTUnwrap(WorkingPatch(heading: last.id, in: lines))
        try await working.transfer(hunk, options: options)
        let afterStage = try await Git.run(["show", ":" + path], in: directory)
        XCTAssertEqual(afterStage.text, "first\r\n" + middle + "LAST\t!")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)

        let stagedLines = try await staged.preview(options: options)
        let stagedHunk = try XCTUnwrap(WorkingPatch(heading: 0, in: stagedLines))
        try await staged.transfer(stagedHunk, options: options)
        let afterUnstage = try await Git.run(["show", ":" + path], in: directory)
        XCTAssertEqual(afterUnstage.text, original)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)

        try (edited + "new").write(to: file, atomically: true, encoding: .utf8)
        do {
            try await working.transfer(hunk, options: options)
            XCTFail("A hunk with an outdated body must be rejected.")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("no longer matches"))
        }
        let afterStale = try await Git.run(["show", ":" + path], in: directory)
        XCTAssertEqual(afterStale.text, original)
    }
}
