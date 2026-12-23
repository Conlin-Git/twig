import XCTest
@testable import TwigCore

final class CommitGraphTests: XCTestCase {
    private func commit(_ sha: String, _ parents: [String]) -> Commit {
        Commit(sha: sha, parents: parents, author: "", email: "", date: .distantPast, refs: [], subject: sha)
    }

    /// Independent, full-width array layout as used before compacting the graph.
    private func assertSameLayout(_ commits: [Commit], file: StaticString = #filePath, line: UInt = #line) {
        let graph = CommitGraph.layout(commits)
        var lanes: [String?] = []
        var width = 1
        XCTAssertEqual(graph.rows.count, commits.count, file: file, line: line)
        for (commit, row) in zip(commits, graph.rows) {
            let before = lanes
            let node = lanes.firstIndex(of: commit.sha) ?? lanes.firstIndex(of: nil) ?? lanes.count
            if node == lanes.count { lanes.append(nil) }
            for column in lanes.indices where lanes[column] == commit.sha { lanes[column] = nil }
            lanes[node] = commit.parents.first
            for parent in commit.parents.dropFirst() where !lanes.contains(parent) {
                if let free = lanes.firstIndex(of: nil) { lanes[free] = parent } else { lanes.append(parent) }
            }
            while let last = lanes.last, last == nil { lanes.removeLast() }

            XCTAssertEqual(row.before, before, file: file, line: line)
            XCTAssertEqual(row.after, lanes, file: file, line: line)
            XCTAssertEqual(row.column, node, file: file, line: line)
            let used = max(node + 1, before.count, lanes.count)
            XCTAssertEqual(row.usedColumns, used, file: file, line: line)
            width = max(width, used)

            // Reproduce the original Canvas drawing order. At each visible x
            // coordinate, only the last stroke of each shape can remain on top.
            var joins: [Int: Int] = [:], leaves: [Int: Int] = [:], passes: [Int: Int] = [:]
            for (index, target) in before.enumerated() where target != nil {
                let x = min(index, CommitGraph.displayColumns - 1)
                if target == commit.sha { joins[x] = index } else { passes[x] = index }
            }
            for (index, target) in lanes.enumerated() {
                if let target, commit.parents.contains(target) { leaves[min(index, CommitGraph.displayColumns - 1)] = index }
            }
            let drawing = row.drawingLanes
            XCTAssertEqual(drawing.map(\.column), drawing.map(\.column).sorted(), file: file, line: line)
            XCTAssertEqual(drawing.filter(\.incoming).map(\.column), joins.values.sorted(), file: file, line: line)
            XCTAssertEqual(drawing.filter(\.outgoing).map(\.column), leaves.values.sorted(), file: file, line: line)
            XCTAssertEqual(drawing.filter(\.through).map(\.column), passes.values.sorted(), file: file, line: line)
        }
        XCTAssertEqual(graph.width, width, file: file, line: line)
    }

    func testLinearDisconnectedAndTruncatedHistory() {
        assertSameLayout([])
        assertSameLayout([commit("a", ["b"]), commit("b", []), commit("root", []), commit("c", ["unloaded"])])
    }

    func testMergeAndLaneReuseAcrossTheVisibleBoundary() {
        // Octopus merge, holes, duplicate pending parents and off-screen joins.
        var commits = [commit("merge", (0..<60).map { "side-\($0)" })]
        for i in (0..<60).reversed() {
            let parents = i.isMultiple(of: 3) ? [] : ["shared-\(i % 5)"]
            commits.append(commit("side-\(i)", parents))
            if i.isMultiple(of: 7) { commits.append(commit("extra-\(i)", ["shared-0", "shared-1"])) }
        }
        commits += (0..<5).map { commit("shared-\($0)", []) }
        assertSameLayout(commits)
        let full = CommitGraph.layout(commits)
        for split in [1, 20, 44, 63] {
            let first = CommitGraph.layout(Array(commits[..<split]))
            let next = CommitGraph.layout(Array(commits[split...]), startingLanes: first.rows.last!.after)
            XCTAssertEqual(first.rows + next.rows, full.rows)
            XCTAssertEqual(max(first.width, next.width), full.width)
        }
    }

    func testFastAndCompactLayoutsAtDisplayThreshold() {
        for count in [23, 24, 25] {
            var commits = (0..<count).map { commit("tip-\($0)", ["shared", "root-\($0 % 2)"]) }
            commits += [commit("shared", ["root-0"]), commit("root-1", []), commit("root-0", [])]
            assertSameLayout(commits)
            let chain = (0..<count).map { commit("tip-\($0)", ["root"]) } + [commit("root", [])]
            assertSameLayout(chain)
        }
    }

    func testThousandsOfPendingParentsKeepTheDrawingBounded() {
        let tipCount = 2999
        let commits = (0..<tipCount).map { commit("tip-\($0)", ["base"]) } + [commit("base", [])]
        let graph = CommitGraph.layout(commits)
        XCTAssertEqual(graph.width, tipCount)
        XCTAssertEqual(graph.rows.last?.before, Array(repeating: "base", count: tipCount))
        XCTAssertEqual(graph.rows.last?.after, [])
        // Up to three different shapes overlap at the final visible column.
        XCTAssertTrue(graph.rows.allSatisfy { $0.drawingLanes.count <= CommitGraph.displayColumns + 2 })
        XCTAssertEqual(graph.rows.last?.drawingLanes.last?.column, tipCount - 1)
    }
}
