import AppKit
import DuckDBEngine
import Testing
import Workbench
@testable import DuckDB

@Suite @MainActor struct InlineResultGridTests {
    @Test func nestedBranchesGrowOnlyTheirOwnResultRow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try LocalEngine(configuration: .init(resultStoreDirectory: directory.appendingPathComponent("results"), threads: 2))
        let instance = try await engine.open(.memory, options: .init(autoinstallExtensions: false))
        let session = try instance.newSession()
        let sql = "SELECT i AS id, {'items': [i, i + 1], 'price': 1.50} AS payload, {'a': [3, 4]}::VARIANT AS v FROM range(2) r(i)"
        guard case .result(let result) = await session.run(sql, onProgress: nil).status else {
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
        let deadline = ContinuousClock.now + TestTiming.patience
        while grid.cache?.isLoaded(row: 0) != true && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }

        func cell(row: Int = 0, column: Int) throws -> GridCellView {
            try #require(rows.view(atColumn: column, row: row, makeIfNecessary: true) as? GridCellView)
        }

        // Click the text inside the cell. Line zero is the value itself.
        func click(column: Int, line: Int = 0) throws {
            let view = try cell(column: column)
            let rect = view.lineRect(line)
            let location = view.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(NSEvent.mouseEvent(with: type, location: location, modifierFlags: [], timestamp: 0,
                                                            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            grid.view.layoutSubtreeIfNeeded()
        }

        try #require(rows.numberOfRows == 2)
        let collapsed = rows.rect(ofRow: 0).height
        try click(column: 2)
        let structHeight = rows.rect(ofRow: 0).height
        #expect(rows.numberOfRows == 2 && structHeight > collapsed)
        #expect(try cell(column: 2).lines.map(\.label.plainText) == ["items", "price"])

        try click(column: 2, line: 1) // items
        let arrayHeight = rows.rect(ofRow: 0).height
        #expect(rows.numberOfRows == 2 && arrayHeight > structHeight)
        #expect(rows.rect(ofRow: 1).minY >= rows.rect(ofRow: 0).maxY)
        #expect(rows.rect(ofRow: 1).height == collapsed)
        #expect(try cell(row: 1, column: 1).accessibilityValue() as? String == "1")

        // Two open cells share the same row. Closing the taller tree leaves the other one open.
        try click(column: 3)
        let variantDeadline = ContinuousClock.now + TestTiming.patience
        while try cell(column: 3).lines.first?.label.plainText != "a", .now < variantDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        try click(column: 3, line: 1) // a
        #expect(try cell(column: 3).lines.last?.preview.plainText == "4")
        #expect(rows.rect(ofRow: 0).height == arrayHeight)
        try click(column: 2)
        #expect(rows.rect(ofRow: 0).height > collapsed && rows.rect(ofRow: 0).height < arrayHeight)
        try click(column: 3)
        #expect(rows.numberOfRows == 2 && rows.rect(ofRow: 0).height == collapsed)
        #expect(!grid.isInspecting)
        grid.show(nil)
        await instance.close()
    }

    @Test func anotherOrderKeepsWhatIsExpandedWithItsRow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try LocalEngine(configuration: .init(resultStoreDirectory: directory.appendingPathComponent("results"), threads: 2))
        let instance = try await engine.open(.memory, options: .init(autoinstallExtensions: false))
        let session = try instance.newSession()
        guard case .result(let result) = await session.run("SELECT i AS id, {'items': [i, i + 1], 'price': 1.50} AS payload FROM range(3) r(i)", onProgress: nil).status else {
            Issue.record("Expected a query result")
            await instance.close()
            return
        }
        _ = NSApplication.shared
        let grid = ResultGridViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = grid
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        let slot = ResultSlot(result)
        grid.show(slot)
        grid.view.layoutSubtreeIfNeeded()
        func loaded() async throws {
            let deadline = ContinuousClock.now + TestTiming.patience
            while grid.cache?.isLoaded(row: 0) != true && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            grid.view.layoutSubtreeIfNeeded()
        }
        try await loaded()
        let collapsed = grid.heightForChecks(ofRow: 0)
        #expect(grid.toggleExpansion(at: GridCell(row: 0, column: 1)))
        let open = grid.heightForChecks(ofRow: 0)
        #expect(open > collapsed && grid.heightForChecks(ofRow: 2) == collapsed)

        // Descending by id: the first row of the result is the last one on screen, and still open.
        await slot.toggleSort(column: 0)
        await slot.toggleSort(column: 0)
        grid.show(slot)
        try await loaded()
        #expect(grid.cache?.text(row: 2, column: 0) == .some("0"))
        #expect(grid.heightForChecks(ofRow: 2) == open && grid.heightForChecks(ofRow: 0) == collapsed)
        #expect(grid.displayedLineCount == 5)
        // Collapsed where it now lies, it is collapsed in the first order too.
        #expect(grid.toggleExpansion(at: GridCell(row: 2, column: 1)))
        await slot.toggleSort(column: 0)
        grid.show(slot)
        try await loaded()
        #expect((0..<3).allSatisfy { grid.heightForChecks(ofRow: $0) == collapsed } && grid.displayedLineCount == 3)
        grid.show(nil)
        await instance.close()
    }

    /// Another result in the same grid (the statement run again, the next one of a script, an earlier result
    /// chosen from the strip): none of its values is expanded, whatever was in the result before it.
    @Test func anotherResultStartsWithNothingExpanded() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = try LocalEngine(configuration: .init(resultStoreDirectory: directory.appendingPathComponent("results"), threads: 2))
        let instance = try await engine.open(.memory, options: .init(autoinstallExtensions: false))
        let session = try instance.newSession()
        func run(_ sql: String) async throws -> ResultHandle {
            guard case .result(let result) = await session.run(sql, onProgress: nil).status else { throw CancellationError() }
            return result
        }
        let first = try await run("SELECT i AS id, {'items': [i, i + 1], 'price': 1.50} AS payload FROM range(3) r(i)")
        let second = try await run("SELECT i AS id, {'items': [i, i + 1], 'price': 2.50} AS payload FROM range(3) r(i)")
        let third = try await run("SELECT i AS number, {'name': 'n' || i} AS other, i AS again FROM range(3) r(i)")
        _ = NSApplication.shared
        let grid = ResultGridViewController()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentViewController = grid
        window.setFrameOrigin(NSPoint(x: -30_000, y: -30_000))
        window.orderBack(nil)
        defer { window.orderOut(nil) }
        func show(_ result: ResultHandle) async throws {
            grid.show(ResultSlot(result))
            let deadline = ContinuousClock.now + TestTiming.patience
            while grid.cache?.isLoaded(row: 0) != true && .now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            grid.view.layoutSubtreeIfNeeded()
        }
        try await show(first)
        let collapsed = grid.heightForChecks(ofRow: 1)
        #expect(grid.toggleExpansion(at: GridCell(row: 0, column: 1)))
        #expect(grid.heightForChecks(ofRow: 0) > collapsed && grid.displayedLineCount == 5)

        // The same columns, and then other ones.
        for result in [second, third] {
            try await show(result)
            #expect((0..<3).allSatisfy { grid.heightForChecks(ofRow: $0) == collapsed })
            #expect(grid.displayedLineCount == 3 && grid.linesForChecks(row: 0, column: 1).isEmpty)
            #expect(grid.toggleExpansion(at: GridCell(row: 0, column: 1)))
            #expect(grid.heightForChecks(ofRow: 0) > collapsed)
        }
        #expect(grid.linesForChecks(row: 0, column: 1).last?.contains("name") == true)
        grid.show(nil)
        await instance.close()
    }
}
