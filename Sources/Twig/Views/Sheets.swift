import SwiftUI
import TwigCore

/// Fork 风格的操作弹窗：左侧应用图标，右侧粗体标题 + 一句说明，表单标签右对齐带冒号。
struct SheetFrame<Content: View, Footer: View>: View {
    let title: String
    let subtitle: String
    let actionTitle: String
    let actionDisabled: Bool
    /// 破坏性操作不响应 Return，需要明确点按钮。
    let isDestructive: Bool
    /// 执行前的二次确认；返回 false 时弹窗保持打开。
    let confirmation: (() async -> Bool)?
    let footer: Footer
    let action: () -> Void
    let content: Content
    @State private var confirming = false
    @Environment(\.repositoryBusy) private var busy
    @Environment(\.dismiss) private var dismiss

    init(title: String, subtitle: String, actionTitle: String, actionDisabled: Bool, isDestructive: Bool = false,
         confirmation: (() async -> Bool)? = nil,
         @ViewBuilder footer: () -> Footer, action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.actionTitle = actionTitle
        self.actionDisabled = actionDisabled
        self.isDestructive = isDestructive
        self.confirmation = confirmation
        self.footer = footer()
        self.action = action
        self.content = content()
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 60, height: 60)
            VStack(alignment: .leading, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.system(size: 13, weight: .bold))
                    Text(subtitle).font(.system(size: 12))
                }
                content
                HStack {
                    footer
                    Spacer()
                    Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                    // 仓库正忙时提交会被拒绝，先留住输入。
                    Button(actionTitle, role: isDestructive ? .destructive : nil, action: submit)
                        .keyboardShortcut(isDestructive ? nil : .defaultAction)
                        .disabled(actionDisabled || busy || confirming)
                        .help(busy ? "Wait for the current operation to finish" : "")
                }
            }
        }
        .font(.system(size: 13))
        .padding(.horizontal, 20)
        .padding(.vertical, 18)
        .frame(width: 480)
    }

    private func submit() {
        guard let confirmation else {
            dismiss()
            action()
            return
        }
        confirming = true
        Task {
            let confirmed = await confirmation()
            confirming = false
            guard confirmed else { return }
            dismiss()
            action()
        }
    }
}

extension SheetFrame where Footer == EmptyView {
    init(title: String, subtitle: String, actionTitle: String, actionDisabled: Bool, isDestructive: Bool = false,
         confirmation: (() async -> Bool)? = nil,
         action: @escaping () -> Void, @ViewBuilder content: () -> Content) {
        self.init(title: title, subtitle: subtitle, actionTitle: actionTitle, actionDisabled: actionDisabled, isDestructive: isDestructive,
                  confirmation: confirmation, footer: { EmptyView() }, action: action, content: content)
    }
}

extension View {
    /// 弹窗出现时聚焦主输入框，已有内容全部选中，可以直接改写。
    func focusedOnAppear() -> some View { modifier(FocusOnAppear()) }
}

private struct FocusOnAppear: ViewModifier {
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content.focused($focused).onAppear { focused = true }
    }
}

/// 破坏性选项的风险说明。
struct RiskNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .symbolRenderingMode(.multicolor)
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// 表单的一行：右对齐的 “标签:” + 控件。
struct FieldRow<Control: View>: View {
    let label: String
    @ViewBuilder var control: Control

    var body: some View {
        GridRow(alignment: .center) {
            Text(label + ":").gridColumnAlignment(.trailing)
            control
        }
    }
}

/// 弹出菜单里用的分支图标（与侧边栏的 BranchGlyph 同形）。
enum MenuIcons {
    static let branch: NSImage = {
        let image = NSImage(size: NSSize(width: 13, height: 13), flipped: true) { rect in
            let path = Path { path in path.addPath(BranchGlyphShape().path(in: rect.insetBy(dx: 0.5, dy: 0.5))) }
            let bezier = NSBezierPath(cgPath: path.cgPath)
            bezier.lineWidth = 1.1
            bezier.lineCapStyle = .round
            NSColor.black.setStroke()
            bezier.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()

    /// 远程图标：云朵里一个分支图标（Fork 的 Remote 弹出菜单样式）。
    static let remote: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 14), flipped: true) { rect in
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .light)
            NSImage(systemSymbolName: "cloud", accessibilityDescription: nil)?
                .withSymbolConfiguration(config)?
                .draw(in: rect)
            let glyph = Path { path in
                path.addPath(BranchGlyphShape().path(in: CGRect(x: rect.midX - 3, y: rect.midY - 2.5, width: 6, height: 6.5)))
            }
            let bezier = NSBezierPath(cgPath: glyph.cgPath)
            bezier.lineWidth = 0.9
            NSColor.black.setStroke()
            bezier.stroke()
            return true
        }
        image.isTemplate = true
        return image
    }()
}

