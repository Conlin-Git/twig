import AppKit
import Darwin
import SwiftUI
import XCTest
@testable import Twig
import TwigCore

/// TWIG_STRESS=1 swift test -c release --filter LargeRepositoryTests
/// 测试宿主实际展示文件列表，窗口在屏幕外。所有 Git 写入都只作用于临时仓库。
final class LargeRepositoryTests: XCTestCase {
    private func footprintMiB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        precondition(result == KERN_SUCCESS)
        return Double(info.phys_footprint) / 1_048_576
    }

    private func fixture(_ root: URL) async throws -> (main: String, topic: String) {
        func git(_ args: [String]) async throws -> String {
            try await Git.run(args, in: root).text.trimmingCharacters(in: .newlines)
        }
        _ = try await git(["init", "-q", "-b", "main"])
        for (key, value) in [("user.name", "Test"), ("user.email", "test@example.invalid"),
                             ("commit.gpgsign", "false"), ("core.hooksPath", "/dev/null")] {
            _ = try await git(["config", key, value])
        }
        func version(_ name: String) async throws -> String {
            for i in 0..<1000 {
                try Data("\(name) \(i)\n".utf8).write(to: root.appendingPathComponent("file\(i).txt"))
            }
            _ = try await git(["add", "-A"])
            _ = try await git(["commit", "-qm", name])
            return try await git(["rev-parse", "HEAD"])
        }
        _ = try await version("base")
        _ = try await git(["switch", "-qc", "topic"])
        let topic = try await version("topic")
        _ = try await git(["switch", "-q", "main"])
        let main = try await version("main")
        return (main, topic)
    }

    @MainActor private func table(in view: NSView, minimumRows: Int) -> NSTableView? {
        if let table = view as? NSTableView, table.numberOfRows >= minimumRows { return table }
        for child in view.subviews {
            if let match = table(in: child, minimumRows: minimumRows) { return match }
        }
        return nil
    }

    @MainActor
    private func scroll(_ table: NSTableView, in host: NSView) async throws {
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        let clip = scroll.contentView
        let extent = max(0, table.bounds.height - clip.bounds.height)
        XCTAssertGreaterThan(extent, 100_000)
        let clock = ContinuousClock()
        var intervals: [Double] = [], work: [Double] = []
        var previous = clock.now
        func ms(_ d: Duration) -> Double {
            Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15
        }
        for step in 0..<361 {
            let start = clock.now
            if step > 0 { intervals.append(ms(previous.duration(to: start))) }
            previous = start
            let fraction = Double(step <= 180 ? step : 360 - step) / 180
            autoreleasepool {
                clip.scroll(to: NSPoint(x: 0, y: extent * fraction))
                scroll.reflectScrolledClipView(clip)
                host.layoutSubtreeIfNeeded()
                host.displayIfNeeded()
                CATransaction.flush()
            }
            if step == 180 {
                let visible = table.rows(in: clip.documentVisibleRect)
                XCTAssertGreaterThan(NSMaxRange(visible), table.numberOfRows - 10)
                let cell = try XCTUnwrap(table.view(atColumn: 0, row: visible.location, makeIfNecessary: false) as? NSTableCellView)
                XCTAssertFalse(cell.textField?.stringValue.isEmpty ?? true)
                XCTAssertGreaterThan(cell.textField?.bounds.width ?? 0, 20)
            }
            work.append(ms(start.duration(to: clock.now)))
            try await clock.sleep(until: start + .microseconds(16_667), tolerance: .zero)
        }
        func percentile(_ samples: [Double], _ p: Double) -> Double {
            samples.sorted()[Int(Double(samples.count - 1) * p)]
        }
        print(String(format: "TWIG_SCROLL rows=%d interval_p95_ms=%.2f interval_p99_ms=%.2f interval_max_ms=%.2f work_p95_ms=%.2f over_50ms=%d",
                     table.numberOfRows, percentile(intervals, 0.95), percentile(intervals, 0.99),
                     intervals.max()!, percentile(work, 0.95), intervals.filter { $0 > 50 }.count))
        XCTAssertLessThan(percentile(intervals, 0.95), 33.4)
    }

    @MainActor
    func testScrollAndResolveOneThousandConflicts() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["TWIG_STRESS"] == "1", "Set TWIG_STRESS=1 for the full UI stress test")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("twig-stress-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let revisions = try await fixture(root)
        let model = RepositoryModel(info: try await RepositoryInfo.resolve(root.path))
        _ = NSApplication.shared
        let host = NSHostingView(rootView: RepositoryContentView(repo: model))
        let window = NSPanel(contentRect: NSRect(x: -10_000, y: -10_000, width: 1100, height: 740),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.contentView = host
        window.placeQuietly()
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        host.layoutSubtreeIfNeeded()
        await model.refresh()
        let topic = try XCTUnwrap(model.branches.first { $0.name == "topic" })
        await model.merge(model.target(topic), type: .default)
        XCTAssertEqual(model.conflictedFiles.count, 1000)
        model.failure = nil
        let extra = root.appendingPathComponent("untracked")
        try FileManager.default.createDirectory(at: extra, withIntermediateDirectories: true)
        for i in 0..<11000 { try Data().write(to: extra.appendingPathComponent("extra\(i)")) }
        await model.refresh()
        for _ in 0..<100 {
            host.layoutSubtreeIfNeeded()
            if table(in: host, minimumRows: 12000) != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let list = try XCTUnwrap(table(in: host, minimumRows: 12000))
        try await scroll(list, in: host)
        guard let tableDelegate = list.delegate as? ChangeFileTable.Coordinator else {
            return XCTFail("Expected the working tree file table")
        }
        let last = list.numberOfRows - 1
        list.selectRowIndexes([last - 1, last], byExtendingSelection: false)
        XCTAssertEqual(model.selectedChangeIDs, Set(model.unstagedRows.suffix(2).map(\.id)))
        let menu = try XCTUnwrap(tableDelegate.menu(for: list.selectedRowIndexes))
        XCTAssertNotNil(menu.item(withTitle: "Stash 2 Files…"))
        XCTAssertFalse(try XCTUnwrap(menu.item(withTitle: "Discard Changes…")).isEnabled)
        XCTAssertTrue(tableDelegate.clickFolder(0, in: list))
        XCTAssertEqual(model.unstagedRows.count, 1001)
        XCTAssertTrue(tableDelegate.clickFolder(0, in: list))
        XCTAssertEqual(model.unstagedRows.count, 12001)

        try FileManager.default.removeItem(at: extra)
        await model.refresh()
        let baseline = footprintMiB()
        var peak = baseline
        let sampler = Task {
            while !Task.isCancelled {
                peak = max(peak, footprintMiB())
                try await Task.sleep(for: .milliseconds(50))
            }
        }
        defer { sampler.cancel() }
        for i in 1...1000 {
            let file = try XCTUnwrap(model.conflictedFiles.first)
            model.selectedChangeIDs = [file.id]
            if i.isMultiple(of: 2) {
                let document = try await ConflictDocument.load(path: file.path, in: root)
                await model.resolve(file, document: document, choices: [0: [.theirs]])
            } else {
                await model.resolve(file, using: .theirs)
            }
            XCTAssertNil(model.failure)
            XCTAssertEqual(model.conflictedFiles.count, 1000 - i)
            XCTAssertEqual(model.status.staged.count, i)
            if i % 100 == 0 {
                // 同时核对屏幕上的未暂存行数，避免只验证模型而漏掉 AppKit 未刷新的情况。
                for _ in 0..<20 where list.numberOfRows != 1000 - i {
                    host.layoutSubtreeIfNeeded()
                    try await Task.sleep(for: .milliseconds(10))
                }
                XCTAssertEqual(list.numberOfRows, 1000 - i)
                print(String(format: "TWIG_MEMORY resolved=%d current_MiB=%.1f peak_MiB=%.1f", i, footprintMiB(), peak))
                fflush(stdout)
            }
        }
        await model.commit()
        XCTAssertNil(model.failure)
        XCTAssertNil(model.mergeState)
        XCTAssertTrue(model.status.isEmpty)
        let result = try await Git.run(["rev-parse", "HEAD^1", "HEAD^2", "HEAD^{tree}"], in: root).text
        let tree = try await Git.run(["rev-parse", revisions.topic + "^{tree}"], in: root).text
        XCTAssertEqual(result, revisions.main + "\n" + revisions.topic + "\n" + tree)
        print(String(format: "TWIG_MEMORY baseline_MiB=%.1f peak_MiB=%.1f final_MiB=%.1f", baseline, peak, footprintMiB()))
        XCTAssertLessThan(peak - baseline, 256)
    }
}
