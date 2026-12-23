import Darwin
import XCTest
@testable import TwigCore

final class DiffPreviewTests: XCTestCase {
    func testChunkBoundariesPreserveUnicodeCRLFAndHighlight() {
        let patch = "diff --git a/x b/x\r\n@@ -1,2 +1,2 @@\r\n-甲🙂旧\r\n+甲🙂新\r\n \t末尾"
        var parser = DiffPreviewParser()
        for var byte in patch.utf8 {
            withUnsafePointer(to: &byte) { parser.consume(UnsafeBufferPointer(start: $0, count: 1)) }
        }
        let lines = parser.finish()
        XCTAssertEqual(lines.map(\.text), ["@@ -1,2 +1,2 @@", "甲🙂旧", "甲🙂新", "    末尾"])
        XCTAssertEqual(lines[1].highlight, 2..<3)
        XCTAssertEqual(lines[2].highlight, 2..<3)
        XCTAssertEqual(lines[3].oldNumber, 2)
        XCTAssertEqual(lines[3].newNumber, 2)
    }

    func testLineAndByteLimitsAndOversizedUnicode() {
        let prefix = "@@ -1 +1 @@\n"
        let exact = prefix + String(repeating: "+x\n", count: DiffParser.lineLimit - 1)
        XCTAssertEqual(DiffParser.parse(exact).last?.kind, .added)
        let over = DiffParser.parse(exact + "+one more\n")
        XCTAssertEqual(over.count, DiffParser.lineLimit + 1)
        XCTAssertEqual(over.last?.kind, .meta)
        let clipped = DiffParser.parse(prefix + "+" + String(repeating: "🙂", count: DiffParser.lineByteLimit) + "\n+next")
        XCTAssertEqual(clipped.count, 4)
        XCTAssertEqual(clipped.last?.isPreviewLimit, true)
        XCTAssertTrue(clipped[1].text.hasSuffix("[line truncated]"))
        XCTAssertFalse(clipped[1].text.contains("�"))
        XCTAssertEqual(clipped[2].text, "next")
        let body = String(repeating: "a", count: DiffParser.byteLimit + 20)
        let bytes = DiffParser.parse(prefix + "+" + body)
        XCTAssertEqual(bytes.count, 3)
        XCTAssertTrue(bytes[1].text.hasSuffix("[line truncated]"))
        XCTAssertEqual(bytes.last?.kind, .meta)
        let long = String(repeating: "x", count: DiffParser.highlightByteLimit)
        XCTAssertNil(DiffParser.parse(prefix + "-" + long + "0\n+" + long + "1")[1].highlight)
    }

    func testRealDiffHonorsNoIndexExitStatusAndStopsOnTruncation() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("changes.txt")
        let args = ["diff", "--no-index", "--", "/dev/null", file.path]
        try "文\n本\n".write(to: file, atomically: true, encoding: .utf8)
        let small = try await Git.diffPreview(args, in: dir, allowedStatus: [0, 1])
        XCTAssertEqual(small.filter { $0.kind == .added }.map(\.text), ["文", "本"])
        do {
            _ = try await Git.diffPreview(args, in: dir)
            XCTFail("Expected no-index status 1")
        } catch let error as GitError { XCTAssertEqual(error.status, 1) }

