import SwiftUI
import TwigCore

/// 合并 / 变基 / cherry-pick / revert 进行中时内容区顶部的提示条（与 Fork 一致）：
/// ⚠ Merging branch 'x' into 'y'. Fix N conflicts and then continue    [Abort] [Skip] [Continue] [Resolve]
struct MergeBanner: View {
    @ObservedObject var repo: RepositoryModel

    var body: some View {
        let state = repo.mergeState
        let conflicts = repo.conflictedFiles.count
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor)
            (title(state) + Text(conflicts > 0 ? ". Fix \(conflicts) conflict\(conflicts == 1 ? "" : "s") and then continue"
                                               : state?.kind == .merge ? ". All conflicts are fixed, commit to finish the merge"
                                               : ". Continue when ready"))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Abort") { Task { await repo.abortOperation() } }
                .disabled(repo.isBusy)
            if let kind = state?.kind, kind.canSkip {
                Button("Skip") { Task { await repo.skipOperation() } }
                    .disabled(repo.isBusy)
            }
            if let kind = state?.kind, kind != .merge {
                Button("Continue") { Task { await repo.continueOperation() } }
                    .disabled(repo.isBusy || conflicts > 0)
            }
            if conflicts > 0 || state?.kind == .merge {
                Button("Resolve") {
                    // 跳到下一个冲突文件；没有冲突时聚焦到提交区。
                    repo.section = .changes
                    if let next = repo.conflictedFiles.first { repo.selectedChangeIDs = [next.id] }
                }
                .disabled(repo.isBusy)
            }
        }
        .font(.system(size: 13))
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    private func title(_ state: RepositoryModel.MergeState?) -> Text {
        let source = state?.source ?? "", target = state?.target ?? repo.headBranch ?? "HEAD"
        let progress = state.flatMap { state in state.step.flatMap { step in state.total.map { " (\(step)/\($0))" } } } ?? ""
        switch state?.kind {
        case .rebase?:
            return Text("Rebasing '") + link(repo.mergeState?.theirs?.subject ?? source) + Text("' onto '") + link(target)
                + Text("'" + progress)
        case .cherryPick?:
            return Text("Cherry-picking commit '") + link(source) + Text("' into '") + link(target) + Text("'")
        case .revert?:
            return Text("Reverting commit '") + link(source) + Text("' in '") + link(target) + Text("'")
        case .applyMailbox?:
            return Text("Applying patches to '") + link(target) + Text("'" + progress)
        default:
            return Text("Merging branch '") + link(source) + Text("' into '") + link(target) + Text("'")
        }
    }

    private func link(_ text: String) -> Text {
        Text(text).foregroundColor(.accentColor).underline()
    }
}

/// Merge 弹窗：Merge / Into / Merge Type，预判会冲突时左下角给出提示。
struct MergeSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: RepositoryModel.Target
    @State private var type = MergeType.default
    @State private var willConflict: Bool?

    var body: some View {
        SheetFrame(title: "Merge", subtitle: "Merge branch into another one", actionTitle: "Merge",
                   actionDisabled: repo.headBranch == nil,
                   footer: { footer }) {
            Task { await repo.merge(ref, type: type) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Merge") { branchLabel(ref.label) }
                FieldRow(label: "Into") { branchLabel(repo.headBranch ?? "HEAD") }
                FieldRow(label: "Merge Type") {
                    Picker("", selection: $type) {
                        ForEach(MergeType.allCases) { type in
                            Text("\(type.title) — \(type.detail)" + (type.flag.map { "   \($0)" } ?? "")).tag(type)
                        }
                    }
                    .labelsHidden()
                }
            }
        }
        .task { willConflict = await repo.mergeWillConflict(ref) }
    }

    @ViewBuilder private var footer: some View {
        if willConflict == true {
            Label("Merge will cause conflicts", systemImage: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.system(size: 12))
        }
    }
}

/// 选中冲突文件时代替 diff 显示（Fork 的 Merge Conflict 面板）：
/// 左侧是被合并的分支，右侧是当前分支；勾选一侧 = 选用该侧版本，两侧都勾 = 手动合并。
struct ConflictView: View {
    @ObservedObject var repo: RepositoryModel
    let file: FileChange
    @State private var useTheirs = true
    @State private var useOurs = true

    var body: some View {
        let state = repo.mergeState
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill").symbolRenderingMode(.multicolor).font(.system(size: 26))
                Text("Merge Conflict").font(.system(size: 20))
            }
            .padding(.top, 28)
            Text("The file was changed both locally and remotely.\nSelect the changes or merge them manually.")
                .multilineTextAlignment(.center)
                .font(.system(size: 13))
                .padding(.top, 12)

