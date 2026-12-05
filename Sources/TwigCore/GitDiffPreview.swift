import Darwin
import Foundation

extension Git {
    /// 仅预览可以提前停止，补丁导出与写操作使用完整输出。
    public static func diffPreview(_ arguments: [String], in directory: URL,
                                   allowedStatus: Set<Int32> = [0]) async throws -> [DiffLine] {
        let request = PreviewRequest()
        return try await withTaskCancellationHandler {
            let lines: [DiffLine] = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try request.read(arguments, in: directory, allowedStatus: allowedStatus)
                    })
                }
            }
            try Task.checkCancellation()
            return lines
        } onCancel: {
            request.cancel()
        }
    }
}

private final class PreviewRequest: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var child: Process?

    func cancel() {
        lock.withLock {
            cancelled = true
            if let child, child.isRunning { child.terminate() }
        }
    }

    private func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func read(_ arguments: [String], in directory: URL, allowedStatus: Set<Int32>) throws -> [DiffLine] {
        try checkCancellation()
        let process = Git.configuredProcess(arguments, in: directory, readOnly: true)
        let output = Pipe(), error = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        try process.run()
        defer {
            lock.withLock { child = nil }
            try? output.fileHandleForReading.close()
            try? error.fileHandleForReading.close()
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
        }
        lock.withLock { child = process }
        var parser = DiffPreviewParser()
        var diagnostics = Data()
        var buffer = [UInt8](repeating: 0, count: 32 * 1024)
        var sources = [output, error].map { pollfd(fd: $0.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0) }
        // 同时读取两个管道。即使 Git 启动的工具还持有写端，取消时也不用等到 EOF。
        while sources.contains(where: { $0.fd >= 0 }), !parser.truncated {
            try checkCancellation()
            let ready = poll(&sources, nfds_t(sources.count), 100)
            if ready < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            for i in sources.indices where sources[i].revents != 0 {
                let length = Darwin.read(sources[i].fd, &buffer, buffer.count)
                if length < 0 {
                    if errno == EINTR { continue }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                } else if length == 0 {
                    sources[i].fd = -1
                } else if i == 0 {
                    buffer.withUnsafeBufferPointer { parser.consume(UnsafeBufferPointer(rebasing: $0.prefix(length))) }
                } else {
                    diagnostics.append(contentsOf: buffer.prefix(min(length, 16 * 1024 - diagnostics.count)))
                }
            }
        }
        try checkCancellation()
        if !parser.truncated {
            process.waitUntilExit()
            try checkCancellation()
            guard allowedStatus.contains(process.terminationStatus) else {
                throw GitError(command: arguments.first ?? "", status: process.terminationStatus,
                               output: String(decoding: diagnostics, as: UTF8.self))
            }
        }
        return parser.finish()
    }
}

/// 预览和完整导出共用同一文件、提交、Git 参数与退出码约定。
public struct FileDiffSource: Equatable, Sendable {
    public enum Scope: Equatable, Sendable { case changes, commit(String), compare(String), revisions(base: String, tip: String) }
    public let file: FileChange
    public let scope: Scope
    public let directory: URL

    public init(_ file: FileChange, scope: Scope, in directory: URL) {
        self.file = file
        self.scope = scope
        self.directory = directory
    }

    private var defaultArguments: [String] {
        let paths = [file.oldPath, file.path].compactMap { $0 }
        switch scope {
        case .changes:
            if file.kind == .untracked {
                return ["--literal-pathspecs", "diff", "--no-ext-diff", "--no-index", "--", "/dev/null", file.path]
            }
            if file.staged { return ["--literal-pathspecs", "diff", "--cached", "--no-ext-diff", "-M", "--"] + paths }
            return ["--literal-pathspecs", "diff", "--no-ext-diff", "--", file.path]
        case .commit(let sha):
            return ["--literal-pathspecs", "show", "--format=", "--no-ext-diff", "-M", "--diff-merges=first-parent", sha, "--"] + paths
        case .compare(let sha):
            return GitCommand.diffFile(base: sha, paths: paths)
        case .revisions(let base, let tip):
            return ["--literal-pathspecs", "diff", "--no-ext-diff", "-M", base, tip, "--"] + paths
        }
    }

