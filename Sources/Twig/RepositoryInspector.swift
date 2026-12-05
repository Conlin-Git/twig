import AppKit
import SwiftUI
import TwigCore

@MainActor
final class RepositoryInspector: NSWindowController, NSWindowDelegate {
    enum Tool: String, Hashable, CaseIterable {
        case statistics = "Repository Statistics"
        case treemap = "Repository Treemap", performance = "Measure Repository Performance"
    }

    private struct Key: Hashable { let repo: UUID; let tool: Tool }
    private static var windows: [Key: RepositoryInspector] = [:]
    private let key: Key

    static func show(_ tool: Tool, for repo: RepositoryModel) {
        let key = Key(repo: repo.id, tool: tool)
        let controller = windows[key] ?? RepositoryInspector(key: key, repo: repo)
        windows[key] = controller
        if AppDelegate.shared.quiet {
            controller.window?.setFrameOrigin(NSPoint(x: -12000, y: 80))
            controller.window?.orderBack(nil)
        } else {
            controller.showWindow(nil)
            controller.window?.makeKeyAndOrderFront(nil)
        }
    }

    private init(key: Key, repo: RepositoryModel) {
        self.key = key
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 525),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = key.tool.rawValue + " — " + repo.info.title
        window.minSize = NSSize(width: 540, height: 380)
        window.isReleasedWhenClosed = false
        window.contentViewController = NSHostingController(rootView: inspectorView(repo: repo))
        window.delegate = self
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func windowWillClose(_ notification: Notification) { Self.windows.removeValue(forKey: key) }

    @ViewBuilder private func inspectorView(repo: RepositoryModel) -> some View {
        switch key.tool {
        case .statistics: StatisticsInspector(directory: repo.directory)
        case .treemap: TreeInspector(directory: repo.directory)
        case .performance: PerformanceInspector(directory: repo.directory)
        }
    }
}

private struct StatisticsInspector: View {
    let directory: URL
    @State private var values: RepositoryInspection.Statistics?
    @State private var error: String?
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("All references").foregroundStyle(.secondary)
                Spacer()
                Button("Refresh") { generation += 1 }
            }.padding([.horizontal, .top])
            if let values {
                Grid(alignment: .leading, horizontalSpacing: 24, verticalSpacing: 8) {
                    GridRow { Text("Commits"); Text(values.commits.formatted()); Text("Contributors"); Text(values.contributors.count.formatted()) }
                    GridRow { Text("Local branches"); Text(values.branches.formatted()); Text("Tags"); Text(values.tags.formatted()) }
                    GridRow { Text("Loose objects"); Text(values.looseObjects.formatted()); Text("Packed objects"); Text(values.packedObjects.formatted()) }
                    GridRow { Text("Object storage"); Text(values.objectBytes.formatted(.byteCount(style: .file))) }
                }.padding()
                Divider()
                Text("Commits by author").font(.headline).padding(.horizontal)
                List(values.contributors) { person in
                    HStack { Text(person.name); Spacer(); Text(person.count.formatted()).monospacedDigit() }
                }
            } else if let error { Text(error).padding() }
            else { Spacer(); ProgressView().frame(maxWidth: .infinity); Spacer() }
        }.task(id: generation) {
            values = nil; error = nil
            do {
                let result = try await RepositoryInspection.statistics(in: directory)
                if !Task.isCancelled { values = result }
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}

private struct TreeInspector: View {
    let directory: URL
    @State private var revision: String?
    @State private var path: [String] = []
    @State private var entries: [RepositoryInspection.TreeEntry] = []
    @State private var error: String?
    @State private var loading = true
    @State private var generation = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Button("Up") { path.removeLast(); generation += 1 }.disabled(path.isEmpty || loading)
                Text(([revision.map { String($0.prefix(9)) } ?? "HEAD"] + path).joined(separator: " / ")).lineLimit(1)
                Spacer()
                Button("Refresh HEAD") { revision = nil; path = []; generation += 1 }
            }.padding([.horizontal, .top])
            if loading { Spacer(); ProgressView().frame(maxWidth: .infinity); Spacer() }
            else if let error { Text(error).foregroundStyle(.secondary).padding(); Spacer() }
            else if entries.isEmpty { Text("This tree is empty.").foregroundStyle(.secondary).padding(); Spacer() }
            else {
                TreeDrawing(entries: entries, open: open)
                    .frame(minHeight: 100, maxHeight: 250).padding(.horizontal)
                List(entries) { item in
                    HStack {
                        Image(systemName: item.isDirectory ? "folder" : "doc").foregroundStyle(.secondary)
                        Text(item.name).lineLimit(1)
                        Spacer()
                        if item.isDirectory { Text("\(item.files) entries").foregroundStyle(.secondary) }
                        Text(item.bytes.formatted(.byteCount(style: .file))).monospacedDigit()
                        if item.isDirectory { Button { open(item) } label: { Image(systemName: "chevron.right") }.buttonStyle(.borderless) }
                    }.contentShape(Rectangle()).onTapGesture(count: 2) { open(item) }
                }
            }
        }.task(id: generation) {
            loading = true; error = nil
            do {
                let head: String?
                if let revision { head = revision } else { head = try await RepositoryInspection.head(in: directory) }
                guard !Task.isCancelled else { return }
                if let head {
                    let result = try await RepositoryInspection.tree(revision: head, path: path, in: directory)
                    guard !Task.isCancelled else { return }
                    revision = head; entries = result
                } else { error = "This repository has no commits yet." }
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }

    private func open(_ item: RepositoryInspection.TreeEntry) {
        guard item.isDirectory else { return }
        path.append(item.name); generation += 1
    }
}

