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
    public let before: Frame?
    public let after: Frame?
    static let byteLimit = 32 * 1024 * 1024
    static let pixelLimit = 2048

    public static func supports(_ path: String) -> Bool {
        ["png", "jpg", "jpeg", "gif", "webp", "bmp", "tiff", "tif", "heic", "heif", "avif", "ico"]
            .contains((path as NSString).pathExtension.lowercased())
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
        async let before = added ? nil : read(base, path: file.oldPath ?? file.path, in: directory)
        async let after = file.kind == .deleted ? nil : read(tip, path: file.path, in: directory)
        return try await Self(before: before, after: after)
    }

    private static func read(_ revision: String?, path: String, in directory: URL) async throws -> Frame {
        try Task.checkCancellation()
        let data: Data
        if let revision {
            // 先固定对象，再检查尺寸。检查后切换暂存区不会读到另一个对象。
            let oid = try await Git.run(["rev-parse", "--verify", "--end-of-options", revision + ":" + path],
                                        in: directory, readOnly: true).text.trimmingCharacters(in: .newlines)
            let size = try await Git.run(["cat-file", "-s", oid], in: directory, readOnly: true)
            guard let count = Int(size.text.trimmingCharacters(in: .newlines)), count <= byteLimit else { throw PreviewError.large }
            try Task.checkCancellation()
            data = try await Git.run(["cat-file", "blob", oid], in: directory, readOnly: true).data
        } else {
            data = try readWorkingFile(path, in: directory)
        }
        try Task.checkCancellation()
        return try decode(data)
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

    enum PreviewError: LocalizedError {
        case unreadable, large
        var errorDescription: String? {
            switch self {
            case .large: "Preview limited to images up to 32 MB and 64 megapixels."
            case .unreadable: "This file cannot be previewed as an image."
            }
        }
    }
}