            ZStack(alignment: .top) {
                connector
                HStack(alignment: .center, spacing: 0) {
                    card(branch: state?.theirsLabel ?? "Theirs", change: file.conflictChange(ours: false), commit: state?.theirs, selected: useTheirs)
                    Toggle("", isOn: $useTheirs).labelsHidden().padding(.leading, 12)
                    Spacer(minLength: 60)
                    Toggle("", isOn: $useOurs).labelsHidden().padding(.trailing, 12)
                    card(branch: state?.target ?? repo.headBranch ?? "HEAD", change: file.conflictChange(ours: true), commit: state?.ours, selected: useOurs)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 26)
            .frame(maxWidth: 640)

            VStack(spacing: 10) {
                if useTheirs && useOurs {
                    Button("Merge in Twig") { repo.sheet = .mergeTool(file) }
                        .disabled(!isTextConflict || repo.isBusy)
                        .help(isTextConflict ? "Resolve the conflicts line by line" : "Only files changed on both sides can be merged line by line")
                    Button("Merge in External Tool") { Task { await repo.openExternalMergeTool(file) } }
                        .disabled(repo.isBusy)
                } else if useTheirs || useOurs {
                    Button("Choose '\(useTheirs ? state?.theirsLabel ?? "Theirs" : state?.target ?? repo.headBranch ?? "HEAD")'") {
                        Task { await repo.resolve(file, using: useTheirs ? .theirs : .ours) }
                    }
                    .disabled(repo.isBusy)
                }
            }
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var isTextConflict: Bool { file.conflictCode == "UU" || file.conflictCode == "AA" }

    /// 两张卡片之间的连线：勾选的一侧连到中间，再向下连到按钮。
    private var connector: some View {
        GeometryReader { geometry in
            let midY: CGFloat = 36
            Path { path in
                let center = geometry.size.width / 2
                if useTheirs { path.move(to: CGPoint(x: 236, y: midY)); path.addLine(to: CGPoint(x: center, y: midY)) }
                if useOurs { path.move(to: CGPoint(x: geometry.size.width - 236, y: midY)); path.addLine(to: CGPoint(x: center, y: midY)) }
                if useTheirs || useOurs {
                    path.move(to: CGPoint(x: center, y: midY))
                    path.addLine(to: CGPoint(x: center, y: midY + 64))
                }
            }
            .stroke(Color.accentColor, lineWidth: 1.5)
        }
        .frame(height: 100)
    }

    private func card(branch: String, change: String, commit: RepositoryModel.CommitSummary?, selected: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                BranchGlyph(size: 12).foregroundStyle(.secondary)
                Text(branch).lineLimit(1).truncationMode(.head)
                Text(String(change.prefix(1)).uppercased())
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 14, height: 14)
                    .background(RoundedRectangle(cornerRadius: 3).fill(change == "deleted" ? Palette.removed : change == "added" ? Palette.added
                                                                     : Color(red: 0.92, green: 0.66, blue: 0.10)))
                Text(change).foregroundStyle(.secondary).font(.system(size: 12))
            }
            Divider()
            HStack(spacing: 6) {
                if let commit {
                    Avatar(name: commit.author, email: commit.email)
                    Text(commit.subject).lineLimit(1)
                    Spacer(minLength: 4)
                    Text(Formatters.commitDate(commit.date)).foregroundStyle(.secondary).font(.system(size: 12)).lineLimit(1)
                }
            }
        }
        .font(.system(size: 13))
        .padding(12)
        .frame(width: 210)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color.primary.opacity(0.5), lineWidth: 1.2))
    }
}

/// 内置合并工具（Fork 的 “Merge in Fork”）：上方左右两栏为被合并分支与当前分支的版本，
/// 点击冲突块选用该侧（可两侧都选），下方是合并结果；全部冲突选好后 Resolve 写回文件并标记为已解决。
struct MergeToolSheet: View {
    @ObservedObject var repo: RepositoryModel
    let file: FileChange
    @Environment(\.dismiss) private var dismiss
    @State private var document: ConflictDocument?
    @State private var ours: [Line] = []
    @State private var theirs: [Line] = []
    @State private var preview: [Line] = []
    private var conflict: ConflictFile? { document?.file }
    @State private var choices: [Int: [ConflictSide]] = [:]
    @State private var current = 0
    @State private var loadError: String?

