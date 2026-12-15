// The geometry cells of a result on the engine that is linked in: which columns are found,
// that the cells in sight get their sketches without the others being read, that long values
// are read one at a time, and that sketches and open maps stay with their rows in another order.
import Foundation
import Testing
import DuckDBEngine
import Geometry
@testable import Workbench

@Suite @MainActor struct TheGeometryCellsOfAResult {
    static func result(_ sandbox: OnTheRealEngine.Sandbox, _ sql: String) async throws -> (Instance, ResultHandle) {
        let instance = try await sandbox.engine.open(.memory, options: sandbox.options)
        let outcome = await (try instance.newSession()).run(sql, onProgress: nil)
        guard case .result(let handle) = outcome.status else { throw EngineError.unavailable("a result: \(outcome.status)") }
        return (instance, handle)
    }

    /// Waits until `done` is true, as long as a loaded machine needs.
    static func wait(_ done: () -> Bool) async {
        for _ in 0..<6_000 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    static let table = """
        SELECT i, CASE WHEN i % 10 = 3 THEN NULL ELSE ('POINT (' || (i % 100) || ' ' || (i % 50) || ')')::GEOMETRY('OGC:CRS84') END AS g,
               ST_AsWKB(('LINESTRING (0 0, ' || (i + 1) || ' 1)')::GEOMETRY) AS wkb, 'POLYGON ((0 0, ' || (i + 1) || ' 0, 1 1, 0 0))' AS wkt,
               hex(ST_AsWKB('POINT (1 2)'::GEOMETRY)) AS hexed, 'POINT of no return ' || i AS words, i::VARCHAR::BLOB AS bytes
        FROM range(5000) r(i)
        """

    @Test func columnsAreFoundAndOnlyTheCellsInSightAreRead() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        let (instance, handle) = try await TheGeometryCellsOfAResult.result(sandbox, TheGeometryCellsOfAResult.table)
        let cells = GeometryCells(handle: handle)
        // The GEOMETRY column is one from the start, with its system.
        #expect(cells.columns.keys.sorted() == [1] && cells.columns[1]?.crs == "OGC:CRS84" && cells.mayHaveGeometries)
        // The others are looked at when the first rows are there.
        let page = try await handle.page(offset: 0, count: 100)
        var changes = 0
        cells.onChange = { _ in changes += 1 }
        cells.examine(rowCount: handle.rowCount) { row, column in row < page.rowCount ? .some(page.text(row: row, column: column)) : nil }
        await TheGeometryCellsOfAResult.wait { cells.columns.count == 4 }
        #expect(cells.columns[2]?.encoding == .wkb && cells.columns[3]?.encoding == .wkt && cells.columns[4]?.encoding == .hexWKB)
        // Text that only begins like a geometry, and bytes that are something else, are left alone.
        #expect(cells.columns[5] == nil && cells.columns[6] == nil && cells.columns[0] == nil)
        #expect(changes == 3)

        // Twenty rows in sight: asked, not there yet; then there, from one batch.
        let before = cells.batchCount
        for row in 100..<120 { #expect(cells.content(row: row, column: 1) == nil) }
        await TheGeometryCellsOfAResult.wait { cells.knownContent(row: 119, column: 1) != nil || cells.knownContent(row: 118, column: 1) != nil }
        #expect(cells.batchCount == before + 1)
        #expect(cells.knownContent(row: 104, column: 1)?.label == "POINT 4.00, 4.00")
        #expect(cells.knownContent(row: 104, column: 1)?.sketch?.dots.count == 1 && cells.knownContent(row: 104, column: 1)?.geometry == nil)
        #expect(cells.knownContent(row: 103, column: 1) == nil)      // NULL
        #expect(cells.knownContent(row: 300, column: 1) == nil)      // never in sight
        #expect(cells.bytesRead == 18 * 21)
        // The other kinds of column.
        _ = cells.content(row: 7, column: 2)
        _ = cells.content(row: 7, column: 3)
        _ = cells.content(row: 7, column: 4)
        await TheGeometryCellsOfAResult.wait { cells.knownContent(row: 7, column: 2) != nil && cells.knownContent(row: 7, column: 3) != nil && cells.knownContent(row: 7, column: 4) != nil }
        #expect(cells.knownContent(row: 7, column: 2)?.label == "LINESTRING · 2 points")
        #expect(cells.knownContent(row: 7, column: 3)?.label == "POLYGON · 4 points")
        #expect(cells.knownContent(row: 7, column: 4)?.label == "POINT 1.00, 2.00")
        // The values of a run of rows, for one map of them: NULLs are left out, nothing is counted as not drawn.
        let several = try await cells.geometries(rows: 100..<120, column: 1)
        #expect(several.found.count == 18 && several.skipped == 0 && several.found.first?.row == 100 && !several.found.contains { $0.row == 103 || $0.row == 113 })
        #expect(several.found.first?.geometry.points == [GeoPoint(0, 0)])
        // The whole value, for a map.
        #expect(try await cells.geometry(row: 7, column: 2)?.lines == [[GeoPoint(0, 0), GeoPoint(8, 1)]])
        #expect(try await cells.geometry(row: 3, column: 1) == nil)
        await instance.close()
    }

    @Test func aLongValueIsReadByItselfAndInAnotherOrderEverythingStaysWithItsRow() async throws {
        let sandbox = try OnTheRealEngine.Sandbox()
        // Row 2 is a line of 40,000 points: 640,009 bytes, more than a batch carries.
        let (instance, handle) = try await TheGeometryCellsOfAResult.result(sandbox, """
            SELECT i, CASE WHEN i = 2 THEN ('LINESTRING (' || (SELECT string_agg(j || ' ' || (j % 7), ', ') FROM range(40000) t(j)) || ')')::GEOMETRY
                           ELSE ('POINT (' || i || ' 1)')::GEOMETRY END AS g
            FROM range(40) r(i)
            """)
        let cells = GeometryCells(handle: handle)
        for row in 0..<10 { _ = cells.content(row: row, column: 1) }
        await TheGeometryCellsOfAResult.wait { cells.knownContent(row: 2, column: 1) != nil }
        #expect(cells.knownContent(row: 2, column: 1)?.label == "LINESTRING · 40,000 points")
        let sketch = try #require(cells.knownContent(row: 2, column: 1)?.sketch)
        #expect(sketch.pointCount < 200 && sketch.lines.count == 1)
        #expect(cells.knownContent(row: 1, column: 1)?.label == "POINT 1.00, 1.00")
        #expect(cells.bytesRead == 9 * 21 + 640_009)

        // A map is opened in row 2, made higher, and the result is sorted the other way round.
        #expect(cells.toggleMap(GridCell(row: 2, column: 1)) && cells.isMapOpen(GridCell(row: 2, column: 1)) && !cells.toggleMap(GridCell(row: 2, column: 0)))
        cells.setMapHeight(5_000, row: 2)
        #expect(cells.map(row: 2)?.height == 900 && cells.extraHeight == 900)
        let sorted = try await handle.sorted(by: [SortKey(column: 0, ascending: false)])
        let page = try await sorted.page(offset: 0, count: 40)
        cells.show(sorted)
        cells.rowID = { page.rowID(row: $0) }
        let read = cells.bytesRead
        // Row 2 of the result is now at place 37, with its sketch and its map; nothing is read again.
        #expect(cells.knownContent(row: 37, column: 1)?.label == "LINESTRING · 40,000 points")
        #expect(cells.content(row: 38, column: 1)?.label == "POINT 1.00, 1.00")
        #expect(cells.map(row: 37)?.column == 1 && cells.map(row: 2) == nil && cells.bytesRead == read)
        #expect(try await cells.geometry(row: 37, column: 1)?.pointCount == 40_000)
        // For a map of several, a value longer than is allowed is counted and not read.
        let few = try await cells.geometries(rows: 35..<40, column: 1, limit: 100_000)
        #expect(few.found.map(\.row) == [35, 36, 38, 39] && few.skipped == 1)
        let all = try await cells.geometries(rows: 35..<40, column: 1)
        #expect(all.found.count == 5 && all.skipped == 0 && all.found[2].geometry.pointCount == 40_000)
        #expect(cells.toggleMap(GridCell(row: 37, column: 1)) && !cells.hasOpenMaps)
        await instance.close()
    }

    @Test func whatBeginsLikeAGeometry() {
        #expect(GeometryCells.mayBeGeometry(text: "POINT (1 2)", isBlob: false) && GeometryCells.mayBeGeometry(text: "  multipolygon (((", isBlob: false))
        #expect(GeometryCells.mayBeGeometry(text: "SRID=4326;POINT (1 2)", isBlob: false) && GeometryCells.mayBeGeometry(text: "0101000000000000000000F03F0000000000000040", isBlob: false))
        #expect(!GeometryCells.mayBeGeometry(text: "Amsterdam", isBlob: false) && !GeometryCells.mayBeGeometry(text: "0123", isBlob: false) && !GeometryCells.mayBeGeometry(text: "", isBlob: false))
        #expect(GeometryCells.mayBeGeometry(text: "\\x01\\x01\\x00\\x00\\x00", isBlob: true) && !GeometryCells.mayBeGeometry(text: "\\x89PNG", isBlob: true))
    }
}
