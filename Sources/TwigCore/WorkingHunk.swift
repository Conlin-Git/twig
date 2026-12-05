import Foundation

/// An exact preview snapshot and the changed lines to move between worktree and index.
public struct WorkingPatch: Sendable {
    private struct Part: Sendable {
        let original: Data
        // Row offsets start at zero for the heading. Nil requests the complete hunk.
        let selected: Set<Int>?
    }
    private let parts: [Part]
    public let lineCount: Int?

    public init?(heading: Int, in lines: [DiffLine]) {
        guard lines.indices.contains(heading), lines[heading].kind == .hunk,
              lines.last?.isPreviewLimit != true else { return nil }
        let end = lines[(heading + 1)...].firstIndex { $0.kind == .hunk } ?? lines.endIndex
        parts = [Part(original: Self.bytes(lines[heading..<end]), selected: nil)]
        lineCount = nil
    }

    public init?(lineIDs: Set<Int>, in lines: [DiffLine]) {
        guard !lineIDs.isEmpty, lines.last?.isPreviewLimit != true else { return nil }
        var chosen: [Part] = []
        var start = lines.startIndex
        var count = 0
        while start < lines.endIndex {
            guard lines[start].kind == .hunk else { start += 1; continue }
            let end = lines[(start + 1)...].firstIndex { $0.kind == .hunk } ?? lines.endIndex
            let offsets = Set((start..<end).compactMap { index -> Int? in
                let line = lines[index]
                return (line.kind == .added || line.kind == .removed) && lineIDs.contains(line.id) ? index - start : nil
            })
            if !offsets.isEmpty {
                chosen.append(Part(original: Self.bytes(lines[start..<end]), selected: offsets))
                count += offsets.count
            }
            start = end
        }
        guard count == lineIDs.count else { return nil }
        parts = chosen
        lineCount = count
    }

    private static func bytes(_ lines: ArraySlice<DiffLine>) -> Data {
        var patch = ""
        for line in lines {
            switch line.kind {
            case .added: patch += "+"
            case .removed: patch += "-"
            case .context: patch += " "
            case .hunk, .meta: break
            }
            patch += line.tabbedText ?? line.text
            if line.hasCarriageReturn { patch += "\r" }
            patch += "\n"
        }
        return Data(patch.utf8)
    }

    /// Compare the complete parent hunk before applying even one selected line.
    fileprivate func patch(from data: Data, file: FileChange, reverse: Bool) throws -> String {
        let lines = data.split(separator: 10, omittingEmptySubsequences: false)
        guard let first = lines.firstIndex(where: { $0.starts(with: "@@ ".utf8) }),
              first >= 2, lines[first - 2].starts(with: "--- ".utf8),
              lines[first - 1].starts(with: "+++ ".utf8) else { throw HunkError.changed }
        var result = Data()
        if file.kind == .modified {
            for header in lines[(first - 2)..<first] { result.append(header); result.append(10) }
        } else {
            let changed = lines[first...].filter { $0.first == 43 || $0.first == 45 }.count
            let complete = lineCount == nil || lineCount == changed
            let oldAbsent = file.kind != .deleted && (!reverse || complete)
            let newAbsent = file.kind == .deleted && (reverse || complete)
            let old = Self.quote("a/" + file.path), new = Self.quote("b/" + file.path)
            result.append(contentsOf: "diff --git \(old) \(new)\n".utf8)
            if oldAbsent || newAbsent {
                let prefix = oldAbsent ? "new file mode " : "deleted file mode "
                guard let mode = lines[..<first].first(where: { $0.starts(with: prefix.utf8) }) else { throw HunkError.changed }
                result.append(mode)
                result.append(10)
            }
            result.append(contentsOf: "--- \(oldAbsent ? "/dev/null" : old)\n+++ \(newAbsent ? "/dev/null" : new)\n".utf8)
        }
        var start = first, partIndex = 0, appliedDelta = 0
        while start < lines.count, partIndex < parts.count {
            let end = lines[(start + 1)...].firstIndex { $0.starts(with: "@@ ".utf8) } ?? lines.count
            let upper = end == lines.count ? data.endIndex : lines[end].startIndex
            let part = parts[partIndex]
            if data[lines[start].startIndex..<upper].elementsEqual(part.original) {
                if let offsets = part.selected {
                    try Self.appendPartial(lines[start..<end], selected: offsets, reverse: reverse,
                                           delta: &appliedDelta, to: &result)
                } else { result.append(part.original) }
                partIndex += 1
            }
            start = end
        }
        guard partIndex == parts.count, let patch = String(data: result, encoding: .utf8) else { throw HunkError.changed }
        return patch
    }

