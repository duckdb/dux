import AppKit
import DuckDBEngine
import Testing
import Workbench
@testable import DuckDB

@Suite @MainActor struct ResultGridJumpTests {
    /// The results area comes with an animation of the split view, and AppKit holds the views of the pane in a
    /// live resize until that animation has ended. It does not end while nothing is displayed (the display
    /// asleep, the screen locked), and a table view in a live resize keeps the rows it had when it is scrolled
    /// to rows above them: every row between the two places got its cells, tens of thousands of rows a jump.
    @Test func jumpsInALiveResizeKeepOnlyTheRowsInSight() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try LocalEngine(configuration: .init(resultStoreDirectory: directory.appendingPathComponent("results"), threads: 2))
        let instance = try await engine.open(.memory, options: .init(autoinstallExtensions: false))
        let session = try instance.newSession()
        let rowCount = 100_000
        guard case .result(let result) = await session.run("SELECT i AS id, i * 2 AS twice, 'note ' || i AS note, i % 7 AS weekday FROM range(\(rowCount)) t(i)", onProgress: nil).status else {
            Issue.record("Expected a query result")
            await instance.close()
            return
        }
        _ = NSApplication.shared
        let grid = ResultGridViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = grid
        window.setContentSize(NSSize(width: 800, height: 400))
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        grid.show(ResultSlot(result))
        grid.view.layoutSubtreeIfNeeded()
        func table(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView { return table }
            return view.subviews.lazy.compactMap { table(in: $0) }.first
        }
        let rows = try #require(table(in: grid.view))
        let clip = try #require(rows.superview)
        let deadline = ContinuousClock.now + TestTiming.patience
        while grid.cache?.isLoaded(row: 0) != true && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(rows.numberOfRows == rowCount && rows.visibleRect.height > 100)
        window.displayIfNeeded()
        let inSight = grid.cellViewCountForChecks
        try #require(inSight > 0)

        // What the split view's animation does to the pane's views at its start, and undoes at its end
        // (there is no other way to it than a window that is resized by hand).
        let start = NSSelectorFromString("_startLiveResize"), end = NSSelectorFromString("_endLiveResize")
        try #require(grid.view.responds(to: start) && grid.view.responds(to: end))
        grid.view.perform(start)
        defer { grid.view.perform(end) }
        try #require(clip.inLiveResize, "the views are not in a live resize: this test has not the state it is about")

        // Down, and then up again by two thousand rows a jump (a drag of the scroller, Page Up held, Command-Up).
        for row in [60_000, 58_000, 56_000, 20_000, 18_000, 99_000, 97_000, 0] {
            grid.scroll(toRow: row)
            window.displayIfNeeded()
            let cells = grid.cellViewCountForChecks
            #expect(cells <= inSight * 3, "scrolled to row \(row), \(cells) cells have views (\(inSight) at the start)")
            // (Each further jump would add the rows up to the next place.)
            if cells > inSight * 3 { break }
        }
        grid.show(nil)
        await instance.close()
    }
}
