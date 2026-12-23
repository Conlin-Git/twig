import CoreServices
import Foundation
import TwigCore

/// 一次刷新需要重新读取的仓库状态。多个文件事件可合并为同一批查询。
struct RepositoryRefresh: OptionSet {
    let rawValue: UInt16
    static let status = Self(rawValue: 1 << 0)
    static let selectedDiff = Self(rawValue: 1 << 1)
    static let branches = Self(rawValue: 1 << 2)
    static let head = Self(rawValue: 1 << 3)
    static let tags = Self(rawValue: 1 << 4)
    static let remotes = Self(rawValue: 1 << 5)
    static let stashes = Self(rawValue: 1 << 6)
    static let worktrees = Self(rawValue: 1 << 7)
    static let operation = Self(rawValue: 1 << 8)
    static let all: Self = [.status, .selectedDiff, .branches, .head, .tags, .remotes, .stashes, .worktrees, .operation]
    static let tabSummary: Self = [.status, .head]
}

/// FSEvents 返回绝对路径，分类前统一根路径，尤其是 /var 与 /private/var。
struct RepositoryWatchPaths {
    let root: String
    let git: String
    let common: String

    init(_ info: RepositoryInfo) {
        // Foundation 会把 /private/var 简写为 /var，而 FSEvents 提供物理路径。
        func physicalPath(_ url: URL) -> String {
            guard let resolved = realpath(url.path, nil) else { return url.path }
            defer { free(resolved) }
            return String(cString: resolved)
        }
        root = physicalPath(info.root)
        git = physicalPath(info.gitDirectory)
        common = physicalPath(info.commonDirectory)
    }

    var roots: [String] {
        let paths = Set([root, git, common])
        return paths.filter { path in !paths.contains { path.hasPrefix($0 + "/") } }
    }

    func refresh(for path: String, selected: FileChange?) -> RepositoryRefresh {
        func relative(to base: String) -> Substring? {
            guard path.hasPrefix(base + "/") else { return nil }
            return path.dropFirst(base.count + 1)
        }
        if path == git || path == common { return .all }
        if let meta = relative(to: git) ?? relative(to: common) {
            if meta.hasSuffix(".lock") || meta == "objects" || meta.hasPrefix("objects/") { return [] }
            if meta == "refs/stash" || meta == "logs/refs/stash" { return .stashes }
            if meta.hasPrefix("logs/") || meta == "logs" { return [] }
            if meta == "index" || meta.hasPrefix("sharedindex.") { return [.status, .selectedDiff, .operation] }
            if meta.hasPrefix("refs/tags/") || meta == "refs/tags" { return .tags }
            if meta.hasPrefix("refs/remotes/") { return .branches }
            if meta == "HEAD" || meta.hasPrefix("refs/heads/") {
                return [.branches, .head, .worktrees, .status, .selectedDiff, .operation]
            }
            if meta == "worktrees" || meta.hasPrefix("worktrees/") {
                return .worktrees
            }
            // 未知元数据（如 packed-refs、reftable、配置和操作状态）走完整刷新。
            return .all
        }
        if path == root { return [.status, .selectedDiff] }
        guard let relativePath = relative(to: root) else { return [] }
        var changes: RepositoryRefresh = .status
        if let selected {
            let file = selected.path
            if file == relativePath || file.hasPrefix(relativePath + "/") || relativePath.hasPrefix(file + "/")
                || relativePath == ".gitattributes" || relativePath.hasSuffix("/.gitattributes")
                || relativePath == ".gitmodules" { changes.insert(.selectedDiff) }
        }
        return changes
    }
}

/// 逐文件监听。队列溢出、根目录移动等事件必须重新读取完整状态。
/// 用完后在主线程调用 stop()；deinit 只兜底没有显式停止的情况。
final class DirectoryWatcher {
    /// 事件流自己持有回调，监听器释放时不会让还在主线程排队的回调访问已释放的对象。
    private final class Handler {
        let onChange: ([String], Bool) -> Void
        init(_ onChange: @escaping ([String], Bool) -> Void) { self.onChange = onChange }
    }

    private var stream: FSEventStreamRef?

    init(paths: [String], onChange: @escaping ([String], Bool) -> Void) {
        let handler = Handler(onChange)
        var context = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(handler).toOpaque(), retain: { info in
            if let info { _ = Unmanaged<Handler>.fromOpaque(info).retain() }
            return info
        }, release: { info in
            if let info { Unmanaged<Handler>.fromOpaque(info).release() }
        }, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let handler = Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue()
            // 一次全量刷新比在主线程逐个转换和分类成千上万条路径更便宜。
            if count > 4_096 { handler.onChange([], true); return }
            let invalidate = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged
                | kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
            let needsFullScan = UnsafeBufferPointer(start: flags, count: count).contains { $0 & invalidate != 0 }
            if needsFullScan { handler.onChange([], true); return }
            guard let list = unsafeBitCast(paths, to: NSArray.self) as? [String] else { handler.onChange([], true); return }
            handler.onChange(list, false)
        }
        stream = withExtendedLifetime(handler) {
            FSEventStreamCreate(nil, callback, &context, paths as CFArray,
                                FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
                                FSEventStreamCreateFlags(kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents
                                    | kFSEventStreamCreateFlagWatchRoot))
        }
        if let stream {
            FSEventStreamSetDispatchQueue(stream, .main)
            FSEventStreamStart(stream)
        }
    }

    func stop() {
        guard let stream else { return }
        self.stream = nil
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }

    deinit { stop() }
}