private struct TreeDrawing: View {
    let entries: [RepositoryInspection.TreeEntry]
    let open: (RepositoryInspection.TreeEntry) -> Void

    var body: some View {
        let shown = Array(entries.prefix(36))
        let remainder = entries.dropFirst(shown.count).reduce(Int64(0)) { $0 + $1.bytes }
        let weights = shown.map(\.bytes) + (remainder > 0 ? [remainder] : [])
        GeometryReader { geometry in
            let boxes = RepositoryInspection.rectangles(weights: weights, in: CGRect(origin: .zero, size: geometry.size))
            ZStack(alignment: .topLeading) {
                if weights.allSatisfy({ $0 == 0 }) {
                    Text("All entries have zero recorded size.").foregroundStyle(.secondary).padding()
                }
                ForEach(boxes.indices, id: \.self) { i in
                    let box = boxes[i]
                    if box.width > 1, box.height > 1 {
                        let title = i < shown.count ? shown[i].name : "Other entries"
                        ZStack(alignment: .topLeading) {
                            Rectangle().fill(Color(hue: Double(i * 37 % 100) / 100, saturation: 0.41, brightness: 0.65))
                            if box.width >= 44, box.height >= 19 {
                                Text(title).font(.caption).foregroundStyle(.white).lineLimit(1).padding(4)
                            }
                        }
                        .frame(width: box.width - 1, height: box.height - 1).clipped()
                        .help(title + " · " + weights[i].formatted(.byteCount(style: .file)))
                        .onTapGesture { if i < shown.count { open(shown[i]) } }
                        .offset(x: box.minX, y: box.minY)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct PerformanceInspector: View {
    let directory: URL
    @State private var measurements: [RepositoryInspection.Measurement] = []
    @State private var error: String?
    @State private var generation = 0
    @State private var loading = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Elapsed time for three sequential runs per Git command.").foregroundStyle(.secondary)
                Spacer()
                Button("Run Again") { generation += 1 }.disabled(loading)
            }
            Divider()
            if loading { ProgressView("Measuring Git commands…") }
            else if let error { Text(error).foregroundStyle(.red) }
            else {
                List(measurements) { item in
                    VStack(alignment: .leading, spacing: 5) {
                        Text("git " + item.id).font(.system(.body, design: .monospaced))
                        Text(item.milliseconds.map { String(format: "%.1f ms", $0) }.joined(separator: "   ·   "))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Spacer()
        }.padding().task(id: generation) {
            error = nil; loading = true
            do {
                let result = try await RepositoryInspection.measure(in: directory)
                guard !Task.isCancelled else { return }
                measurements = result
            } catch {
                guard !Task.isCancelled else { return }
                self.error = error.localizedDescription
            }
            loading = false
        }
    }
}
