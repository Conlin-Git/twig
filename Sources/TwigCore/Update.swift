import Foundation

/// 点分版本号，如 1.2.10；可带 v 前缀。
public struct AppVersion: Comparable, CustomStringConvertible, Sendable {
    public let components: [Int]

    public init?(_ string: String) {
        var text = string.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("v") || text.hasPrefix("V") { text.removeFirst() }
        let parts = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        components = parts.map { $0! }
    }

    public var description: String { components.map(String.init).joined(separator: ".") }

    public static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        let count = max(lhs.components.count, rhs.components.count)
        for index in 0..<count {
            let a = index < lhs.components.count ? lhs.components[index] : 0
            let b = index < rhs.components.count ? rhs.components[index] : 0
            if a != b { return a < b }
        }
        return false
    }

    public static func == (lhs: AppVersion, rhs: AppVersion) -> Bool { !(lhs < rhs) && !(rhs < lhs) }
}

/// GitHub `releases/latest` 响应中用到的字段。
public struct ReleaseInfo: Decodable, Sendable {
    public struct Asset: Decodable, Sendable {
        public let name: String
        public let browserDownloadUrl: URL
    }

    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlUrl: URL
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [Asset]

    public var version: AppVersion? { AppVersion(tagName) }

    /// 安装包：名为 Twig*.zip 的资源。
    public var archive: Asset? {
        assets.first { $0.name.hasPrefix("Twig") && $0.name.hasSuffix(".zip") }
    }

    public static func decode(_ data: Data) throws -> ReleaseInfo {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(ReleaseInfo.self, from: data)
    }

    /// 仅在正式版本且高于当前版本时视为可更新。
    public func isNewer(than current: String) -> Bool {
        guard !draft, !prerelease, let latest = version, let installed = AppVersion(current) else { return false }
        return latest > installed
    }
}
