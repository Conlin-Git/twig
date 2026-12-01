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

    public var conflictCount: Int {
        segments.reduce(0) { count, segment in
            if case .conflict = segment { return count + 1 }
            return count
        }
    }

    /// 解析 git 写入的冲突标记（支持 diff3 风格的 ||||||| 基线段，基线内容丢弃）。
    public static func parse(_ text: String) -> ConflictFile {
        var lines = text.components(separatedBy: "\n")
        let trailing = text.hasSuffix("\n")
        if trailing { lines.removeLast() }
        var segments: [ConflictSegment] = []
        var common: [String] = []
        var ours: [String] = [], theirs: [String] = []
        enum State { case common, ours, base, theirs }
        var state = State.common
        for line in lines {
            switch state {
            case .common:
                if line.hasPrefix("<<<<<<<") {
                    if !common.isEmpty { segments.append(.common(common)); common = [] }
                    state = .ours
                } else {
                    common.append(line)
                }
            case .ours:
                if line.hasPrefix("|||||||") { state = .base }
                else if line.hasPrefix("=======") { state = .theirs }
                else { ours.append(line) }
            case .base:
                if line.hasPrefix("=======") { state = .theirs }
            case .theirs:
                if line.hasPrefix(">>>>>>>") {
                    segments.append(.conflict(ours: ours, theirs: theirs))
                    ours = []; theirs = []
                    state = .common
                } else {
                    theirs.append(line)
                }
            }
        }
        // 标记不完整时按原文保留，避免丢内容。
        switch state {
        case .common: break
        case .ours, .base: common.append(contentsOf: ["<<<<<<<"] + ours)
        case .theirs: common.append(contentsOf: ["<<<<<<<"] + ours + ["======="] + theirs)
        }
        if !common.isEmpty { segments.append(.common(common)) }
        return ConflictFile(segments: segments, trailingNewline: trailing)
    }

    /// 按每个冲突块的选择拼出结果；选择为空的冲突块返回 nil（尚未解决）。
    /// 一个冲突块可以选两侧，按点选顺序拼接。
    public func resolved(_ choices: [Int: [ConflictSide]]) -> String? {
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
        return output.joined(separator: "\n") + (trailingNewline ? "\n" : "")
    }
}
