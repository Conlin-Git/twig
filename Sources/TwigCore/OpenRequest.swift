import Foundation

/// 外部打开请求（URL Scheme / 命令行 / Finder 打开目录）。
///
///     twig://open?path=/repo/a&path=/repo/b              在一个新窗口中以标签页打开全部仓库
///     twig://open?window=current&path=/repo/a            加入当前窗口
public struct OpenRequest: Equatable, Sendable {
    public enum Placement: String, Sendable {
        case newWindow = "new"
        case currentWindow = "current"
    }

    public static let scheme = "twig"

    public var paths: [String]
    public var placement: Placement

    public init(paths: [String], placement: Placement) {
        self.paths = paths.map(Self.normalize)
        self.placement = placement
    }

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, (url.host ?? "").lowercased() == "open",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems else { return nil }
        let paths = items.filter { ["path", "repo"].contains($0.name) }.compactMap(\.value).filter { !$0.isEmpty }
        guard !paths.isEmpty else { return nil }
        let window = items.last { $0.name == "window" }?.value.flatMap(Placement.init(rawValue:))
        self.init(paths: paths, placement: window ?? .newWindow)
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "window", value: placement.rawValue)]
            + paths.map { URLQueryItem(name: "path", value: $0) }
        return components.url!
    }

    static func normalize(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }
}

public struct RepositoryInfo: Hashable, Sendable {
    public let root: URL
    public let gitDirectory: URL
    public let commonDirectory: URL
    /// 工作树目录名。
    public let name: String
    /// 标签标题：普通仓库为目录名，git worktree 为 “主仓库: 工作树”。
    public let title: String
    /// 仓库标签上显示的名称：普通仓库为目录名，git worktree 只显示主仓库名。
    public let tabTitle: String

    public enum ResolveError: LocalizedError {
        case notFound(String)
        case notRepository(String)

        public var errorDescription: String? {
            switch self {
            case .notFound(let path): "Folder not found: \(path)"
            case .notRepository(let path): "Not a git repository: \(path)"
            }
        }
    }

    public init(root: URL, gitDirectory: URL, commonDirectory: URL) {
        self.root = root
        self.gitDirectory = gitDirectory
        self.commonDirectory = commonDirectory
        name = root.lastPathComponent
        if gitDirectory.standardizedFileURL.path != commonDirectory.standardizedFileURL.path {
            var main = commonDirectory.lastPathComponent == ".git"
                ? commonDirectory.deletingLastPathComponent().lastPathComponent
                : commonDirectory.lastPathComponent
            if main.hasSuffix(".git") { main = String(main.dropLast(4)) }
            title = "\(main): \(name)"
            tabTitle = main
        } else {
            title = name
            tabTitle = name
        }
    }

    /// Resolve a workspace with bounded Git concurrency and keep both tab and error order.
    public static func resolvePaths(_ paths: [String]) async -> [Result<RepositoryInfo, Error>] {
        @Sendable func lookup(_ path: String) async -> Result<RepositoryInfo, Error> {
            do {
                try Task.checkCancellation()
                return .success(try await resolve(path))
            } catch { return .failure(error) }
        }
        guard paths.count > 1 else {
            if let path = paths.first { return [await lookup(path)] }
            return []
        }
        return await withTaskGroup(of: (String, Result<RepositoryInfo, Error>).self) { group in
            var completed: [String: Result<RepositoryInfo, Error>] = [:]
            var scheduled = Set<String>()
            var pending = 0
            for path in paths where scheduled.insert(path).inserted {
                if pending == 4, let (key, result) = await group.next() {
                    completed[key] = result
                    pending -= 1
                }
                group.addTask { (path, await lookup(path)) }
                pending += 1
            }
            for await (key, result) in group { completed[key] = result }
            return paths.map { completed[$0] ?? .failure(CancellationError()) }
        }
    }

    public static func resolve(_ path: String) async throws -> RepositoryInfo {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ResolveError.notFound(path)
        }
        let output: GitOutput
        do {
            output = try await Git.run(["rev-parse", "--path-format=absolute", "--show-toplevel", "--git-dir", "--git-common-dir"],
                                       in: URL(fileURLWithPath: path), readOnly: true)
        } catch {
            throw ResolveError.notRepository(path)
        }
        let lines = output.text.split(separator: "\n").map(String.init)
        guard lines.count >= 3 else { throw ResolveError.notRepository(path) }
        return RepositoryInfo(root: URL(fileURLWithPath: lines[0], isDirectory: true),
                              gitDirectory: URL(fileURLWithPath: lines[1], isDirectory: true),
                              commonDirectory: URL(fileURLWithPath: lines[2], isDirectory: true))
    }
}
