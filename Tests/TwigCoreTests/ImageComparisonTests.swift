import AppKit
import XCTest
@testable import TwigCore
@testable import Twig

@MainActor
final class ImageComparisonTests: OffscreenUITestCase {
    private func png(_ width: Int) throws -> Data {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: 4,
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
    }

    func testIndexWorktreeAndCommitVersionsStaySeparate() async throws {
        let dir = try await repository()
        let path = "路径 with spaces.png"
        let file = dir.appendingPathComponent(path)
        try png(5).write(to: file)
        try await commit("initial", in: dir)
        let first = try await git(["rev-parse", "HEAD"], in: dir)
        try png(9).write(to: file)
        try await git(["add", "--", path], in: dir)
        try png(17).write(to: file)
        let repo = try await model(dir)
        let staged = FileDiffSource(try XCTUnwrap(repo.status.staged.first), scope: .changes, in: dir)
        let unstaged = FileDiffSource(try XCTUnwrap(repo.status.unstaged.first), scope: .changes, in: dir)
        let preview = try await unstaged.preview()
        XCTAssertEqual(preview.map(\.text), ["Binary file"])
        let index = try await ImageComparison.load(staged)
        XCTAssertEqual(index.before?.width, 5)
        XCTAssertEqual(index.after?.width, 9)
        let local = try await ImageComparison.load(unstaged)
        XCTAssertEqual(local.before?.width, 9)
        XCTAssertEqual(local.after?.width, 17)
        let view = ImageDiffView(source: unstaged)
        _ = try await window(view, width: 460, height: 320)
        try await git(["commit", "-qm", "index only"], in: dir)
        let second = try await git(["rev-parse", "HEAD"], in: dir)
        let change = try await ImageComparison.load(.init(staged.file, scope: .commit(second), in: dir))
        XCTAssertEqual(change.before?.width, 5)
        XCTAssertEqual(change.after?.width, 9)
        let added = FileChange(path: path, kind: .added, staged: false)
        let root = try await ImageComparison.load(.init(added, scope: .commit(first), in: dir))
        XCTAssertNil(root.before)
        XCTAssertEqual(root.after?.width, 5)
        let comparison = try await ImageComparison.load(.init(unstaged.file, scope: .compare(first), in: dir))
        XCTAssertEqual(comparison.before?.width, 5)
        XCTAssertEqual(comparison.after?.width, 17)
    }

    func testDoesNotFollowLinksOrDecodeInvalidContent() throws {
        let dir = try folder()
        try png(3).write(to: dir.appendingPathComponent("real.png"))
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("link.png").path, withDestinationPath: "real.png")
        try FileManager.default.createSymbolicLink(atPath: dir.appendingPathComponent("nested").path, withDestinationPath: ".")
        for path in ["link.png", "nested/real.png", "../other.png", "/other.png"] {
            XCTAssertThrowsError(try ImageComparison.readWorkingFile(path, in: dir))
        }
        XCTAssertThrowsError(try ImageComparison.decode(Data("test".utf8)))
        XCTAssertLessThanOrEqual(try ImageComparison.decode(png(3000)).image.width, 2048)
    }
}
