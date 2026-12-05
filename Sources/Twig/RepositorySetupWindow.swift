import AppKit
import SwiftUI
import TwigCore

extension AppDelegate {
    @objc func createRepository(_ sender: Any?) { showRepositorySetup(cloning: false) }
    @objc func cloneRepository(_ sender: Any?) { showRepositorySetup(cloning: true) }

    private func showRepositorySetup(cloning: Bool) {
        if WorkspaceWindowController.frontmost == nil { showWelcome(nil) }
        guard let controller = WorkspaceWindowController.frontmost, let window = controller.window,
              window.attachedSheet == nil else { return }
        let panel = NSPanel(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = cloning ? "Clone Repository" : "New Repository"
        let view = RepositorySetupView(cloning: cloning) { [weak window, weak panel, weak controller] destination in
            if let window, let panel { window.endSheet(panel) }
            if let destination {
                self.open(OpenRequest(paths: [destination.path], placement: .currentWindow), into: controller)
            }
        }
        panel.contentViewController = NSHostingController(rootView: view)
        window.beginSheet(panel)
    }
}

private struct RepositorySetupView: View {
    let cloning: Bool
    let finish: (URL?) -> Void

    @State private var source = ""
    @State private var parent = FileManager.default.homeDirectoryForCurrentUser
    @State private var folder = ""
    @State private var initialBranch = ""
    @State private var submodules = false
    @State private var running = false
    @State private var failure: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Form {
                if cloning {
                    TextField("Repository URL", text: $source, prompt: Text("URL or local path"))
                        .onChange(of: source) { old, new in
                            if folder.isEmpty || folder == RepositorySetup.suggestedName(for: old) {
                                folder = RepositorySetup.suggestedName(for: new)
                            }
                        }
                }
                LabeledContent("Parent folder") {
                    HStack {
                        Text(parent.path).truncationMode(.head).lineLimit(1).help(parent.path)
                        Button("Choose…", action: chooseParent)
                    }
                }
                TextField("Folder name", text: $folder)
                if cloning {
                    Toggle("Initialize submodules", isOn: $submodules)
                } else {
                    TextField("Initial branch", text: $initialBranch, prompt: Text("Git default"))
                }
            }
            .disabled(running)

            if let failure {
                ScrollView { Text(failure).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                    .frame(maxHeight: 76)
                    .foregroundStyle(.red)
                    .accessibilityLabel("Repository setup error")
            }
            HStack {
                if running {
                    ProgressView().controlSize(.small)
                    Text(cloning ? "Cloning repository…" : "Creating repository…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction).disabled(running)
                Button(cloning ? "Clone" : "Create", action: submit)
                    .keyboardShortcut(.defaultAction)
                    .disabled(running || !RepositorySetup.validFolderName(folder) ||
                              (cloning && source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty))
            }
        }
        .padding(24)
        .frame(width: 510)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func chooseParent() {
        let picker = NSOpenPanel()
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = true
        picker.directoryURL = parent
        picker.prompt = "Choose"
        if picker.runModal() == .OK, let directory = picker.url { parent = directory }
    }

    private func submit() {
        guard !running else { return }
        running = true
        failure = nil
        let operation: RepositorySetup = cloning ? .clone(source: source, includeSubmodules: submodules)
                                                  : .create(initialBranch: initialBranch)
        Task {
            do { finish(try await operation.run(in: parent, folderName: folder)) }
            catch { failure = error.localizedDescription }
            running = false
        }
    }
}
