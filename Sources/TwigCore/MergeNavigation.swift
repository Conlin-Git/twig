public extension MergeCollapse {
    /// Return the collapsed merges whose non-first-parent side contains the selected commit.
    /// A reverse date-order pass visits every parent before its children.
    static func enclosing(_ sha: String, in commits: [Commit], collapsed: Set<String>) -> Set<String> {
        var descendants: Set<String> = [sha]
        var result = Set<String>()
        for commit in commits.reversed() where commit.parents.contains(where: descendants.contains) {
            if collapsed.contains(commit.sha), let first = commit.parents.first, !descendants.contains(first) {
                result.insert(commit.sha)
            }
            descendants.insert(commit.sha)
        }
        return result
    }

}
