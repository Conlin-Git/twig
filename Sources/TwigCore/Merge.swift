import Foundation

/// Fork 的四种合并方式。
public enum MergeType: String, CaseIterable, Identifiable, Sendable {
    case `default`, noFastForward, squash, noCommit

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .default: "Default"
        case .noFastForward: "No Fast-Forward"
        case .squash: "Squash"
        case .noCommit: "Don't Commit"
        }
    }

    public var detail: String {
        switch self {
        case .default: "Fast-forward if possible"
        case .noFastForward: "Always create merge commit"
        case .squash: "Squash merge"
        case .noCommit: "Merge without commit"
        }
    }

    public var flag: String? {
        switch self {
        case .default: nil
        case .noFastForward: "--no-ff"
        case .squash: "--squash"
        case .noCommit: "--no-commit"
        }
    }

    /// `git merge` 参数（不含要合并的分支名）。
    public var arguments: [String] {
        switch self {
        case .default: ["merge", "--no-edit"]
        case .noFastForward: ["merge", "--no-edit", "--no-ff"]
        case .squash: ["merge", "--squash"]
        case .noCommit: ["merge", "--no-edit", "--no-commit", "--no-ff"]
        }
    }
}

public enum MergeMessage {
    /// 从 MERGE_MSG 第一行取被合并的分支名：
    /// Merge branch 'a' into b / Merge remote-tracking branch 'origin/a' / Merge commit 'sha' / Merge tag 'v1'
    public static func source(from message: String) -> String? {
        let first = message.split(separator: "\n", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard first.hasPrefix("Merge "), let open = first.firstIndex(of: "'") else { return nil }
        let rest = first[first.index(after: open)...]
        guard let close = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<close])
        return name.isEmpty ? nil : name
    }

    /// 拆成提交标题和说明。
    public static func split(_ message: String) -> (subject: String, description: String) {
        let lines = message.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n")
        let subject = lines.first ?? ""
        let description = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return (subject, description)
    }
}

/// 冲突文件的内容：公共部分与冲突块交替出现。
public enum ConflictSegment: Hashable, Sendable {
    case common([String])
    /// ours 为 HEAD 一侧（<<<<<<< 与 ======= 之间），theirs 为被合并一侧。
    case conflict(ours: [String], theirs: [String])
}

public enum ConflictSide: Hashable, Sendable { case ours, theirs }

public struct ConflictFile: Sendable {
    public let segments: [ConflictSegment]
    public let trailingNewline: Bool

    public let conflictCount: Int
    public let hasMalformedMarkers: Bool

    /// 仅识别独占一行的分隔符和 Git 的带标签标记。按 LF 字节切行，原样保留 CRLF。
    public static func parse(_ text: String, markerSize: Int = 7) -> ConflictFile {
        let trailing = text.utf8.last == 10
        var lines = text.utf8.split(separator: 10, omittingEmptySubsequences: false)
        if trailing { lines.removeLast() }
        var segments: [ConflictSegment] = []
        var common: [String] = [], ours: [String] = [], theirs: [String] = []
        enum State { case common, ours, base, theirs }
        var state = State.common
        var count = 0
        func malformed() -> ConflictFile {
            ConflictFile(segments: [.common(lines.map { String(decoding: $0, as: UTF8.self) })],
                         trailingNewline: trailing, conflictCount: 0, hasMalformedMarkers: true)
        }
        for bytes in lines {
            let line = String(decoding: bytes, as: UTF8.self)
            let body = bytes.last == 13 ? bytes.dropLast() : bytes[...]
            let mark = body.first
            if let mark, [60, 62, 61, 124].contains(mark),
               markerSize > 0, body.prefix(while: { $0 == mark }).count == markerSize {
                let rest = body.dropFirst(markerSize)
                if rest.isEmpty || (mark != 61 && rest.first == 32) {
                    switch (state, mark) {
                    case (.common, 60):
                        if !common.isEmpty { segments.append(.common(common)); common = [] }
                        state = .ours
                    case (.ours, 124): state = .base
                    case (.ours, 61), (.base, 61): state = .theirs
                    case (.theirs, 62):
                        segments.append(.conflict(ours: ours, theirs: theirs))
                        ours = []; theirs = []; state = .common; count += 1
                    case (.common, _): common.append(line)
                    default: return malformed()
                    }
                    continue
                }
            }
            switch state {
            case .common: common.append(line)
            case .ours: ours.append(line)
            case .theirs: theirs.append(line)
            case .base: break
            }
        }
        guard state == .common else { return malformed() }
        if !common.isEmpty { segments.append(.common(common)) }
        return ConflictFile(segments: segments, trailingNewline: trailing, conflictCount: count, hasMalformedMarkers: false)
    }

