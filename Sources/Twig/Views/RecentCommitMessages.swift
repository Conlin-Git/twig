import SwiftUI
import TwigCore

struct RecentCommitMessage: Hashable {
    let subject: String
    let body: String

    static func load(in directory: URL, head: String) async throws -> [Self] {
        let output = try await Git.run(["log", "--first-parent", "-15", "-z", "--format=%B", head, "--"],
                                       in: directory, readOnly: true)
        var seen = Set<Self>()
        return output.text.split(separator: "\0").compactMap { raw in
            let lines = raw.trimmingCharacters(in: .newlines).components(separatedBy: "\n")
            guard let subject = lines.first, !subject.isEmpty else { return nil }
            let body = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
            let message = Self(subject: subject, body: body)
            return seen.insert(message).inserted ? message : nil
        }
    }
}

struct RecentCommitMessagesButton: View {
    @ObservedObject var repo: RepositoryModel
    @State private var messages: [RecentCommitMessage] = []
    var body: some View {
        Menu {
            ForEach(messages, id: \.self) { message in
                Button(message.subject) {
                    repo.commitSubject = message.subject
                    repo.commitDescription = message.body
                }
                .help(message.body)
            }
        } label: {
            Image(systemName: "text.alignleft").foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel("Recent commit messages").help("Reuse a recent commit message")
        .disabled(messages.isEmpty || repo.isBusy)
        .task(id: repo.headSHA) {
            messages = []
            guard let head = repo.headSHA else { return }
            let result = try? await RecentCommitMessage.load(in: repo.directory, head: head)
            if !Task.isCancelled { messages = result ?? [] }
        }
    }
}
