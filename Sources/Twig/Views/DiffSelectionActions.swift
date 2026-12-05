import SwiftUI
import TwigCore

enum DiffSelectionCommand { case history, copy, discard }
struct DiffSelectionActions {
    let canPatch, canDiscard: Bool
    let run: (DiffSelectionCommand, DiffLine) -> Void
}

private struct DiffActionsKey: EnvironmentKey {
    static let defaultValue: DiffSelectionActions? = nil
}
extension EnvironmentValues {
    var diffSelectionActions: DiffSelectionActions? {
        get { self[DiffActionsKey.self] }
        set { self[DiffActionsKey.self] = newValue }
    }
}

struct DiffSelectionMenu: ViewModifier {
    let line: DiffLine?
    @Environment(\.diffSelectionActions) private var actions
    func body(content: Content) -> some View {
        if let actions, let line, line.kind != .meta {
            let editable = line.kind != .context && actions.canPatch
            content.contextMenu {
                Button("History for Selected Lines…") { actions.run(.history, line) }
                if editable {
                    Button("Copy as Patch") { actions.run(.copy, line) }
                    if actions.canDiscard {
                        Divider()
                        Button("Discard Changes…", role: .destructive) { actions.run(.discard, line) }
                    }
                }
            }
        } else { content }
    }
}

struct LineHistoryRequest: Identifiable {
    let id = UUID()
    let source: FileDiffSource
    let selected, preview: [DiffLine]
    let options: DiffDisplayOptions
}

struct SelectedLineHistorySheet: View {
    let request: LineHistoryRequest
    @Environment(\.dismiss) private var dismiss
    @State private var history: SelectedLineHistory?
    @State private var error: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("History for Selected Lines").font(.headline)
            Text(request.source.file.path).foregroundStyle(.secondary).textSelection(.enabled)
            Divider()
            if let history {
                if history.uncommitted > 0 {
                    Text("\(history.uncommitted) selected line(s) have no committed version.")
                        .foregroundStyle(.secondary)
                }
                if history.groups.isEmpty { Text("No earlier file history is available.").foregroundStyle(.secondary) }
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(history.groups) { group in
                            Text(group.label).font(.subheadline.weight(.semibold))
                            ForEach(Array(group.commits.enumerated()), id: \.offset) { _, record in
                                Text(verbatim: record).font(.system(size: 12, design: .monospaced))
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                }
            } else if let error { Text(error).textSelection(.enabled) }
            else { ProgressView().controlSize(.small) }
            Spacer(minLength: 0)
            Divider()
            HStack { Spacer(); Button("Close") { dismiss() }.keyboardShortcut(.cancelAction) }
        }
        .padding(14).frame(width: 640, height: 420)
        .task {
            do {
                guard await request.source.preview(options: request.options) == request.preview else {
                    throw NSError(domain: "Twig.LineHistory", code: 1, userInfo: [NSLocalizedDescriptionKey: "The diff has changed. Reopen line history from the refreshed file."])
                }
                let result = try await SelectedLineHistory.load(source: request.source, selected: request.selected)
                if !Task.isCancelled { history = result }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}
