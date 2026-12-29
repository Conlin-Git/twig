import AppKit
import TwigCore

/// View 菜单和 Quick Launch 共用当前仓库的操作、勾选与可用状态。
enum HistoryCommand: String, CaseIterable {
    case summary = "Summary", changes = "Changes", tree = "File Tree"
    case hideDetails = "Hide Commit Details"
    case head = "Show HEAD"
    case hideTags = "Hide Tags"
    case hideStashes = "Hide Stashes in Commit List"
    case reflog = "Show Lost Commits (Reflog)"
    case firstParent = "Collapse All Merges (First Parent only)"
    case currentBranch = "Filter Current Branch"
    case clear = "Clear Filter"
    case compare = "Compare Revisions…"
    case records = "Reflog…"

    var inDetails: Bool { mode != nil || self == .hideDetails }
    private var mode: RepositoryModel.DetailMode? {
        switch self {
        case .summary: .commit
        case .changes: .changes
        case .tree: .tree
        default: nil
        }
    }

    var key: String {
        switch self {
        case .summary: "1"
        case .changes: "2"
        case .tree: "3"
        case .hideDetails: "d"
        case .head: "0"
        case .reflog: "."
        case .currentBranch: "a"
        default: ""
        }
    }

    var modifiers: NSEvent.ModifierFlags {
        if mode != nil { return [.command, .option] }
        return self == .head || key.isEmpty ? [.command] : [.command, .shift]
    }

    @MainActor func enabled(in repo: RepositoryModel) -> Bool {
        switch self {
        case .clear: return !repo.filteredRefs.isEmpty || !repo.referencePreferences.hidden.isEmpty
        case .head, .currentBranch: return repo.hasHEAD
        case .reflog: return repo.filteredRefs.isEmpty && repo.referencePreferences.hidden.isEmpty
        case .hideStashes: return repo.filteredRefs.isEmpty
        case .hideDetails: return repo.section == .commits
        case .summary, .changes, .tree: return !repo.commits.isEmpty
        default: return true
        }
    }

    @MainActor func checked(in repo: RepositoryModel) -> Bool {
        switch self {
        case .summary, .changes, .tree: repo.section == .commits && !repo.detailsCollapsed && repo.detailMode == mode
        case .hideDetails: repo.detailsCollapsed
        case .hideTags: !repo.showTagBadges
        case .hideStashes: !repo.includeStashHistory
        case .reflog: repo.includeReflogHistory
        case .firstParent: repo.firstParentOnly
        case .currentBranch: repo.filteredRefs == ["HEAD"]
        default: false
        }
    }

    @MainActor func perform(in repo: RepositoryModel) {
        guard enabled(in: repo) else { return }
        switch self {
        case .summary, .changes, .tree:
            if let mode { repo.detailMode = mode }
            if repo.detailsCollapsed { repo.detailsCollapsed = false }
            if repo.section != .commits { repo.section = .commits }
        case .hideDetails: repo.detailsCollapsed.toggle()
        case .head:
            if let sha = repo.headSHA { repo.revealCommit(sha) }
        case .hideTags: repo.showTagBadges.toggle()
        case .hideStashes: repo.includeStashHistory.toggle()
        case .reflog: repo.includeReflogHistory.toggle()
        case .firstParent: repo.firstParentOnly.toggle()
        case .currentBranch:
            if checked(in: repo) { repo.section = .commits; repo.removeInclusionFilter() }
            else if let sha = repo.headSHA { repo.showHistory(of: "HEAD", at: sha) }
        case .clear: repo.clearFilter()
        case .compare: repo.sheet = .compareRevisions(repo.selectedCommit.map { repo.target($0) })
        case .records: repo.sheet = .reflog
        }
    }
}

@MainActor
extension WorkspaceWindowController {
    @objc func historyCommand(_ sender: NSMenuItem) {
        guard let repo = selected, let command = sender.representedObject as? HistoryCommand else { return }
        command.perform(in: repo)
    }

    @objc func composeCommit(_ sender: Any?) { selected?.composeCommit() }
    @objc func addIgnoreRule(_ sender: Any?) { selected?.sheet = .ignore("") }

    @objc func checkoutBranch(_ sender: Any?) {
        guard let repo = selected, let window, !repo.isBusy, !repo.isMerging else { return }
        CheckoutBranchPanel.show(for: repo, in: window)
    }

    @objc func quickStash(_ sender: Any?) {
        guard let repo = selected, repo.canQuickStash else { return }
        Task { await repo.saveStash(message: "", files: [], stageNewFiles: false) }
    }

    @objc func openTerminal(_ sender: Any?) {
        guard let repo = selected, let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([repo.directory], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in repo.failure = .init(title: "Open in Terminal", message: error.localizedDescription) } }
        }
    }
}
