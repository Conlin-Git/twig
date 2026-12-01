import SwiftUI
import TwigCore

private struct SheetFrame<Content: View>: View {
    let title: String
    let actionTitle: String
    let actionDisabled: Bool
    let action: () -> Void
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.headline)
            content
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(actionTitle) {
                    dismiss()
                    action()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(actionDisabled)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}

struct PushSheet: View {
    @ObservedObject var repo: RepositoryModel
    @State private var remote = ""
    @State private var remoteBranch = ""
    @State private var setUpstream = false

    var body: some View {
        let branch = repo.currentBranch
        SheetFrame(title: "Push", actionTitle: "Push",
                   actionDisabled: branch == nil || remote.isEmpty || remoteBranch.trimmingCharacters(in: .whitespaces).isEmpty) {
            guard let branch else { return }
            Task {
                await repo.push(local: branch.name, remote: remote,
                                remoteBranch: remoteBranch.trimmingCharacters(in: .whitespaces), setUpstream: setUpstream)
            }
        } content: {
            if let branch {
                Form {
                    LabeledContent("Branch") {
                        Label(branch.name, systemImage: "arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                    }
                    Picker("To", selection: $remote) {
                        ForEach(repo.remotes, id: \.self) { Text($0).tag($0) }
                    }
                    TextField("Remote branch", text: $remoteBranch)
                    Toggle("Create tracking reference", isOn: $setUpstream)
                }
                if repo.remotes.isEmpty {
                    Text("This repository has no remotes.").foregroundStyle(.red)
                }
                if branch.ahead == 0, branch.upstream != nil, !branch.upstreamGone {
                    Text("Branch is up to date with \(branch.upstream ?? "").").foregroundStyle(.secondary).font(.callout)
                }
            } else {
                Text("HEAD is detached. Checkout a branch before pushing.").foregroundStyle(.secondary)
            }
        }
        .onAppear(perform: setDefaults)
    }

    private func setDefaults() {
        guard let branch = repo.currentBranch else { return }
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

struct PullSheet: View {
    @ObservedObject var repo: RepositoryModel
    @State private var source = ""
    @State private var rebase = false

    private var remoteBranches: [BranchRef] { repo.branches.filter(\.isRemote) }

    var body: some View {
        SheetFrame(title: "Pull", actionTitle: "Pull", actionDisabled: source.isEmpty || repo.headBranch == nil) {
            let ref = remoteBranches.first { $0.name == source }
            let useUpstream = repo.currentBranch?.upstream == source
            Task {
                await repo.pull(remote: useUpstream ? nil : ref?.remote, branch: useUpstream ? nil : ref?.branchName, rebase: rebase)
            }
        } content: {
            Form {
                LabeledContent("Into") {
                    Label(repo.headBranch ?? "Detached HEAD", systemImage: "arrow.triangle.branch").lineLimit(1)
                }
                Picker("Remote branch", selection: $source) {
                    ForEach(remoteBranches) { Text($0.name).tag($0.name) }
                }
                Toggle("Rebase instead of merge", isOn: $rebase)
            }
        }
        .onAppear {
            let current = repo.currentBranch
            if let upstream = current?.upstream, remoteBranches.contains(where: { $0.name == upstream }) {
                source = upstream
            } else if let name = current?.name, let match = remoteBranches.first(where: { $0.branchName == name }) {
                source = match.name
            } else {
                source = remoteBranches.first?.name ?? ""
            }
        }
    }
}

struct CheckoutRemoteSheet: View {
    @ObservedObject var repo: RepositoryModel
    let ref: BranchRef
    @State private var name = ""

    private var conflict: Bool { repo.localBranches.contains { $0.name == name.trimmingCharacters(in: .whitespaces) } }

    var body: some View {
        SheetFrame(title: "Checkout Remote Branch", actionTitle: "Checkout",
                   actionDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty || conflict) {
            let localName = name.trimmingCharacters(in: .whitespaces)
            Task { await repo.checkoutRemote(ref, as: localName) }
        } content: {
            Form {
                LabeledContent("Remote branch") { Label(ref.name, systemImage: "cloud").lineLimit(1) }
                TextField("Local branch name", text: $name)
            }
            Text(conflict ? "A local branch with this name already exists." : "A new local branch tracking \(ref.name) will be created.")
                .font(.callout)
                .foregroundStyle(conflict ? .red : .secondary)
        }
        .onAppear { name = ref.branchName }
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
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(failure.message, forType: .string)
                }
                Spacer()
                Button("OK") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }
}
