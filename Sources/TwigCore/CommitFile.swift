import Foundation

/// ls-tree 的对象 ID 固定了一次提交的内容，读 blob 时无需打开工作区路径。
public struct CommitFile: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case tree, blob, commit }
    public enum Contents: Equatable, Sendable { case text(String), binary, large, submodule }
    public let id: Data
    public var name: String { String(decoding: id, as: UTF8.self) }
    public let object: String
    public let kind: Kind

    public static func entries(tree: String, path: String? = nil, in directory: URL) async throws -> [Self] {
        let args = ["--literal-pathspecs", "ls-tree", "-z", tree, "--"] + (path.map { [$0] } ?? [])
        let data = try await Git.run(args, in: directory, readOnly: true).data
        return data.split(separator: 0).compactMap { entry -> Self? in
            guard let tab = entry.firstIndex(of: 9) else { return nil }
            let fields = entry[..<tab].split(separator: 32)
            guard fields.count == 3, let kind = Kind(rawValue: String(decoding: fields[1], as: UTF8.self)) else { return nil }
            return Self(id: Data(entry[entry.index(after: tab)...]), object: String(decoding: fields[2], as: UTF8.self), kind: kind)
        }
    }

    public func contents(in directory: URL) async throws -> (body: Contents, size: Int?) {
        if kind == .commit { return (.submodule, nil) }
        // 展开目录只读取树对象。选择文件后才访问它的 blob，避免部分克隆为列文件名就拉取整个目录。
        let output = try await Git.run(["cat-file", "-s", object], in: directory, readOnly: true)
        let size = Int(output.text.trimmingCharacters(in: .newlines))
        guard kind == .blob, let size, size <= 1_048_576 else { return (.large, size) }
        let data = try await Git.run(["cat-file", "blob", object], in: directory, readOnly: true).data
        guard !data.contains(0), let text = String(data: data, encoding: .utf8) else { return (.binary, size) }
        return (.text(text), size)
    }

}