func branchLabel(_ name: String) -> some View {
    HStack(spacing: 5) {
        BranchGlyph(size: 12).foregroundStyle(.secondary)
        Text(name).lineLimit(1).truncationMode(.tail)
    }
}

struct PushSheet: View {
    @ObservedObject var repo: RepositoryModel
    /// 右键分支 › Push to 'origin'… 时预选的分支；默认是当前分支。
    var initialBranch: String?
    @State private var local = ""
    @State private var remote = ""
    @State private var remoteBranch = ""
    @State private var setUpstream = false
    @State private var pushTags = false
    @State var force = false

    private var branch: BranchRef? { repo.localBranches.first { $0.name == local } }
    private var error: String? {
        let name = remoteBranch.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : RefName.validationError(name)
    }

    var body: some View {
        SheetFrame(title: "Push", subtitle: "Push your local changes to remote repository", actionTitle: force ? "Force Push" : "Push",
                   actionDisabled: branch == nil || remote.isEmpty || remoteBranch.trimmingCharacters(in: .whitespaces).isEmpty || error != nil,
                   isDestructive: force, confirmation: force ? {
                       await repo.confirm("Force push '\(local)' to '\(remote)/\(remoteBranch.trimmingCharacters(in: .whitespaces))'?",
                                          "Commits on the remote branch that are not in your local branch will be lost.", "Force Push", destructive: true)
                   } : nil) {
            guard let branch else { return }
            let tags = pushTags, forcePush = force
            Task {
                await repo.push(local: branch.name, remote: remote,
                                remoteBranch: remoteBranch.trimmingCharacters(in: .whitespaces), setUpstream: setUpstream,
                                force: forcePush, tags: tags)
            }
        } content: {
            if !repo.localBranches.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                    FieldRow(label: "Branch") {
                        Picker("", selection: $local) {
                            ForEach(repo.localBranches) { ref in
                                Label { Text(ref.name) } icon: { Image(nsImage: MenuIcons.branch) }.tag(ref.name)
                            }
                        }
                        .labelsHidden()
                    }
                    FieldRow(label: "To") {
                        HStack(spacing: 4) {
                            Picker("", selection: $remote) {
                                ForEach(repo.remotes, id: \.self) { remote in Label { Text(remote) } icon: { Image(nsImage: MenuIcons.remote) }.tag(remote) }
                            }
                            .labelsHidden()
                            .fixedSize()
                            Text("/").foregroundStyle(.secondary)
                            TextField("", text: $remoteBranch, prompt: Text("Remote branch"))
                                .textFieldStyle(.roundedBorder)
                                .focusedOnAppear()
                        }
                    }
                    GridRow {
                        Color.clear.frame(width: 1, height: 1)
                        VStack(alignment: .leading, spacing: 6) {
                            Toggle("Create tracking reference", isOn: $setUpstream)
                            Toggle("Push all tags", isOn: $pushTags)
                            Toggle("Force push", isOn: $force)
                        }
                    }
                }
                if repo.remotes.isEmpty {
                    Text("This repository has no remotes.").foregroundStyle(.red)
                }
                if let error { Text(error).font(.callout).foregroundStyle(.red) }
                if force { RiskNote(text: "Force push replaces the remote branch with your local one.") }
                if let branch, branch.ahead == 0, branch.upstream != nil, !branch.upstreamGone {
                    Text("Branch is up to date with \(branch.upstream ?? "").").foregroundStyle(.secondary).font(.callout)
                }
            } else {
                Text("There is no local branch to push.").foregroundStyle(.secondary)
            }
        }
        .onAppear {
            local = initialBranch ?? repo.currentBranch?.name ?? repo.localBranches.first?.name ?? ""
            setDefaults()
        }
        .onChange(of: local) { _, _ in setDefaults() }
    }

    private func setDefaults() {
        guard let branch else { return }
        if let upstream = branch.upstream, !branch.upstreamGone,
           let match = repo.remotes.first(where: { upstream.hasPrefix($0 + "/") }) {
            remote = match
            remoteBranch = String(upstream.dropFirst(match.count + 1))
            setUpstream = false
        } else {
            remote = repo.remotes.contains("origin") ? "origin" : (repo.remotes.first ?? "")
            remoteBranch = branch.name
            setUpstream = true
        }
    }
}