        try String(repeating: "row\n", count: 100_000).write(to: file, atomically: true, encoding: .utf8)
        let large = try await Git.diffPreview(args, in: dir, allowedStatus: [0, 1])
        XCTAssertEqual(large.count, DiffParser.lineLimit + 1)
        XCTAssertEqual(large.last?.kind, .meta)
    }

    func testStagedWorkingTreeHistoricalAndComparePreviews() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Git.run(["init", "-q"], in: dir)
        let file = dir.appendingPathComponent("[file].txt")
        try "base\n".write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["--literal-pathspecs", "add", "--", file.lastPathComponent], in: dir)
        try await Git.run(["-c", "user.email=test@example.invalid", "-c", "user.name=Test", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "-qm", "base"], in: dir)
        try "staged\n".write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["--literal-pathspecs", "add", "--", file.lastPathComponent], in: dir)
        try "working\n".write(to: file, atomically: true, encoding: .utf8)
        let cases = [
            (["diff", "--cached", "--no-ext-diff", "-M"], ["base", "staged"]),
            (["diff", "--no-ext-diff"], ["staged", "working"]),
            (["show", "--format=", "--no-ext-diff", "-M", "--diff-merges=first-parent", "HEAD"], ["base"]),
            (["diff", "-M", "--no-ext-diff", "HEAD"], ["base", "working"])
        ]
        for (command, expected) in cases {
            let preview = try await Git.diffPreview(["--literal-pathspecs"] + command + ["--", file.lastPathComponent], in: dir)
            XCTAssertEqual(preview.filter { $0.kind == .added || $0.kind == .removed }.map(\.text), expected)
        }
        try Data([0, 0xff, 0]).write(to: file)
        let binary = try await Git.diffPreview(["--literal-pathspecs", "diff", "--", file.lastPathComponent], in: dir)
        XCTAssertEqual(binary.map(\.text), ["Binary file"])
    }

    func testFullExportOfTruncatedWorkingTreeCommitAndComparison() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await Git.run(["init", "-q"], in: dir)
        let file = dir.appendingPathComponent("long [literal].txt")
        let target = dir.appendingPathComponent("saved.diff")
        let prefix = String(repeating: "a", count: 100 * 1024)
        let first = prefix + "initial-end", second = prefix + "staged-end", third = prefix + "working-end"
        try (first + "\n").write(to: file, atomically: true, encoding: .utf8)
        func verify(_ kind: ChangeKind, staged: Bool = false, _ scope: FileDiffSource.Scope,
                    _ arguments: [String], includes: [String], noIndex: Bool = false) async throws {
            let change = FileChange(path: file.lastPathComponent, kind: kind, staged: staged)
            let source = FileDiffSource(change, scope: scope, in: dir)
            let preview = try await source.preview()
            XCTAssertEqual(preview.last?.isPreviewLimit, true)
            for suffix in includes { XCTAssertFalse(preview.contains { $0.text.contains(suffix) }) }
            try await source.save(to: target)
            let expected = try await Git.run(["--literal-pathspecs"] + arguments + [file.lastPathComponent],
                                             in: dir, readOnly: true, allowedStatus: noIndex ? [0, 1] : [0])
            let data = try Data(contentsOf: target)
            XCTAssertEqual(data, expected.data)
            let full = String(decoding: data, as: UTF8.self)
            for suffix in includes { XCTAssertTrue(full.contains(suffix)) }
        }
        try await verify(.untracked, .changes, ["diff", "--no-index", "--", "/dev/null"], includes: ["initial-end"], noIndex: true)
        try await Git.run(["--literal-pathspecs", "add", "--", file.lastPathComponent], in: dir)
        try await Git.run(["-c", "user.email=test@example.invalid", "-c", "user.name=Test", "-c", "commit.gpgsign=false",
                           "-c", "core.hooksPath=/dev/null", "commit", "-qm", "base"], in: dir)
        let sha = try await Git.run(["rev-parse", "HEAD"], in: dir).text.trimmingCharacters(in: .newlines)
        try (second + "\n").write(to: file, atomically: true, encoding: .utf8)
        try await Git.run(["--literal-pathspecs", "add", "--", file.lastPathComponent], in: dir)
        try (third + "\n").write(to: file, atomically: true, encoding: .utf8)
        try await verify(.modified, staged: true, .changes, ["diff", "--cached", "-M", "--"], includes: ["initial-end", "staged-end"])
        try await verify(.modified, .changes, ["diff", "--"], includes: ["staged-end", "working-end"])
        try await verify(.added, staged: true, .commit(sha), ["show", "--format=", "-M", "--diff-merges=first-parent", sha, "--"],
                         includes: ["initial-end"])
        try await verify(.modified, .compare(sha), ["diff", "-M", sha, "--"], includes: ["initial-end", "working-end"])
        let previous = try Data(contentsOf: target)
        let invalid = FileDiffSource(FileChange(path: file.lastPathComponent, kind: .modified, staged: false),
                                     scope: .commit("nonexistent-revision"), in: dir)
        do {
            try await invalid.save(to: target)
            XCTFail("Expected invalid revision to fail")
        } catch is GitError {}
        XCTAssertEqual(try Data(contentsOf: target), previous)
        let vanished = FileDiffSource(FileChange(path: "missing", kind: .untracked, staged: false), scope: .changes, in: dir)
        do {
            try await vanished.save(to: target)
            XCTFail("An unreadable no-index input must preserve an existing export")
        } catch is GitError {}
        XCTAssertEqual(try Data(contentsOf: target), previous)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix(".twig-diff.") })
    }

    func testReadOnlyGitCancellation() async throws {
        try await checkCancellation { path, directory in
            _ = try await Git.run(["hash-object", "--", path], in: directory, readOnly: true)
        }
    }

    func testCancelTerminatesGitWaitingForInput() async throws {
        try await checkCancellation { path, directory in
            _ = try await Git.diffPreview(["hash-object", "--", path], in: directory)
        }
    }

    private func checkCancellation(_ read: @escaping (String, URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fifo = dir.appendingPathComponent("input").path
        XCTAssertEqual(mkfifo(fifo, 0o600), 0)
        let completed = expectation(description: "preview cancelled while the FIFO writer stays open")
        let task = Task {
            defer { completed.fulfill() }
            do {
                try await read(fifo, dir)
                XCTFail("Expected cancellation")
            } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        defer { task.cancel() }
        // 只有 Git 已经打开 FIFO 读端时，非阻塞写端才会成功打开。
        var writer: Int32 = -1
        let clock = ContinuousClock(), deadline = clock.now + .seconds(12)
        while writer < 0, clock.now < deadline {
            writer = open(fifo, O_WRONLY | O_NONBLOCK)
            if writer < 0 { try await Task.sleep(for: .milliseconds(10)) }
        }
        XCTAssertGreaterThanOrEqual(writer, 0)
        defer { if writer >= 0 { close(writer) } }
        task.cancel()
        await fulfillment(of: [completed], timeout: 3)
    }
}