    private var total: Int { conflict?.conflictCount ?? 0 }
    private var resolvedCount: Int { choices.count }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Merge").font(.system(size: 15, weight: .medium))
                Image(systemName: "doc").foregroundStyle(.secondary)
                Text(file.path).lineLimit(1).truncationMode(.head)
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 12)

            if let conflict {
                HStack(spacing: 8) {
                    sideHeader(.theirs, title: repo.mergeState?.theirsLabel ?? "Theirs", commit: repo.mergeState?.theirs)
                    sideHeader(.ours, title: repo.mergeState?.target ?? repo.headBranch ?? "HEAD", commit: repo.mergeState?.ours)
                    navigator
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                Divider()
                MergePanesHost {
                    VStack(spacing: 0) {
                        HStack(spacing: 0) {
                            navigablePane("theirs") { pane(theirs, side: .theirs) }
                            Divider()
                            navigablePane("ours") { pane(ours, side: .ours) }
                        }
                        Divider()
                        navigablePane("result") { resultPane(conflict) }
                            .frame(height: 220)
                    }
                }
            } else {
                Text(loadError ?? "Loading…")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            Divider()
            HStack {
                Text(total > 0 ? "Click a conflict on either side to take it; take both sides to keep both." : "")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Resolve") {
                    guard let document else { return }
                    let selected = choices
                    dismiss()
                    Task { await repo.resolve(file, document: document, choices: selected) }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(resolvedCount != total || total == 0)
            }
            .padding(12)
        }
        .frame(width: 1100, height: 700)
        .task { await load() }
    }

    private func load() async {
        do {
            let loaded = try await ConflictDocument.load(path: file.path, in: repo.directory)
            let sides = await Task.detached(priority: .userInitiated) {
                (Self.lines(loaded.file, side: .ours), Self.lines(loaded.file, side: .theirs))
            }.value
            guard !Task.isCancelled else { return }
            ours = sides.0
            theirs = sides.1
            document = loaded
        } catch {
            loadError = error.localizedDescription
        }
    }

    // MARK: - 头部

    private func sideHeader(_ side: ConflictSide, title: String, commit: RepositoryModel.CommitSummary?) -> some View {
        let all = total > 0 && (0..<total).allSatisfy { choices[$0]?.contains(side) == true }
        return HStack(spacing: 8) {
            Toggle("", isOn: Binding(get: { all }, set: { take in
                var updated = choices
                for index in 0..<total { Self.setSide(side, index, take, in: &updated) }
                choices = updated
            }))
            .labelsHidden()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) { BranchGlyph(size: 11).foregroundStyle(.secondary); Text(title).lineLimit(1) }
                if let commit {
                    HStack(spacing: 4) {
                        Avatar(name: commit.author, email: commit.email, size: 13)
                        Text(commit.subject).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(Formatters.commitDate(commit.date)).foregroundStyle(.secondary)
                    }
                    .font(.system(size: 11))
                }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.15)))
    }

    private var navigator: some View {
        VStack(spacing: 3) {
            Text("\(resolvedCount)/\(total)")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .background(Capsule().fill(resolvedCount == total && total > 0 ? Palette.added : Palette.removed))
            HStack(spacing: 0) {
                Button { current = max(current - 1, 0) } label: { Image(systemName: "chevron.left").frame(width: 22, height: 18) }
                Divider().frame(height: 12)
                Button { current = min(current + 1, max(total - 1, 0)) } label: { Image(systemName: "chevron.right").frame(width: 22, height: 18) }
            }
            .buttonStyle(.plain)
            .background(RoundedRectangle(cornerRadius: 5).fill(Color.primary.opacity(0.08)))
            .help("Previous / next conflict")
        }
    }

    // MARK: - 两侧与结果

    private struct Line: Identifiable, Sendable {
        let id: Int
        let text: String
        let conflict: Int?
        let anchor: String?
        var number: Int? = nil
    }

    /// 一行：左侧行号栏 + 内容，背景铺满整行（与 Fork 一致）。
    private func row(_ line: Line, background: Color, width: CGFloat) -> some View {
        HStack(spacing: 0) {
            Text(line.number.map(String.init) ?? "")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
                .padding(.trailing, 6)
            Text(line.text.isEmpty ? " " : line.text)
                .fixedSize()
                .padding(.horizontal, 6)
                .frame(minWidth: max(0, width - 40), minHeight: 17, alignment: .leading)
                .background(background)
        }
    }

    /// 某一侧的完整文本：公共行 + 该侧的冲突块行。
    nonisolated private static func lines(_ file: ConflictFile, side: ConflictSide) -> [Line] {
        var output: [Line] = []
        var index = 0, number = 0
        for segment in file.segments {
            switch segment {
            case .common(let lines):
                for line in lines { number += 1; output.append(Line(id: output.count, text: line, conflict: nil, anchor: nil, number: number)) }
            case .conflict(let ours, let theirs):
                let block = side == .ours ? ours : theirs
                let anchor = "\(side == .ours ? "ours" : "theirs")-\(index)"
                if block.isEmpty { output.append(Line(id: output.count, text: "", conflict: index, anchor: anchor)) }
                for (offset, line) in block.enumerated() {
                    number += 1
                    output.append(Line(id: output.count, text: line, conflict: index, anchor: offset == 0 ? anchor : nil, number: number))
                }
                index += 1
            }
        }
        return output
    }

    private func navigablePane<Content: View>(_ name: String, @ViewBuilder content: @escaping () -> Content) -> some View {
        ScrollViewReader { proxy in
            content()
                .onChange(of: current) { _, index in
                    withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo("\(name)-\(index)", anchor: .center) }
                }
        }
    }

    private func pane(_ all: [Line], side: ConflictSide) -> some View {
        let tint = side == .theirs ? Color(red: 0.45, green: 0.42, blue: 0.75) : Color(red: 0.25, green: 0.52, blue: 0.62)
        return GeometryReader { geometry in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(all) { line in
                        let taken = line.conflict.map { choices[$0]?.contains(side) == true } ?? false
                        row(line, background: line.conflict == nil ? Color.clear : tint.opacity(taken ? 0.8 : 0.32), width: geometry.size.width)
                            .overlay(alignment: .leading) {
                                if taken, line.anchor != nil {
                                    Image(systemName: "checkmark").font(.system(size: 8, weight: .bold)).padding(.leading, 3)
                                }
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { if let index = line.conflict { toggle(side, index) } }
                            .id(line.anchor ?? "line-\(side)-\(line.id)")
                    }
                }
                .font(.system(size: 12, design: .monospaced))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
    }

    nonisolated private static func buildPreview(_ file: ConflictFile, choices: [Int: [ConflictSide]]) async -> [Line] {
        var output: [Line] = []
        var index = 0, number = 0
        for segment in file.segments {
            if Task.isCancelled { return [] }
            switch segment {
            case .common(let lines):
                for line in lines { number += 1; output.append(Line(id: output.count, text: line, conflict: nil, anchor: nil, number: number)) }
            case .conflict(let ours, let theirs):
                let sides = choices[index] ?? []
                if sides.isEmpty {
                    output.append(Line(id: output.count, text: "--- Merge Conflict ---", conflict: index, anchor: "result-\(index)"))
                } else {
                    var first = true
                    for side in sides {
                        for line in side == .ours ? ours : theirs {
                            number += 1
                            output.append(Line(id: output.count, text: line, conflict: nil, anchor: first ? "result-\(index)" : nil, number: number))
                            first = false
                        }
                    }
                }
                index += 1
            }
        }
        return output
    }

    private func resultPane(_ file: ConflictFile) -> some View {
        GeometryReader { geometry in
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(preview) { line in
                        row(line, background: line.conflict == nil ? Color.clear : Palette.removed.opacity(0.75), width: geometry.size.width)
                            .id(line.anchor ?? "result-line-\(line.id)")
                    }
                }
                .font(.system(size: 12, design: .monospaced))
            }
        }
        .frame(maxWidth: .infinity)
        .background(Color(nsColor: .textBackgroundColor))
        .task(id: choices) { [choices] in
            let lines = await Self.buildPreview(file, choices: choices)
            if !Task.isCancelled { preview = lines }
        }
    }

    private func toggle(_ side: ConflictSide, _ index: Int) {
        let take = !(choices[index]?.contains(side) ?? false)
        Self.setSide(side, index, take, in: &choices)
        current = index
    }

    private static func setSide(_ side: ConflictSide, _ index: Int, _ take: Bool, in choices: inout [Int: [ConflictSide]]) {
        var sides = choices[index] ?? []
        sides.removeAll { $0 == side }
        if take { sides.append(side) }
        choices[index] = sides.isEmpty ? nil : sides
    }
}

/// 三个滚动区域使用弹窗分配的尺寸。独立承载可避免 sheet 在收集工具栏信息时
/// 回到延迟列表测量行，再次触发弹窗布局。
private struct MergePanesHost<Content: View>: NSViewRepresentable {
    @ViewBuilder var content: Content

    func makeNSView(context: Context) -> NSHostingView<Content> {
        let host = NSHostingView(rootView: content)
        host.sizingOptions = []
        return host
    }

    func updateNSView(_ host: NSHostingView<Content>, context: Context) {
        host.rootView = content
    }
}
