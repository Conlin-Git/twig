import CoreGraphics
import Foundation

public enum RepositoryInspection {
    public struct Contributor: Identifiable, Sendable {
        public let name: String
        public let count: Int
        public var id: String { name }
    }

    public struct Statistics: Sendable {
        public let contributors: [Contributor]
        public let commits, branches, tags: Int
        public let looseObjects, packedObjects: Int
        public let objectBytes: Int64
    }

    public static func statistics(in directory: URL) async throws -> Statistics {
        async let authors = Git.run(["shortlog", "--all", "-sne"], in: directory, readOnly: true)
        async let objects = Git.run(["count-objects", "-v"], in: directory, readOnly: true)
        async let refs = Git.run(["for-each-ref", "--format=%(refname)", "refs/heads", "refs/tags"], in: directory, readOnly: true)
        let contributors = try await authors.text.split(separator: "\n").compactMap { line -> Contributor? in
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let count = Int(parts[0].trimmingCharacters(in: .whitespaces)) else { return nil }
            return Contributor(name: String(parts[1]), count: count)
        }
        let names = try await refs.text.split(separator: "\n")
        var counts: [String: Int] = [:]
        for line in try await objects.text.split(separator: "\n") {
            let parts = line.components(separatedBy: ": ")
            if parts.count == 2, let n = Int(parts[1]) { counts[parts[0]] = n }
        }
        return Statistics(contributors: contributors, commits: contributors.reduce(0) { $0 + $1.count },
                          branches: names.filter { $0.hasPrefix("refs/heads/") }.count,
                          tags: names.filter { $0.hasPrefix("refs/tags/") }.count,
                          looseObjects: counts["count"] ?? 0, packedObjects: counts["in-pack"] ?? 0,
                          objectBytes: Int64((counts["size"] ?? 0) + (counts["size-pack"] ?? 0)) * 1024)
    }

    public struct TreeEntry: Identifiable, Sendable {
        public let name: String
        public let isDirectory: Bool
        public let bytes: Int64
        public let files: Int
        public var id: String { name }
    }

    /// 统计提交的 blob 大小。子目录按需读取，Git 路径通过 NUL 拆分，保留制表符和换行。
    public static func tree(revision: String, path: [String] = [], in directory: URL) async throws -> [TreeEntry] {
        let tree = revision + ":" + path.joined(separator: "/")
        let output = try await Git.run(["ls-tree", "-r", "-l", "-z", "--full-tree", "--end-of-options", tree], in: directory, readOnly: true)
        var children: [String: (directory: Bool, bytes: Int64, files: Int)] = [:]
        for row in output.data.split(separator: 0) {
            guard let tab = row.firstIndex(of: 9) else { continue }
            let header = row[..<tab].split(separator: 32)
            guard header.count == 4 else { continue }
            let file = row[row.index(after: tab)...]
            let name = String(decoding: file.prefix(while: { $0 != 47 }), as: UTF8.self)
            let size = Int64(String(decoding: header[3], as: UTF8.self)) ?? 0
            var current = children[name] ?? (directory: file.contains(47), bytes: 0, files: 0)
            current.bytes += size
            current.files += 1
            children[name] = current
        }
        return children.map { TreeEntry(name: $0.key, isDirectory: $0.value.directory, bytes: $0.value.bytes, files: $0.value.files) }
            .sorted { $0.bytes == $1.bytes ? $0.name < $1.name : $0.bytes > $1.bytes }
    }

    /// 每个矩形的面积与字节数成正比。输入顺序稳定，大项先放置。
    public static func rectangles(weights: [Int64], in bounds: CGRect) -> [CGRect] {
        var result = Array(repeating: CGRect.zero, count: weights.count)
        let indices = weights.indices.filter { weights[$0] > 0 }
        func split(_ items: ArraySlice<Int>, total: Double, bounds: CGRect) {
            guard let first = items.first else { return }
            if items.count == 1 { result[first] = bounds; return }
            var count = 1, sum = Double(weights[first])
            for i in items.dropFirst().dropLast() {
                let next = sum + Double(weights[i])
                if abs(next - total / 2) > abs(sum - total / 2) { break }
                sum = next
                count += 1
            }
            let vertical = bounds.width >= bounds.height
            let parts = bounds.divided(atDistance: (vertical ? bounds.width : bounds.height) * sum / total,
                                       from: vertical ? .minXEdge : .minYEdge)
            split(items.prefix(count), total: sum, bounds: parts.slice)
            split(items.dropFirst(count), total: total - sum, bounds: parts.remainder)
        }
        split(indices[...], total: indices.reduce(0) { $0 + Double(weights[$1]) }, bounds: bounds)
        return result
    }

    public struct Measurement: Identifiable, Sendable {
        public let command: [String]
        public let milliseconds: [Double]
        public var id: String { command.joined(separator: " ") }
    }

    public static func measure(in directory: URL) async throws -> [Measurement] {
        let commands = [
            ["status", "--porcelain=v1", "-z", "--untracked-files=all"],
            ["for-each-ref", "--format=%(refname)"],
            ["log", "--all", "-n", "3000", "--format=%H"],
            ["count-objects", "-v"]
        ]
        var results: [Measurement] = []
        for command in commands {
            var times: [Double] = []
            for _ in 0..<3 {
                try Task.checkCancellation()
                let start = ContinuousClock.now
                try await Git.run(command, in: directory, readOnly: true)
                let duration = start.duration(to: .now).components
                times.append(Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15)
            }
            results.append(Measurement(command: command, milliseconds: times))
        }
        return results
    }

    public static func head(in directory: URL) async throws -> String? {
        let output = try await Git.run(["rev-parse", "--verify", "-q", "HEAD^{commit}"], in: directory, readOnly: true, allowedStatus: [0, 1])
        return output.status == 0 ? output.text.trimmingCharacters(in: .newlines) : nil
    }
}
