import Foundation

public struct RevisionComparison: Sendable {
    public let base: String
    public let tip: String
    public let files: [FileChange]

    public static func load(from base: String, to tip: String, in directory: URL) async throws -> Self {
        async let left = resolve(base, in: directory)
        async let right = resolve(tip, in: directory)
        let (base, tip) = try await (left, right)
        let data = try await Git.run(["diff", "--name-status", "-z", "-M", "--no-ext-diff", base, tip, "--"],
                                     in: directory, readOnly: true).data
        return Self(base: base, tip: tip, files: NameStatusParser.parse(data))
    }

    private static func resolve(_ revision: String, in directory: URL) async throws -> String {
        guard !revision.isEmpty, !revision.utf8.contains(0) else {
            throw GitError(command: "rev-parse", status: 1, output: "Enter a commit, branch, or tag.")
        }
        return try await Git.run(["rev-parse", "--verify", "--end-of-options", revision + "^{commit}"],
                                 in: directory, readOnly: true).text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public struct ReflogEntry: Identifiable, Equatable, Sendable {
    public let id: Int
    public let sha: String
    public let date: Date?
    public let author: String
    public let action: String

    public static func page(offset: Int, count: Int, in directory: URL) async throws -> [Self] {
        guard offset >= 0, count > 0 else { return [] }
        let data = try await Git.run(["reflog", "show", "--skip=\(offset)", "-n", String(count), "--date=unix",
                                      "--no-show-signature", "-z", "--format=%H%x00%gD%x00%gn%x00%gs", "HEAD", "--"],
                                     in: directory, readOnly: true).data
        let parts = data.split(separator: 0, omittingEmptySubsequences: false)
        return stride(from: 0, to: max(0, parts.count - 3), by: 4).map { index in
            let selector = String(decoding: parts[index + 1], as: UTF8.self)
            let time = selector.components(separatedBy: "@{").last?.dropLast()
            return Self(id: offset + index / 4, sha: String(decoding: parts[index], as: UTF8.self),
                        date: time.flatMap { TimeInterval($0) }.map(Date.init(timeIntervalSince1970:)),
                        author: String(decoding: parts[index + 2], as: UTF8.self),
                        action: String(decoding: parts[index + 3], as: UTF8.self))
        }
    }
}
