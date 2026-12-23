import SwiftUI
import TwigCore

enum DiffSelectionCommand { case history, copy, discard }
struct DiffSelectionActions {
    let canPatch, canDiscard: Bool
    /// 参数依次为命令、指针所在行、正文中选中的行（没有选中时为空）。
    let run: (DiffSelectionCommand, DiffLine, [DiffLine]) -> Void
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
                guard try await request.source.preview(options: request.options) == request.preview else {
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
