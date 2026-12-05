import Foundation

public enum RepositorySetup: Sendable {
    case create(initialBranch: String)
    case clone(source: String, includeSubmodules: Bool)

    public static func suggestedName(for source: String) -> String {
        let trimmed = source.trimmingCharacters(in: .whitespacesAndNewlines)
        let path = URLComponents(string: trimmed).flatMap { $0.host == nil ? nil : $0.path } ?? trimmed
        guard let component = path.split(whereSeparator: { $0 == "/" || $0 == ":" }).last else { return "" }
        let name = String(component)
        return name.hasSuffix(".git") ? String(name.dropLast(4)) : name
    }

    public static func validFolderName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            ![".", "..", ".git"].contains(name.lowercased()) &&
            !name.contains("/") && !name.contains("\0")
    }

    public func run(in parent: URL, folderName: String) async throws -> URL {
        let fm = FileManager.default
        guard Self.validFolderName(folderName) else { throw SetupError.invalidName }
        let destination = parent.appendingPathComponent(folderName, isDirectory: true)
        guard !fm.fileExists(atPath: destination.path) else { throw SetupError.folderExists(destination.path) }
        let temporary = parent.appendingPathComponent(".twig-setup-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: temporary) }

        switch self {
        case .create(let initialBranch):
            let branch = initialBranch.trimmingCharacters(in: .whitespacesAndNewlines)
            try await Git.run(branch.isEmpty ? ["init"] : ["init", "--initial-branch=" + branch], in: temporary)
        case .clone(let source, let includeSubmodules):
            let source = (source.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
            guard !source.isEmpty else { throw SetupError.missingSource }
            let options = includeSubmodules ? ["--recurse-submodules"] : []
            try await Git.run(["clone"] + options + ["--", source, temporary.path], in: parent)
        }

        // Only publish a finished worktree. A failed clone can be retried with the same destination.
        try fm.moveItem(at: temporary, to: destination)
        return destination
    }

    private enum SetupError: LocalizedError {
        case invalidName, missingSource, folderExists(String)

        var errorDescription: String? {
            switch self {
            case .invalidName: "Enter a valid folder name."
            case .missingSource: "Enter a repository URL or local path."
            case .folderExists(let path): "A file or folder already exists at \(path). Choose another name."
            }
        }
    }
}
