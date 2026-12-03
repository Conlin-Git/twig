import Foundation

private func nulFields(_ data: Data) -> [String] {
    data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
}

/// `git status --porcelain=v1 -z`
public enum StatusParser {
    public static func parse(_ data: Data) -> WorkingStatus {
        let fields = nulFields(data)
        var staged: [FileChange] = [], unstaged: [FileChange] = []
        var index = 0
        while index < fields.count {
            let entry = fields[index].utf8
            index += 1
            guard entry.count >= 4 else { continue }
            let x = Character(UnicodeScalar(entry[entry.startIndex]))
            let y = Character(UnicodeScalar(entry[entry.index(after: entry.startIndex)]))
            let path = String(decoding: entry.dropFirst(3), as: UTF8.self)
            var oldPath: String?
            if "RC".contains(x) || "RC".contains(y), index < fields.count {
                oldPath = fields[index]
                index += 1
            }
            if x == "!" { continue }
            if x == "?" {
                unstaged.append(FileChange(path: path, kind: .untracked, staged: false))
                continue
            }
            if x == "U" || y == "U" || (x == "A" && y == "A") || (x == "D" && y == "D") {
                unstaged.append(FileChange(path: path, kind: .conflicted, staged: false, conflictCode: String([x, y])))
                continue
            }
            if x != " " {
                staged.append(FileChange(path: path, oldPath: "RC".contains(x) ? oldPath : nil,
                                                kind: ChangeKind(code: x), staged: true))
            }
            if y != " " {
                unstaged.append(FileChange(path: path, oldPath: "RC".contains(y) ? oldPath : nil, kind: ChangeKind(code: y), staged: false))
            }
        }
        let order: (FileChange, FileChange) -> Bool = { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        staged.sort(by: order)
        unstaged.sort(by: order)
        return WorkingStatus(staged: staged, unstaged: unstaged)
    }
}

/// `git for-each-ref --format=RefParser.format refs/heads refs/remotes`
public enum RefParser {
    public static let format = "%(refname)%1f%(upstream:short)%1f%(upstream:track,nobracket)%1f%(HEAD)%1f%(objectname)"

    public static func parse(_ text: String) -> [BranchRef] {
        text.split(separator: "\n").compactMap { line -> BranchRef? in
            let fields = line.components(separatedBy: "\u{1f}")
            guard fields.count >= 5 else { return nil }
            let fullName = fields[0]
            if fullName.hasPrefix("refs/heads/") {
                let (ahead, behind, gone) = track(fields[2])
                return BranchRef(fullName: fullName, name: String(fullName.dropFirst("refs/heads/".count)),
                                 isRemote: false, remote: nil, upstream: fields[1].isEmpty ? nil : fields[1],
                                 ahead: ahead, behind: behind, upstreamGone: gone,
                                 isHead: fields[3] == "*", sha: fields[4])
            }
            if fullName.hasPrefix("refs/remotes/") {
                let name = String(fullName.dropFirst("refs/remotes/".count))
                guard !name.hasSuffix("/HEAD"), let slash = name.firstIndex(of: "/") else { return nil }
                return BranchRef(fullName: fullName, name: name, isRemote: true, remote: String(name[..<slash]),
                                 upstream: nil, ahead: 0, behind: 0, upstreamGone: false, isHead: false, sha: fields[4])
            }
            return nil
        }
    }

    static func track(_ text: String) -> (Int, Int, Bool) {
        if text == "gone" { return (0, 0, true) }
        var ahead = 0, behind = 0
        for part in text.components(separatedBy: ", ") {
            let pieces = part.split(separator: " ")
            guard pieces.count == 2, let value = Int(pieces[1]) else { continue }
            if pieces[0] == "ahead" { ahead = value }
            if pieces[0] == "behind" { behind = value }
        }
        return (ahead, behind, false)
    }
}

/// `git log -z --format=LogParser.format`
public enum LogParser {
    public static let format = "%H%x1f%P%x1f%an%x1f%ae%x1f%at%x1f%D%x1f%s%x1f%b"