    private static func quote(_ path: String) -> String {
        let body = path.utf8.map { byte in
            switch byte {
            case 34: return "\\\""
            case 92: return "\\\\"
            case 32...126: return String(UnicodeScalar(byte))
            default: return String(format: "\\%03o", byte)
            }
        }.joined()
        return "\"" + body + "\""
    }

    // The source side is the old file when staging and the new file when unstaging.
    // Keep unselected source lines as context and omit unselected destination lines.
    private static func appendPartial(_ lines: ArraySlice<Data>, selected: Set<Int>, reverse: Bool,
                                      delta: inout Int, to result: inout Data) throws {
        guard let header = lines.first else { throw HunkError.changed }
        let fields = String(decoding: header, as: UTF8.self).split(separator: " ")
        guard fields.count >= 3 else { throw HunkError.changed }
        let range = fields[reverse ? 2 : 1].dropFirst().split(separator: ",")
        guard let first = range.first, let start = Int(first) else { throw HunkError.changed }
        // Unified ranges encode an empty side at the preceding line, including line 0.
        let boundary = start - (range.last == "0" && range.count == 2 ? 0 : 1)
        var oldCount = 0, newCount = 0
        var included = false
        var body = Data()
        for (index, line) in lines.enumerated().dropFirst() {
            guard let marker = line.first else { continue }
            if marker == 92 { // The preceding line has no trailing newline.
                if included { body.append(line); body.append(10) }
                continue
            }
            included = true
            var output = marker
            if marker != 32 && !selected.contains(index) {
                if marker == (reverse ? 45 : 43) { included = false; continue }
                output = 32
            }
            if output != 43 { oldCount += 1 }
            if output != 45 { newCount += 1 }
            body.append(output)
            body.append(line.dropFirst())
            body.append(10)
        }
        let oldStart = boundary + (reverse ? delta : 0) + (oldCount == 0 ? 0 : 1)
        let newStart = boundary + (reverse ? 0 : delta) + (newCount == 0 ? 0 : 1)
        result.append(contentsOf: "@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\n".utf8)
        result.append(body)
        delta += reverse ? oldCount - newCount : newCount - oldCount
    }
}

private enum HunkError: LocalizedError {
    case changed
    var errorDescription: String? {
        "This hunk no longer matches the file. Review the refreshed diff and try again."
    }
}

extension FileDiffSource {
    public var supportsHunkTransfer: Bool { scope == .changes && [.modified, .added, .deleted, .untracked].contains(file.kind) }

    public func patchText(_ hunk: WorkingPatch, options: DiffDisplayOptions, reverse: Bool = false) async throws -> String {
        guard !options.ignoreWhitespace, [.modified, .untracked, .added, .deleted].contains(file.kind) else { throw HunkError.changed }
        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let output = temporary.appendingPathComponent("selected.diff")
        try await writeSelectionDiff(to: output, options: options)
        let handle = try FileHandle(forReadingFrom: output)
        defer { try? handle.close() }
        // The visible preview has a byte cap. A file that grew since selection cannot trigger an unbounded allocation.
        let data = try handle.read(upToCount: DiffParser.byteLimit + 1) ?? Data()
        guard data.count <= DiffParser.byteLimit else { throw HunkError.changed }
        return try hunk.patch(from: data, file: file, reverse: reverse)
    }

    public func transfer(_ hunk: WorkingPatch, options: DiffDisplayOptions) async throws {
        guard supportsHunkTransfer else { throw HunkError.changed }
        try await apply(hunk, options: options, cached: true)
    }

    public func discard(_ hunk: WorkingPatch, options: DiffDisplayOptions) async throws {
        guard supportsHunkTransfer, !file.staged else { throw HunkError.changed }
        if file.kind == .untracked {
            let indexed = try await Git.run(["--literal-pathspecs", "ls-files", "-z", "--", file.path], in: directory, readOnly: true)
            guard indexed.data.isEmpty else { throw HunkError.changed }
        }
        try await apply(hunk, options: options, cached: false)
    }

    private func apply(_ hunk: WorkingPatch, options: DiffDisplayOptions, cached: Bool) async throws {
        let reverse = !cached || file.staged
        let patch = try await patchText(hunk, options: options, reverse: reverse)
        var apply = ["apply", "-p1", "--whitespace=nowarn"]
        if cached { apply.append("--cached") }
        if reverse { apply.append("--reverse") }
        if !options.entireFile {
            let context: Int
            if let configured = options.context { context = configured } else { context = await defaultContext() }
            if context == 0 { apply.append("--unidiff-zero") }
        }
        try await Git.run(apply + ["-"], in: directory, input: patch)
    }
}
