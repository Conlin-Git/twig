import AppKit
import CryptoKit
import Darwin
import Foundation
import ImageIO

/// 对比对象与文本 diff 一致，单个源文件最多 32 MiB，按预览尺寸解码。
public struct ImageComparison: Sendable {
    public struct Frame: Sendable {
        public let image: CGImage
        public let width: Int
        public let height: Int
        public let bytes: Int
    }
    public enum Side: Sendable {
        case image(Frame)
        case unavailable(String)

        var frame: Frame? {
            if case .image(let frame) = self { return frame }
            return nil
        }
    }
    /// nil 表示新增或删除。某个版本损坏时，另一侧仍可以预览。
    public let left: Side?
    public let right: Side?
    public var before: Frame? { left?.frame }
    public var after: Frame? { right?.frame }
    static let byteLimit = 32 * 1024 * 1024
    static let pixelLimit = 2048

    private static let extensions: Set<String> = [
        "svg", "png", "apng", "jpg", "jpeg", "jpe", "jfif", "jp2", "jxl", "gif", "webp", "bmp",
        "tiff", "tif", "heic", "heif", "avif", "ico", "icns", "cur", "psd", "tga", "exr"
    ]

    public static func supports(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    public static func isSVG(_ path: String) -> Bool {
        (path as NSString).pathExtension.lowercased() == "svg"
    }

    public static func load(_ source: FileDiffSource) async throws -> Self {
        let base: String, tip: String?
        switch source.scope {
        case .changes: (base, tip) = source.file.staged ? ("HEAD", ":0") : (":0", nil)
        case .commit(let sha): (base, tip) = (sha + "^1", sha)
        case .compare(let sha): (base, tip) = (sha, nil)
        case .revisions(let start, let end): (base, tip) = (start, end)
        }
        let file = source.file, directory = source.directory
        let added = file.kind == .added || file.kind == .untracked
        async let left = added ? nil : read(base, path: file.oldPath ?? file.path, in: directory)
        async let right = file.kind == .deleted ? nil : read(tip, path: file.path, in: directory)
        let pair = await Self(left: left, right: right)
        try Task.checkCancellation()
        return pair
    }

    private static func read(_ revision: String?, path: String, in directory: URL) async -> Side {
        do {
            try Task.checkCancellation()
            if let revision {
                // 先固定对象，再检查尺寸。检查后切换暂存区不会读到另一个对象。
                let oid = try await Git.run(["rev-parse", "--verify", "--end-of-options", revision + ":" + path],
                                            in: directory, readOnly: true).text.trimmingCharacters(in: .newlines)
                return .image(try await loadBlob(oid, path: path, in: directory))
            }
            return .image(try await preview(readWorkingFile(path, in: directory), path: path, in: directory))
        } catch { return .unavailable(error.localizedDescription) }
    }

    /// 文件树已经有不可变的对象 ID，无需读取工作区或通过文件名重新查找。
    public static func loadBlob(_ oid: String, path: String, in directory: URL) async throws -> Frame {
        let size = try await Git.run(["cat-file", "-s", oid], in: directory, readOnly: true)
        guard let count = Int(size.text.trimmingCharacters(in: .newlines)), count <= byteLimit else { throw PreviewError.large }
        try Task.checkCancellation()
        let data = try await Git.run(["cat-file", "blob", oid], in: directory, readOnly: true).data
        return try await preview(data, path: path, in: directory)
    }

    private static func preview(_ data: Data, path: String, in directory: URL) async throws -> Frame {
        try Task.checkCancellation()
        let bytes = try await localImageData(data, in: directory)
        try Task.checkCancellation()
        return try isSVG(path) ? decodeSVG(bytes) : decode(bytes)
    }

    /// LFS 提交里保存的是文本指针。只读取本地对象，预览不会执行 smudge 或发起下载。
    private static func localImageData(_ data: Data, in directory: URL) async throws -> Data {
        guard data.count <= 1024, data.starts(with: "version https://git-lfs.github.com/spec/v1".utf8) else { return data }
        let lines = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline)
        guard let hash = lines.first(where: { $0.hasPrefix("oid sha256:") })?.dropFirst(11),
              hash.utf8.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }),
              let sizeLine = lines.first(where: { $0.hasPrefix("size ") }),
              let size = Int(sizeLine.dropFirst(5)), size >= 0 else { throw PreviewError.unreadable }
        guard size <= byteLimit else { throw PreviewError.large }
        let result = try await Git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"], in: directory, readOnly: true)
        let common = URL(fileURLWithPath: result.text.trimmingCharacters(in: .newlines), isDirectory: true)
        let path = "lfs/objects/\(hash.prefix(2))/\(hash.dropFirst(2).prefix(2))/\(hash)"
        guard let bytes = try? readWorkingFile(path, in: common), bytes.count == size,
              SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == hash else {
            throw PreviewError.missingLFS
        }
        return bytes
    }

    static func readWorkingFile(_ path: String, in directory: URL) throws -> Data {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.utf8.contains(0), !path.split(separator: "/").contains("..") else {
            throw PreviewError.unreadable
        }
        let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw PreviewError.unreadable }
        defer { close(root) }
        // 不跟随工作树中的符号链接，也不阻塞在管道或设备上。
        let fd = openat(root, path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY)
        guard fd >= 0 else { throw PreviewError.unreadable }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw PreviewError.unreadable }
        guard info.st_size <= byteLimit else { throw PreviewError.large }
        return try handle.read(upToCount: byteLimit + 1) ?? Data()
    }

    static func decode(_ data: Data) throws -> Frame {
        guard data.count <= byteLimit else { throw PreviewError.large }
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = metadata[kCGImagePropertyPixelWidth] as? Int,
              let height = metadata[kCGImagePropertyPixelHeight] as? Int else { throw PreviewError.unreadable }
        guard width > 0, height > 0, width <= 64_000_000 / height else { throw PreviewError.large }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixelLimit, kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw PreviewError.unreadable }
        return Frame(image: image, width: width, height: height, bytes: data.count)
    }

    /// 由 AppKit 静态渲染 SVG。直接传入数据，不给文档提供工作区路径或浏览器上下文。
    static func decodeSVG(_ data: Data) throws -> Frame {
        guard data.count <= byteLimit else { throw PreviewError.large }
        guard data.range(of: Data("<!ENTITY".utf8)) == nil,
              data.range(of: Data("<svg".utf8)) != nil,
              let vector = NSImage(data: data) else { throw PreviewError.unreadable }
        let size = vector.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { throw PreviewError.unreadable }
        guard size.width <= 64_000_000 / max(1, size.height), size.height <= 64_000_000 else { throw PreviewError.large }
        // 小图标也按预览尺寸绘制，避免把 16 或 24 像素的位图放大到整栏。
        // 显式指定像素画布，避免 AppKit 在 Retina 屏上再次按屏幕倍率放大。
        let longest = max(size.width, size.height)
        let width = max(1, Int((size.width / longest * CGFloat(pixelLimit)).rounded()))
        let height = max(1, Int((size.height / longest * CGFloat(pixelLimit)).rounded()))
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw PreviewError.unreadable }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
        vector.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
        guard let image = bitmap.makeImage() else { throw PreviewError.unreadable }
        return Frame(image: image, width: Int(size.width.rounded(.up)), height: Int(size.height.rounded(.up)), bytes: data.count)
    }

    enum PreviewError: LocalizedError {
        case unreadable, large, missingLFS
        var errorDescription: String? {
            switch self {
            case .large: "Preview limited to images up to 32 MB and 64 megapixels."
            case .unreadable: "This file cannot be previewed as an image."
            case .missingLFS: "The Git LFS image is unavailable locally. Fetch the LFS object and try again."
            }
        }
    }
}

extension FileDiffSource {
    /// SVG、LFS 指针和配置过 diff 驱动的图片都可能返回普通文本补丁。
    public var prefersImagePreview: Bool {
        ImageComparison.supports(file.path) || file.oldPath.map(ImageComparison.supports) == true
    }
}