    private var allowedStatus: Set<Int32> { scope == .changes && file.kind == .untracked ? [0, 1] : [0] }

    private func arguments(_ options: DiffDisplayOptions) -> [String] {
        var args = defaultArguments
        args.insert(contentsOf: options.arguments, at: 2)
        return args
    }

    func writeSelectionDiff(to url: URL, options: DiffDisplayOptions) async throws {
        var args = arguments(options)
        args.insert(contentsOf: ["--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "--output=" + url.path], at: 2)
        try await Git.run(args, in: directory, readOnly: true, allowedStatus: allowedStatus)
    }

    func previewForLineMapping() async throws -> [DiffLine] {
        try await Git.diffPreview(arguments(.init(context: 0)), in: directory, allowedStatus: allowedStatus)
    }

    public func preview(options: DiffDisplayOptions = .init()) async -> [DiffLine] {
        (try? await Git.diffPreview(arguments(options), in: directory, allowedStatus: allowedStatus)) ?? []
    }

    public func defaultContext() async -> Int {
        let value = try? await Git.run(["config", "--int", "--get", "diff.context"], in: directory, readOnly: true)
        return value.flatMap { Int($0.text.trimmingCharacters(in: .whitespacesAndNewlines)) }.map { max(0, $0) } ?? 3
    }

    public func save(to destination: URL, options: DiffDisplayOptions = .init()) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try self.write(to: destination, options: options) })
            }
        }
    }

    private func write(to destination: URL, options: DiffDisplayOptions) throws {
        // Git 直接写入同一卷的临时文件，只有完整成功才替换目标。
        var template = Array(destination.deletingLastPathComponent().appendingPathComponent(".twig-diff.XXXXXX").path.utf8CString)
        let descriptor = mkstemp(&template)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let temporary = String(cString: template)
        defer { unlink(temporary) }
        let output = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let process = Git.configuredProcess(arguments(options), in: directory, readOnly: true)
        let error = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        try process.run()
        var diagnostics = Data()
        while true {
            let chunk = error.fileHandleForReading.availableData
            if chunk.isEmpty { break }
            diagnostics.append(chunk.prefix(16 * 1024 - diagnostics.count))
        }
        process.waitUntilExit()
        guard allowedStatus.contains(process.terminationStatus) else {
            throw GitError(command: "diff", status: process.terminationStatus, output: String(decoding: diagnostics, as: UTF8.self))
        }
        // --no-index 在文件已消失时也可能返回 1；选中的改动也可能刚被提交或撤销。
        // 导出由截断预览发起，空输出应提示用户刷新，不能拿它替换已有文件。
        guard try output.offset() > 0 else {
            let detail = String(decoding: diagnostics, as: UTF8.self)
            throw GitError(command: "diff", status: process.terminationStatus,
                           output: detail.isEmpty ? "There is no longer a diff for this file. Refresh and try again." : detail)
        }
        try output.synchronize()
        try output.close()
        guard rename(temporary, destination.path) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}

public struct DiffDisplayOptions: Equatable, Sendable {
    public var ignoreWhitespace: Bool
    public var context: Int?
    public var entireFile: Bool

    public init(ignoreWhitespace: Bool = false, context: Int? = nil, entireFile: Bool = false) {
        self.ignoreWhitespace = ignoreWhitespace
        self.context = context
        self.entireFile = entireFile
    }

    var arguments: [String] {
        let visible = entireFile ? Int(Int32.max) : context
        return (ignoreWhitespace ? ["--ignore-all-space"] : []) + (visible.map { ["--unified=\(max(0, $0))"] } ?? [])
    }
}
