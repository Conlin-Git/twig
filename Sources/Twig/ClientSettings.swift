import AppKit
import SwiftUI
import TwigCore

struct ClientSettingsView: View {
    @AppStorage("Twig.diff.wrapLines") private var wrap = false
    @AppStorage("Twig.skipAutomaticUpdates") private var skipUpdates = false
    @AppStorage("TwigAppearance") private var appearance = AppearancePreference.Mode.system.rawValue
    var body: some View {
        Form {
            Picker("Appearance", selection: $appearance) {
                ForEach(AppearancePreference.Mode.allCases, id: \.self) { Text($0.title).tag($0.rawValue) }
            }
                .onChange(of: appearance) { AppearancePreference.shared.restore() }
            Toggle("Wrap long lines in diffs", isOn: $wrap)
            Toggle("Check for updates automatically", isOn: Binding(get: { !skipUpdates }, set: { skipUpdates = !$0 }))
            LabeledContent("Git executable") { Text(Git.executable).textSelection(.enabled) }
            Button("Manage Hosting Accounts…") { AppDelegate.shared.accounts(nil) }
        }.formStyle(.grouped)
    }
}

struct AccountsView: View {
    @State private var accounts = HostingAccount.saved
    @State private var service = HostingService.github
    @State private var host = HostingService.github.defaultHost
    @State private var user = ""
    @State private var password = ""
    @State private var selected: String?
    @State private var message = ""
    @State private var busy = false
    @State private var removing = false

    var body: some View {
        VStack(alignment: .leading) {
            List(accounts, selection: $selected) { account in
                HStack { Text(account.host); Spacer(); Text(account.username).foregroundStyle(.secondary) }.tag(account.host)
            }.frame(minHeight: 65)
            HStack {
                Button("New Account") { selected = nil; host = service.defaultHost; user = ""; password = ""; message = "" }
                Button("Remove…") { removing = true }.disabled(selected == nil)
            }
            Form {
                Picker("Provider", selection: $service) { ForEach(HostingService.allCases, id: \.self) { Text($0.rawValue) } }
                    .onChange(of: service) { _, provider in if selected == nil { host = provider.defaultHost } }
                TextField("HTTPS host", text: $host)
                TextField("Username", text: $user)
                SecureField("Access token or app password", text: $password)
            }
            Text("HTTPS credentials are stored in your macOS login keychain.").font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            HStack { Spacer(); Button("Save Account") { update(removing: false) }
                .disabled(HostingAccount(host: host, username: user, service: service) == nil || password.isEmpty) }
        }.padding().disabled(busy)
        .onChange(of: selected) { _, id in
            guard let account = accounts.first(where: { $0.id == id }) else { return }
            service = account.service; host = account.host; user = account.username; password = ""; message = ""
        }.alert("Remove this HTTPS credential from the macOS keychain?", isPresented: $removing) {
            Button("Remove", role: .destructive) { update(removing: true) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func update(removing: Bool) {
        let account = removing ? accounts.first(where: { $0.id == selected }) : HostingAccount(host: host, username: user, service: service)
        guard let account else { return }
        busy = true; message = ""
        Task {
            defer { busy = false }
            do {
                try await account.updateKeychain(password: removing ? nil : password, in: FileManager.default.temporaryDirectory)
                var updated = HostingAccount.saved.filter { $0.id != account.id }
                if !removing { updated.append(account) }
                try HostingAccount.save(updated)
                accounts = updated
                password = ""
                selected = removing ? nil : account.id
                message = removing ? "Credential removed." : "Credential saved."
            } catch { message = error.localizedDescription }
        }
    }
}

struct SSHSettingsView: View {
    let repo: RepositoryModel?
    @State private var current = ""
    @State private var error = ""
    @State private var ready = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(repo?.directory.path ?? "Open a repository to choose its SSH identity.").foregroundStyle(.secondary)
            LabeledContent("Repository SSH command") { Text(current.isEmpty ? "Use Git and SSH defaults" : current).textSelection(.enabled) }
            HStack {
                Button("Use Identity File…") {
                    let panel = NSOpenPanel()
                    panel.title = "Select SSH Identity File"
                    panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh")
                    panel.showsHiddenFiles = true
                    if panel.runModal() == .OK, let url = panel.url {
                        let escaped = url.path.replacingOccurrences(of: "'", with: "'\\''")
                        change("ssh -o IdentitiesOnly=yes -i '" + escaped + "'")
                    }
                }
                Button("Use Default") { change(nil) }.disabled(current.isEmpty)
            }.disabled(repo == nil || !ready)
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            Spacer()
        }.frame(maxWidth: .infinity, alignment: .leading).padding()
        .task {
            guard let repo else { return }
            do {
                current = try await Git.run(["config", "--local", "--get", "core.sshCommand"], in: repo.directory,
                                            readOnly: true, allowedStatus: [0, 1]).text.trimmingCharacters(in: .newlines)
                ready = true
            } catch { self.error = error.localizedDescription }
        }
    }

    private func change(_ command: String?) {
        guard let repo else { return }
        ready = false
        Task {
            defer { ready = true }
            do {
                let args = command.map { ["--replace-all", "core.sshCommand", $0] } ?? ["--unset-all", "core.sshCommand"]
                try await Git.run(["config", "--local"] + args, in: repo.directory, allowedStatus: command == nil ? [0, 5] : [0])
                current = command ?? ""; error = ""
            } catch { self.error = error.localizedDescription }
        }
    }
}
