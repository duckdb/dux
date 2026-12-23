// A result's grid without a view (`GridSession`), on the engine that is linked in: rows as a view draws
// them, the selection under keys and the pointer, nested values and maps folded out in place and kept with
// their rows in another order, the widths of columns, and a value shown whole (`CellInspection`).
import Foundation
import Testing
import DuckDBEngine
import Geometry
@testable import Workbench

@Suite @MainActor struct TheGridOfAResultWithoutAView {
    nonisolated static let table = """
        SELECT i, 'name ' || i AS name, [i, i + 1, i + 2] AS list, {'a': i, 'b': ['x', NULL]} AS s,
               CASE WHEN i % 10 = 3 THEN NULL ELSE ('POINT (' || (i % 100) || ' ' || (i % 50) || ')')::GEOMETRY('OGC:CRS84') END AS g,
               i * 1.5 AS amount
        FROM range(5000) r(i)
        """

    static func session(_ sandbox: OnTheRealEngine.Sandbox, _ sql: String = table) async throws -> (Instance, GridSession) {
        let (instance, handle) = try await TheGeometryCellsOfAResult.result(sandbox, sql)
        let session = GridSession(handle: handle)
        session.want(rows: 0..<40)
        await TheGeometryCellsOfAResult.wait { session.row(0, columns: 0..<1) != nil }
        return (instance, session)
    }

    static func cells(_ session: GridSession, _ row: Int) -> [Any] { session.row(row, columns: 0..<session.columns.count)?["cells"] as? [Any] ?? [] }

