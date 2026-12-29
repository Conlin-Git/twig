import SwiftUI
import TwigCore

struct RepositoryToolsView: View {
    @ObservedObject var repo: RepositoryModel
    let tool: RepositoryTool

    @State private var input = RepositoryTool.Input()
    @State private var actions: [RepositoryTool.Action] = []
    @State private var selected: RepositoryTool.Action?
    @State private var detail = ""
    @State private var output = ""
    @State private var running = false
    @State private var loading = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(tool.title).font(.title2.bold())
            Text(repo.directory.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                .lineLimit(1).truncationMode(.middle).help(repo.directory.path)
            if tool == .settings {
                Picker("Setting", selection: $input.setting) {
                    ForEach(RepositoryTool.Setting.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .disabled(running)
                .onChange(of: input.setting) { _, _ in
                    input.name = ""
                    output = ""
                }
            }
            if actions.count > 1 {
                Picker("Action", selection: $selected) {
                    ForEach(actions) { Text($0.rawValue).tag(Optional($0)) }
                }
                .disabled(running)
            }
            if let selected { controls(selected).disabled(running) }
            if loading { ProgressView().controlSize(.small) }
            if !detail.isEmpty || !output.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if !detail.isEmpty { Text(verbatim: detail) }
                        if !output.isEmpty { Text(verbatim: output) }
                    }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 180)
            }
            Spacer(minLength: 4)
            Divider()
            HStack {
                if running { ProgressView().controlSize(.small) }
                Spacer()
                // 网络操作卡住时可以取消，不必一直等。
                if running, repo.canCancelActivity {
                    Button("Cancel") { repo.cancelActivity() }.keyboardShortcut(.cancelAction)
                } else {
                    Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(running)
                }
                if let selected {
                    Button(selected.rawValue) { Task { await execute(selected) } }
                        .keyboardShortcut(.defaultAction)
                        .disabled(loading || running || repo.isBusy || !inputComplete(selected))
                }
            }
        }
        .padding(20)
        // 仓库状态异步返回后才有操作控件，给它们留足高度，避免首帧的尺寸裁掉标题和底部按钮。
        .frame(width: 560, height: 370)
        .task(id: input.setting) {
            if input.remote.isEmpty { input.remote = repo.remotes.first ?? "" }
            await reload()
        }

    }

    @ViewBuilder private func controls(_ action: RepositoryTool.Action) -> some View {
        switch action {
        case .flowInit:
            Text("Initialize the branching model using Git Flow’s defaults.").foregroundStyle(.secondary)
        case .flowStart, .flowFinish, .flowPublish:
            Picker("Branch type", selection: $input.flowKind) {
                ForEach(RepositoryTool.FlowKind.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            TextField("Name without branch prefix", text: $input.name).focusedOnAppear()
            if action == .flowFinish {
                Text("Finish merges the branch using Git Flow and removes the completed branch.").foregroundStyle(.secondary)
            } else if action == .flowPublish {
                Text("Publish pushes the selected branch to Git Flow’s configured remote.").foregroundStyle(.secondary)
            }
        case .lfsInit:
            Text("Configure Git LFS filters and its pre-push hook in this repository.").foregroundStyle(.secondary)
        case .lfsTrack, .lfsUntrack:
            TextField("File pattern, e.g. *.psd", text: $input.name).focusedOnAppear()
        case .lfsFetch, .lfsPull, .lfsPush:
            Picker("Remote", selection: $input.remote) {
                ForEach(repo.remotes, id: \.self) { Text($0).tag($0) }
            }
        case .bisectStart:
            TextField("Known bad revision", text: $input.knownBad).focusedOnAppear()
            TextField("Known good revision", text: $input.knownGood)
        case .good, .bad, .skip:
            Text("Current commit: " + (repo.headSHA.map { String($0.prefix(12)) } ?? "—"))
        case .addSubmodule:
            TextField("Repository URL or local path", text: $input.name).focusedOnAppear()
            TextField("Destination path (optional)", text: $input.path)
        case .updateSubmodule, .syncSubmodule:
            TextField("Submodule path (empty for all)", text: $input.path).focusedOnAppear()
            Toggle("Include nested submodules", isOn: $input.recursive)
        case .saveSetting:
            TextField("New repository value", text: $input.name).focusedOnAppear()
        default: EmptyView()
        }
    }

    private func inputComplete(_ action: RepositoryTool.Action) -> Bool {
        switch action {
        case .flowStart, .flowFinish, .flowPublish, .lfsTrack, .lfsUntrack, .addSubmodule, .saveSetting:
            !input.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .bisectStart:
            [input.knownBad, input.knownGood].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        case .lfsFetch, .lfsPull, .lfsPush: !input.remote.isEmpty
        default: true
        }
    }

    private func reload() async {
        loading = true
        do {
            let report = try await tool.state(in: repo.directory, setting: input.setting)
            guard !Task.isCancelled else { return }
            actions = report.actions
            if !actions.contains(where: { $0 == selected }) { selected = actions.first }
            detail = report.detail
        } catch {
            guard !Task.isCancelled else { return }
            actions = []
            selected = nil
            detail = error.localizedDescription
        }
        loading = false
    }

    private func execute(_ action: RepositoryTool.Action) async {
        guard !running else { return }
        running = true
        output = ""
        var values = input
        values.inspectedCommit = repo.headSHA
        let directory = repo.directory
        var message = ""
        // Keep the command output in this sheet. The repository lock also covers operations from another Twig window.
        let ok = await repo.perform(action.rawValue + "…", cancellable: action.usesNetwork) {
            do { message = try await tool.run(action, input: values, in: directory) }
            catch {
                message = error is CancellationError ? "Cancelled." : error.localizedDescription
                throw error
            }
        }
        await reload()
        output = message.isEmpty && ok ? action.rawValue + " completed." : message
        running = false
    }
}