/// 与 Fork 一致：先选 Remote，再选该远程下的 Branch，Into 显示当前分支；默认是当前分支的上游。
struct PullSheet: View {
    @ObservedObject var repo: RepositoryModel
    /// 右键远程分支 › Pull into 'current'… 时预选的远程分支。
    var preset: BranchRef?
    @State private var remote = ""
    @State private var branch = ""
    @State private var rebase = false
    @State private var autostash = false

    private var remoteBranches: [BranchRef] { repo.branches.filter { $0.isRemote && $0.remote == remote } }

    var body: some View {
        SheetFrame(title: "Pull", subtitle: "Pull remote changes and merges them into your local branch", actionTitle: "Pull",
                   actionDisabled: remote.isEmpty || branch.isEmpty || repo.headBranch == nil) {
            let useUpstream = repo.currentBranch?.upstream == remote + "/" + branch
            let stash = autostash
            Task {
                await repo.pull(remote: useUpstream ? nil : remote, branch: useUpstream ? nil : branch, rebase: rebase, autostash: stash)
            }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Remote") {
                    Picker("", selection: $remote) {
                        ForEach(repo.remotes, id: \.self) { remote in Label { Text(remote) } icon: { Image(nsImage: MenuIcons.remote) }.tag(remote) }
                    }
                    .labelsHidden()
                }
                FieldRow(label: "Branch") {
                    Picker("", selection: $branch) {
                        ForEach(remoteBranches) { ref in
                            Label { Text(ref.branchName) } icon: { Image(nsImage: MenuIcons.branch) }.tag(ref.branchName)
                        }
                    }
                    .labelsHidden()
                }
                FieldRow(label: "Into") { branchLabel(repo.headBranch ?? "Detached HEAD") }
                GridRow {
                    Color.clear.frame(width: 1, height: 1)
                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Rebase instead of merge", isOn: $rebase)
                        Toggle("Stash and reapply local changes", isOn: $autostash)
                    }
                }
            }
        }
        .onAppear(perform: setDefaults)
        .onChange(of: remote) { _, _ in
            if !remoteBranches.contains(where: { $0.branchName == branch }) { branch = defaultBranch() }
        }
    }

    private func setDefaults() {
        if let preset, let presetRemote = preset.remote {
            remote = presetRemote
            branch = preset.branchName
            return
        }
        let current = repo.currentBranch
        if let upstream = current?.upstream, let ref = repo.branches.first(where: { $0.isRemote && $0.name == upstream }),
           let refRemote = ref.remote {
            remote = refRemote
            branch = ref.branchName
        } else {
            remote = repo.remotes.contains("origin") ? "origin" : (repo.remotes.first ?? "")
            branch = defaultBranch()
        }
    }

    private func defaultBranch() -> String {
        if let name = repo.currentBranch?.name, remoteBranches.contains(where: { $0.branchName == name }) { return name }
        return remoteBranches.first?.branchName ?? ""
    }
}

/// 双击远程分支：与 Fork 的 Track Remote Branch 弹窗一致。
struct CheckoutRemoteSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef
    @State private var name: String

    init(repo: RepositoryModel, ref: BranchRef) {
        self.repo = repo
        self.ref = ref
        _name = State(initialValue: ref.branchName)
    }

    private var error: String? {
        let value = name.trimmingCharacters(in: .whitespaces)
        if repo.localBranches.contains(where: { $0.name == value }) { return "A local branch with this name already exists." }
        return value.isEmpty ? nil : RefName.validationError(value)
    }

    var body: some View {
        SheetFrame(title: "Track Remote Branch", subtitle: "Creates new local branch which tracks remote branch",
                   actionTitle: "Track",
                   actionDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty || error != nil) {
            let localName = name.trimmingCharacters(in: .whitespaces)
            Task { await repo.checkoutRemote(ref, as: localName) }
        } content: {
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 10) {
                FieldRow(label: "Remote branch") { branchLabel(ref.name) }
                FieldRow(label: "Local branch") {
                    HStack(spacing: 5) {
                        BranchGlyph(size: 12).foregroundStyle(.secondary)
                        TextField("", text: $name).textFieldStyle(.plain).focusedOnAppear()
                    }
                    .padding(.horizontal, 6)
                    .frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.25)))
                }
            }
            if let error { Text(error).font(.callout).foregroundStyle(.red) }
        }
    }
}

struct ErrorSheet: View {
    let failure: RepositoryModel.Failure
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(failure.title, systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.primary, .orange)
            ScrollView {
                Text(failure.message)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .frame(minHeight: 80, maxHeight: 320)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            HStack {
                Button("Copy") {
                    Clipboard.copy(failure.message)
                }
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onExitCommand { dismiss() }
    }
}