    @Test func rowsAreDescribedForAViewAndOnlyThePagesInSightAreRead() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        #expect(session.rowCount == 5000 && session.columns.count == 6)
        let row = try #require(session.row(2, columns: 0..<6))
        #expect(row["r"] as? Int == 2 && row["n"] as? String == "3" && row["id"] as? Int == 2 && row["extra"] == nil && row["map"] == nil)
        let cells = row["cells"] as? [Any] ?? []
        #expect(cells[0] as? String == "2" && cells[1] as? String == "name 2")
        // A list is its summary in runs, and can be folded out.
        let list = try #require(cells[2] as? [String: Any])
        #expect(list["t"] as? String == "[2, 3, …]" || list["t"] as? String == "[2, 3, 4]")
        #expect(list["x"] as? Bool == true && list["o"] == nil)
        #expect((list["runs"] as? [[String]])?.first == ["punctuation", "["])
        // A row far away is not here, and asking for it does not read what lies between.
        #expect(session.row(4000, columns: 0..<6) == nil)
        session.want(rows: 4000..<4040)
        await TheGeometryCellsOfAResult.wait { session.row(4000, columns: 0..<1) != nil }
        #expect(session.cache.fetchCount <= 4)
        #expect(session.row(2000, columns: 0..<1) == nil)
        // NULL is null; a column out of sight is not described.
        await TheGeometryCellsOfAResult.wait { session.row(3, columns: 0..<1) != nil }
        #expect(Self.cells(session, 3)[4] is NSNull)
        #expect((session.row(3, columns: 1..<3)?["cells"] as? [Any])?.count == 2)
        await instance.close()
    }

    @Test func aNestedValueFoldsOutInPlaceAndStaysWithItsRowInAnotherOrder() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        var changes = 0
        session.onChange = { _ in changes += 1 }
        #expect(session.canExpand(GridCell(row: 5, column: 3)) && !session.canExpand(GridCell(row: 5, column: 1)))
        #expect(session.toggle(GridCell(row: 5, column: 3)))
        #expect(changes > 0)
        var cell = try #require(Self.cells(session, 5)[3] as? [String: Any])
        #expect(cell["o"] as? Bool == true && cell["head"] as? String == "{2 fields}")
        var lines = cell["lines"] as? [[String: Any]] ?? []
        #expect(lines.count == 2 && lines[1]["c"] as? Bool == true && lines[1]["e"] == nil)
        #expect((lines[0]["runs"] as? [[String]])?.map { $0[1] }.joined() == "a: 5")
        #expect(session.row(5, columns: 0..<1)?["extra"] as? Int == 2)
        // The line that holds a list opens as well.
        #expect(session.toggle(GridCell(row: 5, column: 3), child: 1))
        cell = try #require(Self.cells(session, 5)[3] as? [String: Any])
        lines = cell["lines"] as? [[String: Any]] ?? []
        #expect(lines.count == 4 && lines[1]["e"] as? Bool == true && lines[2]["d"] as? Int == 1)
        // A scalar cell has nothing to fold out.
        #expect(!session.toggle(GridCell(row: 5, column: 1)))
        // Sorted the other way round, row 5 of the result is far down, and still open.
        let sorted = try await session.handle.sorted(by: [SortKey(column: 0, ascending: false)])
        session.show(sorted)
        session.want(rows: 4980..<5000)
        await TheGeometryCellsOfAResult.wait { session.row(4994, columns: 0..<1) != nil }
        #expect(Self.cells(session, 4994)[0] as? String == "5")
        #expect((Self.cells(session, 4994)[3] as? [String: Any])?["o"] as? Bool == true)
        #expect(session.row(4994, columns: 0..<1)?["extra"] as? Int == 4)
        await instance.close()
    }

    @Test func keysAndThePointerMoveTheSelectionAsInASpreadsheet() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        // The first arrow selects the first visible row's first cell.
        #expect(session.key("Down", firstVisibleRow: 7) == .done)
        #expect(session.selection == GridSelection(anchor: GridCell(row: 7, column: 0)))
        _ = session.key("Down")
        _ = session.key("Right", shift: true)
        _ = session.key("Down", shift: true)
        #expect(session.selection == GridSelection(anchor: GridCell(row: 8, column: 0), focus: GridCell(row: 9, column: 1)))
        #expect(session.selectionSummary.hasPrefix("2 × 2 cells · count 4"))
        // With the key for the edge, to the last row; End and Home; a page.
        _ = session.key("Down", command: true)
        #expect(session.selection?.focus == GridCell(row: 4999, column: 1) && session.selection?.isSingleCell == true)
        _ = session.key("Home")
        #expect(session.selection?.focus.row == 0)
        _ = session.key("PageDown", pageRows: 20)
        #expect(session.selection?.focus.row == 19)
        // The pointer: a cell, Shift for a rectangle, a row's number for the row, a drag from it for rows.
        session.pointerDown(row: 3, column: 1, extending: false)
        session.pointerDown(row: 6, column: 5, extending: true)
        #expect(session.selection?.rows == 3...6 && session.selection?.columns == 1...5)
        session.pointerDown(row: 10, column: -1, extending: false)
        session.pointerDragged(row: 12, column: 2)
        #expect(session.selection?.rows == 10...12 && session.selection?.columns == 0...5)
        // A click with the other button inside the selection keeps it; outside it selects that cell.
        session.contextClick(row: 11, column: 2)
        #expect(session.selection?.rows == 10...12)
        session.contextClick(row: 20, column: 2)
        #expect(session.selection == GridSelection(anchor: GridCell(row: 20, column: 2)))
        #expect(session.selectionSummary == "row 21")
        // One column of numbers: its sum.
        session.select(column: 0)
        #expect(session.selection?.rows == 0...4999)
        session.pointerDown(row: 0, column: 5, extending: false)
        session.pointerDown(row: 2, column: 5, extending: true)
        #expect(session.selectionSummary == "3 × 1 cells · count 3 · sum 4.5 · avg 1.5 · min 0 · max 3")
        _ = session.key("A", command: true)
        #expect(session.selection?.cellCount == 30000 && session.selectionSummary == "5,000 × 6 cells")
        #expect(session.key("Escape") == .escape && session.key("X") == .none)
        await instance.close()
    }

    @Test func arrowsFoldANestedValueOutAndWalkItsLinesAndSpaceShowsAScalarWhole() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        session.pointerDown(row: 4, column: 3, extending: false)
        #expect(session.key("Right") == .done)
        #expect(session.nested.isExpanded(GridCell(row: 4, column: 3)) && session.selection?.focus == GridCell(row: 4, column: 3))
        // Down goes through the lines before it leaves the row; right opens the line that holds a list.
        _ = session.key("Down")
        _ = session.key("Down")
        #expect(session.focusedChild == 1 && session.selection?.focus.row == 4)
        #expect(session.key("Right") == .done && session.nested.lines(GridCell(row: 4, column: 3)).count == 4)
        // Left closes it, left again goes to the cell's own line... which is the cell; then closes the cell.
        _ = session.key("Left")
        #expect(session.nested.lines(GridCell(row: 4, column: 3)).count == 2 && session.focusedChild == 1)
        _ = session.key("Left")
        #expect(session.focusedChild == nil)
        _ = session.key("Left")
        #expect(!session.nested.isExpanded(GridCell(row: 4, column: 3)))
        // With nothing left to fold in, the arrow moves on.
        _ = session.key("Left")
        #expect(session.selection?.focus == GridCell(row: 4, column: 2))
        // Space folds a nested value; on a scalar it asks for the value whole.
        #expect(session.key("Space") == .done && session.nested.isExpanded(GridCell(row: 4, column: 2)))
        session.pointerDown(row: 4, column: 1, extending: false)
        #expect(session.key("Space") == .inspect && session.key("Enter") == .inspect)
        // Option (Alt): every level at once.
        session.pointerDown(row: 9, column: 3, extending: false)
        _ = session.key("Right", option: true)
        #expect(session.nested.lines(GridCell(row: 9, column: 3)).count == 4)
        await instance.close()
    }

    @Test func aGeometryHasItsSketchAndItsMapUnderTheRow() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        // Asked for, the cell waits; then it has label and sketch.
        let first = try #require(Self.cells(session, 4)[4] as? [String: Any])
        #expect(first["wait"] as? Bool == true && first["x"] as? Bool == true)
        await TheGeometryCellsOfAResult.wait { (Self.cells(session, 4)[4] as? [String: Any])?["g"] != nil }
        let cell = try #require(Self.cells(session, 4)[4] as? [String: Any])
        let described = try #require(cell["g"] as? [String: Any])
        #expect(described["label"] as? String == "POINT 4.00, 4.00" && cell["t"] as? String == "POINT 4.00, 4.00")
        let sketch = try #require(described["sketch"] as? [String: Any])
        #expect(sketch["w"] as? Double == 40 && sketch["h"] as? Double == 18 && (sketch["dots"] as? [Double])?.count == 2)
        // The map opens under the row with Space, closes with the left arrow; NULL has none.
        session.pointerDown(row: 4, column: 4, extending: false)
        #expect(session.key("Space") == .done)
        #expect((session.row(4, columns: 0..<1)?["map"] as? [String: Any])?["height"] as? Double == GeometryCells.mapHeight)
        session.setMapHeight(5000, row: 4)
        #expect((session.row(4, columns: 0..<1)?["map"] as? [String: Any])?["height"] as? Double == 900)
        #expect((Self.cells(session, 4)[4] as? [String: Any])?["o"] as? Bool == true)
        guard case .geometry(let content) = await session.geometryForMap(GridCell(row: 4, column: 4)) else { Issue.record("no geometry"); return }
        #expect(content.title == "Map: g, row 5" && content.crs == "OGC:CRS84" && content.items.count == 1)
        _ = session.key("Left")
        #expect(session.row(4, columns: 0..<1)?["map"] == nil)
        session.pointerDown(row: 3, column: 4, extending: false)
        #expect(session.key("Space") == .inspect)
        guard case .note(let note) = await session.geometryForMap(GridCell(row: 3, column: 4)) else { Issue.record("a geometry for NULL"); return }
        #expect(note == "NULL")
        // "Show on Map": the geometries of the selection, NULLs left out, with what the window is called.
        session.pointerDown(row: 0, column: 3, extending: false)
        #expect(session.selectedGeometryColumns.isEmpty)
        session.pointerDown(row: 9, column: 4, extending: true)
        #expect(session.selectedGeometryColumns == [4])
        let shown = try #require(await session.selectedGeometries())
        #expect(shown.items.count == 9 && shown.title == "Map: 9 geometries of g")
        #expect(GridSession.mapTitle(count: 1, column: "g", skipped: 2, cut: true) == "Map: 1 geometry of g (the first of the selection), 2 not drawn")
        await instance.close()
    }

    @Test func columnsAreFittedToTheFirstRowsAndAHandKeepsItsWidth() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let sql = "SELECT i, repeat('x', CASE WHEN i < 300 THEN 5 ELSE 30 END) AS t, repeat('y', 500) AS long FROM range(2000) r(i)"
        let (instance, session) = try await Self.session(sandbox, sql)
        #expect(session.widthsFitted)
        let metrics = session.metrics
        // A narrow column is as wide as its header asks at least; a long one stops at the limit.
        #expect(session.widths[0] == metrics.headerRange.lowerBound && session.widths[2] == metrics.limit)
        let narrow = session.widths[1]
        #expect(narrow < 100)
        // Longer values scroll into sight: the column grows, and never shrinks again.
        session.want(rows: 300..<340)
        await TheGeometryCellsOfAResult.wait { session.row(300, columns: 0..<1) != nil }
        var told = 0
        session.onWidths = { told += 1 }
        session.growWidths(rows: 300..<340, columns: 0..<3)
        #expect(session.widths[1] == (30 * metrics.character + metrics.padding).rounded(.up) && told == 1)
        session.growWidths(rows: 0..<40, columns: 0..<3)
        #expect(session.widths[1] > narrow && told == 1)
        // A hand's width stays, within what a hand may do; a fit by hand takes the rows in sight.
        session.setWidth(10, column: 1)
        #expect(session.widths[1] == metrics.handRange.lowerBound)
        session.growWidths(rows: 300..<340, columns: 0..<3)
        #expect(session.widths[1] == metrics.handRange.lowerBound)
        session.fitWidth(column: 2, rows: 0..<40) { Double($0.count) * 7 }
        #expect(session.widths[2] == 400 * 7 + metrics.padding || session.widths[2] == metrics.handFitLimit)
        await instance.close()
    }

    @Test func aValueIsShownWholeWithItsOutlineAndWhatItCopies() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, session) = try await Self.session(sandbox)
        let source = try #require(session.valueForInspection(at: GridCell(row: 5, column: 3)))
        let inspection = CellInspection(column: session.columns[3], columnIndex: 3, row: 5, value: source.value, isPartial: source.isPartial, handle: session.handle)
        #expect(inspection.title == "s" && inspection.detail == "STRUCT(a BIGINT, b VARCHAR[]) · row 6 · 2 fields")
        // A small value is open whole.
        #expect(inspection.isOutline && inspection.lines.count == 4 && inspection.lines[1].isOpen && inspection.lines[2].depth == 1)
        #expect(inspection.lines[0].runs.plainText == "a: 5")
        #expect(inspection.copyPath(line: 2) == "s.b[1]" && inspection.copyPath(line: nil) == "s")
        #expect(await inspection.copyValue(line: 2) == "x")
        #expect(await inspection.copyValue(line: nil) == "{'a': 5, 'b': ['x', NULL]}")
        inspection.toggle(1)
        #expect(inspection.lines.count == 2 && !inspection.lines[1].isOpen)
        // A scalar is its text; NULL says so.
        let name = try #require(session.valueForInspection(at: GridCell(row: 5, column: 1)))
        let plain = CellInspection(column: session.columns[1], columnIndex: 1, row: 5, value: name.value, isPartial: name.isPartial, handle: session.handle)
        #expect(!plain.isOutline && plain.text == "name 5" && plain.detail == "VARCHAR · row 6 · 6 characters")
        #expect(await plain.copyValue(line: nil) == "name 5")
        await TheGeometryCellsOfAResult.wait { session.row(3, columns: 0..<1) != nil }
        let none = try #require(session.valueForInspection(at: GridCell(row: 3, column: 4)))
        let null = CellInspection(column: session.columns[4], columnIndex: 4, row: 3, value: none.value, isPartial: none.isPartial, handle: session.handle)
        #expect(null.isNull && null.text == "NULL" && null.detail == "GEOMETRY · row 4")
        await instance.close()
    }
}