    public static func parse(_ data: Data, remotes: Set<String>) -> [Commit] {
        nulFields(data).compactMap { record -> Commit? in
            let fields = record.trimmingCharacters(in: .newlines).components(separatedBy: "\u{1f}")
            guard fields.count >= 7, !fields[0].isEmpty else { return nil }
            return Commit(sha: fields[0],
                          parents: fields[1].split(separator: " ").map(String.init),
                          author: fields[2],
                          email: fields[3],
                          date: Date(timeIntervalSince1970: TimeInterval(fields[4]) ?? 0),
                          refs: refLabels(fields[5], remotes: remotes),
                          subject: fields[6],
                          hasBody: fields.count > 7 && !fields[7...].joined().trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    public static func refLabels(_ decoration: String, remotes: Set<String>) -> [RefLabel] {
        var labels: [RefLabel] = []
        for part in decoration.components(separatedBy: ", ") where !part.isEmpty {
            if part.hasPrefix("HEAD -> ") {
                labels.append(RefLabel(name: String(part.dropFirst("HEAD -> ".count)), kind: .head))
            } else if part == "HEAD" {
                labels.append(RefLabel(name: "HEAD", kind: .head))
            } else if part.hasPrefix("tag: ") {
                labels.append(RefLabel(name: String(part.dropFirst("tag: ".count)), kind: .tag))
            } else if let slash = part.firstIndex(of: "/"), remotes.contains(String(part[..<slash])) {
                if !part.hasSuffix("/HEAD") { labels.append(RefLabel(name: part, kind: .remote)) }
            } else {
                labels.append(RefLabel(name: part, kind: .local))
            }
        }
        return labels
    }
}

/// `git show --name-status -z`
public enum NameStatusParser {
    public static func parse(_ data: Data) -> [FileChange] {
        let fields = nulFields(data)
        var files: [FileChange] = []
        var index = 0
        while index < fields.count {
            let code = fields[index].trimmingCharacters(in: .newlines)
            index += 1
            guard let first = code.first, first.isLetter, index < fields.count else { continue }
            if first == "R" || first == "C" {
                guard index + 1 < fields.count else { break }
                files.append(FileChange(path: fields[index + 1], oldPath: fields[index], kind: ChangeKind(code: first), staged: true))
                index += 2
            } else {
                files.append(FileChange(path: fields[index], kind: ChangeKind(code: first), staged: true))
                index += 1
            }
        }
        return files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
}

public struct DiffLine: Identifiable, Hashable, Sendable {
    public enum Kind: Sendable { case hunk, context, added, removed, meta }
    public let id: Int
    public let kind: Kind
    public let oldNumber: Int?
    public let newNumber: Int?
    public let text: String
    /// 行内变化区间（字符偏移），用于高亮单词级改动。
    public var highlight: Range<Int>?
}

public enum DiffParser {
    public static let lineLimit = 30_000

    public static func parse(_ text: String) -> [DiffLine] {
        var lines: [DiffLine] = []
        var oldLine = 0, newLine = 0
        var inHunk = false
        var combined = false
        for raw in text.components(separatedBy: "\n") {
            if lines.count >= lineLimit {
                lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil,
                                      text: "Diff is too large, the rest is hidden."))
                break
            }
            let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            if line.hasPrefix("diff ") { inHunk = false; continue }
            if line.hasPrefix("@@") {
                inHunk = true
                combined = line.hasPrefix("@@@")
                let numbers = hunkStart(line)
                oldLine = numbers.0
                newLine = numbers.1
                lines.append(DiffLine(id: lines.count, kind: .hunk, oldNumber: nil, newNumber: nil, text: line))
                continue
            }
            if !inHunk {
                if line.hasPrefix("Binary files") {
                    lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil, text: "Binary file"))
                }
                continue
            }
            if line.hasPrefix("\\") {
                lines.append(DiffLine(id: lines.count, kind: .meta, oldNumber: nil, newNumber: nil, text: line))
                continue
            }
            if combined {
                let marks = line.prefix(2)
                let body = expandTabs(String(line.dropFirst(min(2, line.count))))
                if marks.contains("-") {
                    lines.append(DiffLine(id: lines.count, kind: .removed, oldNumber: nil, newNumber: nil, text: body))
                } else if marks.contains("+") {
                    lines.append(DiffLine(id: lines.count, kind: .added, oldNumber: nil, newNumber: newLine, text: body))
                    newLine += 1
                } else {
                    lines.append(DiffLine(id: lines.count, kind: .context, oldNumber: nil, newNumber: newLine, text: body))
                    newLine += 1
                }
                continue
            }
            guard let marker = line.first else {
                // 末尾空行
                continue
            }
            let body = expandTabs(String(line.dropFirst()))
            switch marker {
            case "+":
                lines.append(DiffLine(id: lines.count, kind: .added, oldNumber: nil, newNumber: newLine, text: body))
                newLine += 1
            case "-":
                lines.append(DiffLine(id: lines.count, kind: .removed, oldNumber: oldLine, newNumber: nil, text: body))
                oldLine += 1
            case " ":
                lines.append(DiffLine(id: lines.count, kind: .context, oldNumber: oldLine, newNumber: newLine, text: body))
                oldLine += 1
                newLine += 1
            default:
                inHunk = false
            }
        }
        highlightWordChanges(&lines)
        return lines
    }

    static func hunkStart(_ line: String) -> (Int, Int) {
        var old = 0, new = 0
        for token in line.split(separator: " ") {
            if token.hasPrefix("-"), old == 0 { old = Int(token.dropFirst().split(separator: ",").first ?? "") ?? 0 }
            if token.hasPrefix("+"), new == 0 { new = Int(token.dropFirst().split(separator: ",").first ?? "") ?? 0 }
        }
        return (old, new)
    }

    static func expandTabs(_ text: String) -> String {
        text.contains("\t") ? text.replacingOccurrences(of: "\t", with: "    ") : text
    }

    /// 同等数量的删除行紧跟新增行时逐行配对，标出公共前后缀之外的差异部分。
    static func highlightWordChanges(_ lines: inout [DiffLine]) {
        var index = 0
        while index < lines.count {
            guard lines[index].kind == .removed else { index += 1; continue }
            let removedStart = index
            while index < lines.count, lines[index].kind == .removed { index += 1 }
            let addedStart = index
            while index < lines.count, lines[index].kind == .added { index += 1 }
            let removedCount = addedStart - removedStart, addedCount = index - addedStart
            guard removedCount == addedCount, removedCount > 0 else { continue }
            for offset in 0..<removedCount {
                let old = Array(lines[removedStart + offset].text), new = Array(lines[addedStart + offset].text)
                var prefix = 0
                while prefix < old.count, prefix < new.count, old[prefix] == new[prefix] { prefix += 1 }
                var suffix = 0
                while suffix < old.count - prefix, suffix < new.count - prefix,
                      old[old.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
                guard prefix + suffix > 0 else { continue }
                if prefix < old.count - suffix { lines[removedStart + offset].highlight = prefix..<(old.count - suffix) }
                if prefix < new.count - suffix { lines[addedStart + offset].highlight = prefix..<(new.count - suffix) }
            }
        }
    }
}