    /// 按每个冲突块的选择拼出结果；选择为空的冲突块返回 nil（尚未解决）。
    /// 一个冲突块可以选两侧，按点选顺序拼接。
    public func resolved(_ choices: [Int: [ConflictSide]]) -> String? {
        guard !hasMalformedMarkers else { return nil }
        var output: [String] = []
        var index = 0
        for segment in segments {
            switch segment {
            case .common(let lines):
                output += lines
            case .conflict(let ours, let theirs):
                guard let sides = choices[index], !sides.isEmpty else { return nil }
                for side in sides { output += side == .ours ? ours : theirs }
                index += 1
            }
        }
        return output.joined(separator: "\n") + (trailingNewline && !output.isEmpty ? "\n" : "")
    }
}

/// 对话框打开期间，终端或其他标签页可能已经解决、重开或编辑了同一冲突。
public struct ConflictDocument: Sendable {
    public let file: ConflictFile
    private let path: String
    private let original: Data
    private let index: Data

    private static func error(_ message: String) -> NSError {
        NSError(domain: "Twig.Conflict", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    private static func stages(for path: String, in directory: URL) async throws -> Data {
        let data = try await Git.run(["--literal-pathspecs", "ls-files", "--unmerged", "-z", "--", path],
                                     in: directory, readOnly: true).data
        let records = data.split(separator: 0)
        guard !records.isEmpty, records.allSatisfy({ record in
            guard let tab = record.firstIndex(of: 9) else { return false }
            return record.suffix(from: record.index(after: tab)).elementsEqual(path.utf8)
        }) else { throw error("This path is no longer an unresolved file. Refresh and try again.") }
        return data
    }

    private static func contents(at url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else {
            throw error("Only regular text files can be merged here.")
        }
        return try Data(contentsOf: url)
    }

    public static func load(path: String, in directory: URL) async throws -> Self {
        let index = try await stages(for: path, in: directory)
        let attr = try await Git.run(["check-attr", "-z", "conflict-marker-size", "--", path], in: directory, readOnly: true)
        let size = attr.data.split(separator: 0).last.flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 7
        let data = try contents(at: directory.appendingPathComponent(path))
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw error("This file can't be merged here (not UTF-8 text).")
        }
        let file = ConflictFile.parse(text, markerSize: size > 0 ? size : 7)
        guard !file.hasMalformedMarkers else { throw error("Incomplete or unexpected conflict markers. Check the file before resolving it.") }
        guard file.conflictCount > 0 else { throw error("No conflict markers found in this file.") }
        return Self(file: file, path: path, original: data, index: index)
    }

    public func save(choices: [Int: [ConflictSide]], in directory: URL) async throws {
        let url = directory.appendingPathComponent(path)
        guard let text = file.resolved(choices) else { throw Self.error("Choose a side for every conflict first.") }
        guard try await Self.stages(for: path, in: directory) == index, try Self.contents(at: url) == original else {
            throw Self.error("The file or its conflict stages changed. Reopen the merge tool before resolving it.")
        }
        try Data(text.utf8).write(to: url, options: .atomic)
        try await Git.run(["--literal-pathspecs", "add", "--", path], in: directory)
    }

    public static func resolve(path: String, using side: ConflictSide, in directory: URL) async throws {
        let index = try await stages(for: path, in: directory)
        let stage = side == .ours ? "2" : "3"
        let present = index.split(separator: 0).contains { record in
            let header = record.prefix(while: { $0 != 9 })
            return header.split(separator: 32).last.map { $0.elementsEqual(stage.utf8) } == true
        }
        if present {
            try await Git.run(["--literal-pathspecs", "checkout", side == .ours ? "--ours" : "--theirs", "--", path], in: directory)
            try await Git.run(["--literal-pathspecs", "add", "--", path], in: directory)
        } else {
            try await Git.run(["--literal-pathspecs", "rm", "-q", "--", path], in: directory)
        }
    }
}
