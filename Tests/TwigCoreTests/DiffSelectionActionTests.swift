import XCTest
@testable import TwigCore

final class DiffSelectionActionTests: XCTestCase {
    func testLineHistoryTracksTheRightVersionAndPatchDiscardChecksIdentity() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = "[lines].txt", file = directory.appendingPathComponent(path)
        try await Git.run(["init", "-q"], in: directory)
        for (key, value) in [("user.name","Twig"), ("user.email","t@example.invalid"), ("core.hooksPath","/dev/null"), ("commit.gpgsign","false")] {
            try await Git.run(["config", key, value], in: directory)
        }
        func write(_ value: String) throws { try value.write(to: file, atomically: true, encoding: .utf8) }
        try write("a\nkeep\n")
        try await Git.run(["add", "-A"], in: directory)
        try await Git.run(["commit", "-qm", "Initial"], in: directory)
        try write("a\ntracked\n")
        try await Git.run(["commit", "-qam", "Change target"], in: directory)
        let head = try await Git.run(["rev-parse", "HEAD"], in: directory).text.trimmingCharacters(in: .newlines)
        try write("staged\na\ntracked\n")
        try await Git.run(["add", "-A"], in: directory)
        try write("staged\na\nworking\nextra\n")
        func source(_ scope: FileDiffSource.Scope) -> FileDiffSource {
            FileDiffSource(FileChange(path: path, kind: .modified, staged: false), scope: scope, in: directory)
        }
        let work = source(.changes), lines = try await work.preview()
        let removed = try XCTUnwrap(lines.first { $0.kind == .removed && $0.text == "tracked" })
        let added = try XCTUnwrap(lines.first { $0.kind == .added && $0.text == "working" })
        let mixed = try await SelectedLineHistory.load(source: work, selected: [removed, added])
        XCTAssertEqual(mixed.uncommitted, 1)
        XCTAssertTrue(mixed.groups.first?.label.contains(" · 2 @ ") == true)
        XCTAssertTrue(mixed.groups.first?.commits.contains { $0.contains("Change target") } == true)
        let fresh = try await SelectedLineHistory.load(source: work, selected: [added])
        XCTAssertEqual(fresh.uncommitted, 1)
        XCTAssertTrue(fresh.groups.first?.label.hasPrefix("File history") == true)
        let historical = source(.commit(head))
        let committed = try await historical.preview()
        let history = try await SelectedLineHistory.load(source: historical, selected: committed.filter { $0.kind == .added || $0.kind == .removed })
        XCTAssertEqual(history.groups.count, 2)
        XCTAssertEqual(history.uncommitted, 0)
        XCTAssertEqual(Set(history.groups.map(\.id)).count, 2)
        XCTAssertTrue(history.groups.contains { $0.label.hasSuffix("^1") })
        let comparison = source(.compare(head + "^1"))
        let compared = try await comparison.preview()
        let local = try XCTUnwrap(compared.first { $0.kind == .added && $0.text == "working" })
        let localHistory = try await SelectedLineHistory.load(source: comparison, selected: [local])
        XCTAssertEqual(localHistory.uncommitted, 1)
        let selection = try XCTUnwrap(WorkingPatch(lineIDs: [removed.id, added.id], in: lines))
        let text = try await work.patchText(selection, options: .init())
        XCTAssertTrue(text.contains("+working"))
        XCTAssertFalse(text.contains("+extra"))
        try await Git.run(["apply", "--cached", "--check", "-"], in: directory, input: text)
        let before = try await Git.run(["show", ":" + path], in: directory).data
        try await work.discard(selection, options: .init())
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "staged\na\ntracked\nextra\n")
        let after = try await Git.run(["show", ":" + path], in: directory).data
        XCTAssertEqual(before, after)
        do { try await work.discard(selection, options: .init()); XCTFail("Stale discard should fail") }
        catch { XCTAssertTrue(error.localizedDescription.contains("no longer matches")) }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "staged\na\ntracked\nextra\n")
    }
}
