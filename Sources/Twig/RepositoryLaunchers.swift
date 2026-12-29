import AppKit
import SwiftUI
import TwigCore

@MainActor
final class OpenInToolbarItem: NSMenuToolbarItem, NSMenuDelegate {
    private weak var workspace: WorkspaceModel?
    init(_ identifier: NSToolbarItem.Identifier, workspace: WorkspaceModel) {
        self.workspace = workspace
        super.init(itemIdentifier: identifier)
        label = "Open in"
        paletteLabel = label
        showsIndicator = false
        toolTip = "Open in"
        image = NSImage(systemSymbolName: "square.and.arrow.up", accessibilityDescription: label)
        menu = NSMenu()
        menu.delegate = self
    }
    required init(coder: NSCoder) { fatalError() }
    override func validate() { isEnabled = workspace?.selected != nil }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let repo = workspace?.selected else { return }
        var addedEditor = false
        for (app, bundle) in [("Terminal", "com.apple.Terminal"), ("Finder", "com.apple.finder"),
                              ("Visual Studio Code", "com.microsoft.VSCode"), ("Xcode", "com.apple.dt.Xcode")] {
            guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundle) else { continue }
            var files = [repo.directory]
            if app == "Xcode" {
                let children = (try? FileManager.default.contentsOfDirectory(at: repo.directory, includingPropertiesForKeys: nil)) ?? []
                files = children.filter { ["xcworkspace", "xcodeproj"].contains($0.pathExtension) || $0.lastPathComponent == "Package.swift" }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            }
            guard !files.isEmpty else { continue }
            if app != "Terminal", app != "Finder", !addedEditor {
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                addedEditor = true
            }
            let parent = menu.addItem(withTitle: "Open in " + app, action: nil, keyEquivalent: "")
            let icon = NSWorkspace.shared.icon(forFile: application.path)
            icon.size = NSSize(width: 16, height: 16)
            parent.image = icon
            if files.count == 1 { bind(parent, file: files[0], app: application, repository: repo) }
            else {
                let choices = NSMenu()
                for file in files { bind(choices.addItem(withTitle: file.lastPathComponent, action: nil, keyEquivalent: ""), file: file, app: application, repository: repo) }
                parent.submenu = choices
            }
        }
    }

    private struct Destination {
        let file: URL
        let app: URL
        let repository: UUID
    }

    private func bind(_ item: NSMenuItem, file: URL, app: URL, repository: RepositoryModel) {
        item.action = #selector(open(_:))
        item.target = self
        item.representedObject = Destination(file: file, app: app, repository: repository.id)
    }
    @objc private func open(_ item: NSMenuItem) {
        guard let destination = item.representedObject as? Destination, let repo = workspace?.selected,
              repo.id == destination.repository else { return }
        NSWorkspace.shared.open([destination.file], withApplicationAt: destination.app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in repo.failure = .init(title: "Open in", message: error.localizedDescription) } }
        }
    }
}

struct LaunchChoice: Identifiable {
    let id: String
    let name: String
    let detail: String
    let perform: () -> Void
}

@MainActor
extension WorkspaceWindowController {
    @objc func showQuickLaunch(_ sender: Any?) {
        guard let window else { return }
        var choices = Recents.paths.map { path in
            LaunchChoice(id: path, name: URL(fileURLWithPath: path).lastPathComponent, detail: path) { [weak self] in
                guard let self else { return }
                AppDelegate.shared.open(OpenRequest(paths: [path], placement: .currentWindow), into: self)
            }
        }
        func collect(_ menu: NSMenu, group: String) {
            for item in menu.items where !item.isHidden {
                if let submenu = item.submenu {
                    if item.title == "Commit Details" { collect(submenu, group: item.title) }
                    continue
                }
                guard let action = item.action, action != #selector(showQuickLaunch(_:)), !item.isAlternate,
                      let target = NSApp.target(forAction: action, to: item.target, from: item),
                      (target as? NSMenuItemValidation)?.validateMenuItem(item) != false else { continue }
                choices.append(.init(id: group + "/" + item.title, name: item.title, detail: group) {
                    NSApp.sendAction(action, to: target, from: item)
                })
            }
        }
        for group in ["File", "View", "Repository"] {
            if let menu = NSApp.mainMenu?.item(withTitle: group)?.submenu { collect(menu, group: group) }
        }
        let panel = NSPanel(contentRect: .init(x: 0, y: 0, width: 470, height: 340), styleMask: [.titled], backing: .buffered, defer: false)
        panel.title = "Quick Launch"
        panel.contentView = NSHostingView(rootView: LaunchPicker(choices: choices) { [weak window, weak panel] choice in
            if let panel { window?.endSheet(panel) }
            if let choice { DispatchQueue.main.async { choice.perform() } }
        })
        window.beginSheet(panel)
    }
}

private struct LaunchPicker: View {
    let choices: [LaunchChoice]
    let finish: (LaunchChoice?) -> Void
    @State private var query = ""
    @State private var selected: String?
    @FocusState private var focused: Bool
    private var results: [LaunchChoice] {
        choices.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query) }
    }
    var body: some View {
        VStack(alignment: .leading) {
            TextField("Search repositories and commands", text: $query)
                .focused($focused).onSubmit { run() }
                .onKeyPress(.downArrow) { move(1); return .handled }
                .onKeyPress(.upArrow) { move(-1); return .handled }
                .onChange(of: query, initial: true) { _, _ in selected = results.first?.id }
            ScrollViewReader { proxy in
                List(results, selection: $selected) { choice in
                    HStack {
                        Text(choice.name)
                        Spacer()
                        Text(choice.detail).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }.tag(choice.id).id(choice.id).contentShape(Rectangle()).onTapGesture(count: 2) { finish(choice) }
                }
                .onChange(of: selected) { _, row in if let row { proxy.scrollTo(row) } }
            }
            HStack {
                Spacer()
                Button("Cancel") { finish(nil) }.keyboardShortcut(.cancelAction)
                Button("Open") { run() }.keyboardShortcut(.defaultAction).disabled(results.isEmpty)
            }
        }.padding().onAppear { focused = true }
    }
    private func run() { if let choice = results.first(where: { $0.id == selected }) ?? results.first { finish(choice) } }
    private func move(_ offset: Int) {
        let rows = results
        guard !rows.isEmpty else { return }
        let index = rows.firstIndex { $0.id == selected } ?? 0
        selected = rows[min(rows.count - 1, max(0, index + offset))].id
    }
}
