import AppKit
import CryptoKit
import XCTest
@testable import TwigCore
@testable import Twig

@MainActor
final class ImageComparisonTests: OffscreenUITestCase {
    private func svg(_ width: Int, fill: String = "#e23215") -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(width) 24">
            <rect width="100%" height="24" fill="\(fill)"/>
        </svg>
        """
    }

    func testSVGTextDiffAlsoRendersIndexWorktreeAndCommitImages() async throws {
        let dir = try await repository()
        let path = "图标/logo dark.SVG"
        try write(svg(24), to: path, in: dir)
        try await commit("initial", in: dir)
        try write(svg(48, fill: "#0956ee"), to: path, in: dir)
        try await git(["add", "--", path], in: dir)
        try write(svg(72), to: path, in: dir)
        let repo = try await model(dir)
        let staged = FileDiffSource(try XCTUnwrap(repo.status.staged.first), scope: .changes, in: dir)
        let unstaged = FileDiffSource(try XCTUnwrap(repo.status.unstaged.first), scope: .changes, in: dir)
        let lines = try await unstaged.preview()
        XCTAssertTrue(lines.contains { $0.kind == .added && $0.text.contains("viewBox") })
        XCTAssertTrue(ImageComparison.supports(path))
        let index = try await ImageComparison.load(staged)
        XCTAssertEqual(index.before?.width, 24)
        XCTAssertEqual(index.after?.width, 48)
        let local = try await ImageComparison.load(unstaged)
        XCTAssertEqual(local.before?.width, 48)
        let new = try XCTUnwrap(local.after)
        XCTAssertEqual(new.width, 72)
        XCTAssertEqual(new.height, 24)
        XCTAssertGreaterThan(new.image.width, 72)
        XCTAssertLessThanOrEqual(new.image.width, 2048)
        let pixel = try XCTUnwrap(NSBitmapImageRep(cgImage: new.image).colorAt(x: new.image.width / 2, y: new.image.height / 2)?.usingColorSpace(.sRGB))
        XCTAssertGreaterThan(pixel.redComponent, 0.8)
        XCTAssertGreaterThan(pixel.alphaComponent, 0.95)
        try await git(["commit", "-qm", "index only"], in: dir)
        let sha = try await git(["rev-parse", "HEAD"], in: dir)
        let history = try await ImageComparison.load(.init(staged.file, scope: .commit(sha), in: dir))
        XCTAssertEqual(history.before?.width, 24)
        XCTAssertEqual(history.after?.width, 48)
    }

    func testWorkingImagePreviewDoesNotRequireBinaryGitDiff() async throws {
        let dir = try await repository()
        try write("*.png diff\n", to: ".gitattributes", in: dir)
        let url = dir.appendingPathComponent("test.png")
        try png(8).write(to: url)
        try await commit("base", in: dir)
        try png(12).write(to: url)
        let repo = try await model(dir)
        let file = try XCTUnwrap(repo.status.unstaged.first)
        repo.selectedChangeIDs = [file.id]
        try await waitUntil { repo.changeDiffSource != nil }
        XCTAssertTrue(repo.changeDiff.isEmpty)
        let source = try XCTUnwrap(repo.changeDiffSource)
        let view = try await window(DiffView(source: source))
        try await settle(view)
        XCTAssertTrue(all(DiffAreaView.self, in: view).isEmpty)
        let version = repo.changeDiffVersion
        try png(16).write(to: url)
        await repo.refresh()
        try await waitUntil { repo.changeDiffVersion > version }
        let comparison = try await ImageComparison.load(source)
        XCTAssertEqual(comparison.after?.width, 16)
    }

    func testNewSVGAndTreePreviewRenderAndCanSwitchToSource() async throws {
        let dir = try await repository()
        let path = "新图标.SVG"
        try write(svg(36), to: path, in: dir)
        let source = FileDiffSource(.init(path: path, kind: .untracked, staged: false), scope: .changes, in: dir)
        let diff = try await window(DiffView(lines: [], source: source, toolbarFile: source.file))
        try await waitUntil("新增 SVG 应显示红色图案") { self.isRed(diff) }
        try await toggleSource(in: diff)
        try await waitUntil { !self.all(DiffAreaView.self, in: diff).isEmpty }
        try await toggleSource(in: diff)
        try await waitUntil { self.isRed(diff) }

        try await commit("add icon", in: dir)
        let files = try await CommitFile.entries(tree: "HEAD", in: dir)
        let file = try XCTUnwrap(files.first)
        try write(svg(48, fill: "#0956ee"), to: path, in: dir)
        let tree = try await window(CommitFileView(file: file, directory: dir))
        try await waitUntil("文件树应显示提交里的红色图案") { self.isRed(tree) }
        try await toggleSource(in: tree)
        try await waitUntil { self.all(NSTextView.self, in: tree).contains { $0.string == self.svg(36) } }
    }

    func testSwipeDoesNotShowOldPixelsThroughNewTransparency() async throws {
        let dir = try await repository()
        try write(svg(36), to: "icon.svg", in: dir)
        try await commit("red", in: dir)
        try write(svg(36, fill: "none"), to: "icon.svg", in: dir)
        let source = FileDiffSource(.init(path: "icon.svg", kind: .modified, staged: false), scope: .changes, in: dir)
        let panel = try await window(ImageDiffView(source: source), width: 660, height: 440)
        try await waitUntil { self.isRed(panel, x: 0.25) }
        // 切换到 Swipe 后图像会放大，覆盖并排模式下的上方空白。
        let picker = try XCTUnwrap(all(NSSegmentedControl.self, in: panel).first)
        picker.selectedSegment = 1
        XCTAssertTrue(picker.sendAction(picker.action, to: picker.target))
        try await waitUntil("Swipe 应在左侧显示旧图") { self.isRed(panel, x: 0.4, y: 0.2) }
        XCTAssertFalse(isRed(panel, x: 0.6), "新版擦除的区域不能透出旧图")
    }

    private func isRed(_ window: NSWindow, x: CGFloat = 0.5, y: CGFloat = 0.5) -> Bool {
        guard let view = window.contentView else { return false }
        let rect = NSRect(x: view.bounds.width * x - 2, y: view.bounds.height * y - 2, width: 4, height: 4)
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return false }
        view.cacheDisplay(in: rect, to: rep)
        guard let color = rep.colorAt(x: rep.pixelsWide / 2, y: rep.pixelsHigh / 2)?.usingColorSpace(.sRGB) else { return false }
        return color.redComponent > 0.7 && max(color.greenComponent, color.blueComponent) < 0.45
    }

    private func toggleSource(in window: NSWindow) async throws {
        let view = try XCTUnwrap(window.contentView)
        let point = NSPoint(x: view.bounds.width - 24, y: view.isFlipped ? 12 : view.bounds.height - 12)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            window.sendEvent(try mouse(type, at: point, in: view))
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    func testRenamedAndDeletedImageUseTheCorrectRevision() async throws {
        let dir = try await repository()
        try write(svg(40), to: "old.svg", in: dir)
        try await commit("initial", in: dir)
        try await git(["mv", "old.svg", "new.svg"], in: dir)
        try await commit("rename", in: dir)
        try await git(["rm", "-q", "new.svg"], in: dir)
        let renamed = FileChange(path: "new.svg", oldPath: "old.svg", kind: .renamed, staged: false)
        let history = try await ImageComparison.load(.init(renamed, scope: .revisions(base: "HEAD^", tip: "HEAD"), in: dir))
        XCTAssertEqual(history.before?.width, 40)
        XCTAssertEqual(history.after?.width, 40)
        let deletion = FileChange(path: "new.svg", kind: .deleted, staged: true)
        let removed = try await ImageComparison.load(.init(deletion, scope: .changes, in: dir))
        XCTAssertEqual(removed.before?.width, 40)
        XCTAssertNil(removed.right)
    }

    func testLocalLFSImageAndUnavailableSide() async throws {
        let dir = try await repository()
        let data = try png(20)
        let oid = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let pointer = "version https://git-lfs.github.com/spec/v1\noid sha256:\(oid)\nsize \(data.count)\n"
        try write(pointer, to: "a.png", in: dir)
        try await commit("pointer", in: dir)
        try png(30).write(to: dir.appendingPathComponent("a.png"))
        let source = FileDiffSource(.init(path: "a.png", kind: .modified, staged: false), scope: .changes, in: dir)
        let missing = try await ImageComparison.load(source)
        guard case .unavailable(let message) = missing.left else { return XCTFail("Missing LFS object") }
        XCTAssertTrue(message.contains("LFS"))
        XCTAssertEqual(missing.after?.width, 30)
        let url = dir.appendingPathComponent(".git/lfs/objects/\(oid.prefix(2))/\(oid.dropFirst(2).prefix(2))/\(oid)")
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        let local = try await ImageComparison.load(source)
        XCTAssertEqual(local.before?.width, 20)
        XCTAssertEqual(local.after?.width, 30)
    }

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
        XCTAssertThrowsError(try ImageComparison.decodeSVG(Data("<html/>".utf8)))
        XCTAssertThrowsError(try ImageComparison.decodeSVG(Data("<!DOCTYPE svg [<!ENTITY test 'test'>]><svg/>".utf8)))
        XCTAssertLessThanOrEqual(try ImageComparison.decode(png(3000)).image.width, 2048)
    }
}
