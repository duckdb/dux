// What DuckDB itself gives for a GEOMETRY, and that the app's reader takes it: the type is
// part of DuckDB proper (no extension is loaded here), `ST_AsWKB` gives ISO WKB, and the
// coordinate system is a parameter of the type.
import Foundation
import Testing
import Geometry
@testable import DuckDBEngine

@Suite struct GeometryValuesOfDuckDB {
    /// The first row of a statement, as text.
    static func row(_ session: any Session, _ sql: String) async throws -> [String?] {
        let outcome = await session.run(sql, onProgress: nil)
        guard case .result(let handle) = outcome.status else {
            if case .failed(let error) = outcome.status { throw error }
            return []
        }
        let page = try await handle.page(offset: 0, count: 1, structured: false, textLimit: nil)
        guard page.rowCount > 0 else { return [] }
        return (0..<page.columnCount).map { page.text(row: 0, column: $0) }
    }

    @Test func aGeometryComesOutAsWellKnownBinaryThatTheReaderTakes() async throws {
        let scratch = try Scratch()
        let session = try await scratch.open().newSession()
        let cases = [
            "POINT (4.9 52.37)",
            "LINESTRING (4.9 52.37, 4.48 51.92, 4.3 52.08)",
            "POLYGON ((0 0, 10 0, 10 10, 0 10, 0 0), (3 3, 7 3, 7 7, 3 7, 3 3))",
            "MULTIPOLYGON (((177 -18, 180 -18, 180 -16, 177 -16, 177 -18)), ((-180 -18, -178 -18, -178 -16, -180 -16, -180 -18)))",
            "GEOMETRYCOLLECTION (POINT (1 2), LINESTRING (1 2, 3 4))",
            "POINT Z (1 2 3)",
            "POLYGON EMPTY",
        ]
        for wkt in cases {
            let row = try await GeometryValuesOfDuckDB.row(session, "SELECT hex(ST_AsWKB(g)), g::VARCHAR, typeof(g) FROM (SELECT '\(wkt)'::GEOMETRY AS g)")
            let hex = try #require(row[0]), text = try #require(row[1])
            #expect(row[2] == "GEOMETRY")
            let bytes = try #require(GeometrySniffer.bytes(ofHex: hex))
            #expect(GeometrySniffer.looksLikeWKB(Data(bytes)), "\(wkt)")
            let fromBinary = try WKBReader.read(bytes)
            // DuckDB's own text of the value reads to the same geometry.
            #expect(GeometrySniffer.looksLikeWKT(text), "\(text)")
            let fromText = try WKTReader.read(text)
            #expect(fromBinary.kind == fromText.kind && fromBinary.pointCount == fromText.pointCount && fromBinary.bounds == fromText.bounds, "\(wkt)")
            #expect(fromBinary.points == fromText.points && fromBinary.lines == fromText.lines && fromBinary.polygons == fromText.polygons, "\(wkt)")
        }
    }

    @Test func theCoordinateSystemIsInTheTypesName() async throws {
        let scratch = try Scratch()
        let session = try await scratch.open().newSession()
        var row = try await GeometryValuesOfDuckDB.row(session, "SELECT typeof(g), ST_CRS(g) FROM (SELECT 'POINT (4.9 52.37)'::GEOMETRY('OGC:CRS84') AS g)")
        #expect(row == ["GEOMETRY('OGC:CRS84')", "OGC:CRS84"])
        let named = try #require(row[0])
        #expect(GeometryColumn.crs(inTypeName: named) == "OGC:CRS84")
        #expect(GeometryColumn.detect(typeName: named, samples: [])?.crs == "OGC:CRS84")

        // A system DuckDB does not know by its code is given in full, and comes back in full.
        row = try await GeometryValuesOfDuckDB.row(session, """
            SELECT typeof(g) FROM (SELECT ST_SetCRS('POINT (121000 487000)'::GEOMETRY,
                '{"type": "ProjectedCRS", "name": "Amersfoort / RD New", "id": {"authority": "EPSG", "code": 28992}}') AS g)
            """)
        let full = try #require(row[0])
        let crs = try #require(GeometryColumn.crs(inTypeName: full))
        #expect(CoordinateSystemKind(crs: crs) == .other(name: "EPSG:28992"))
        #expect(GeometryPlacement.decide(crs: crs, srid: nil, bounds: GeoBounds(GeoPoint(5, 50))) != .world)

        // Without the spatial extension the bare code of a projected system is refused.
        let outcome = await session.run("SELECT 'POINT (1 2)'::GEOMETRY('EPSG:28992')", onProgress: nil)
        guard case .failed(let error) = outcome.status else {
            Issue.record("EPSG:28992 was taken without the spatial extension")
            return
        }
        #expect(error.message.contains("coordinate system"), "\(error.message)")
    }

    static func result(_ session: any Session, _ sql: String) async throws -> ResultHandle {
        let outcome = await session.run(sql, onProgress: nil)
        guard case .result(let handle) = outcome.status else {
            if case .failed(let error) = outcome.status { throw error }
            throw EngineError.unavailable("a result")
        }
        return handle
    }

    @Test func aResultColumnSaysItsCoordinateSystem() async throws {
        let scratch = try Scratch()
        let session = try await scratch.open().newSession()
        let handle = try await GeometryValuesOfDuckDB.result(session, """
            SELECT 'POINT (4.9 52.37)'::GEOMETRY('OGC:CRS84') AS a, 'POINT (1 2)'::GEOMETRY AS b, 7 AS n,
                   ST_SetCRS('POINT (121000 487000)'::GEOMETRY, '{"type": "ProjectedCRS", "name": "Amersfoort / RD New", "id": {"authority": "EPSG", "code": 28992}}') AS c
            """)
        // The type's name stays the bare one (what every reader of type names knows); the system is beside it.
        #expect(handle.columns.map(\.typeName) == ["GEOMETRY", "GEOMETRY", "INTEGER", "GEOMETRY"])
        #expect(handle.columns[0].coordinateSystem == "OGC:CRS84")
        #expect(handle.columns[1].coordinateSystem == nil && handle.columns[2].coordinateSystem == nil)
        let full = try #require(handle.columns[3].coordinateSystem)
        #expect(CoordinateSystemKind(crs: full) == .other(name: "EPSG:28992"))
        // The page is DuckDB's text of the value, as before.
        let page = try await handle.page(offset: 0, count: 1)
        #expect(page.text(row: 0, column: 0) == "POINT (4.9 52.37)")
        // In another order the columns are the same ones.
        #expect(try await handle.sorted(by: [SortKey(column: 2)]).columns == handle.columns)
    }

    @Test func theBytesOfCellsComeForTheRowsAskedAndLongOnesOnlyOnRequest() async throws {
        let scratch = try Scratch()
        let session = try await scratch.open().newSession()
        // Row 3 is NULL; row 5 is a line of 2,000 points (32,009 bytes of WKB).
        let handle = try await GeometryValuesOfDuckDB.result(session, """
            SELECT i, CASE WHEN i = 3 THEN NULL
                           WHEN i = 5 THEN ('LINESTRING (' || (SELECT string_agg(j || ' ' || j, ', ') FROM range(2000) t(j)) || ')')::GEOMETRY
                           ELSE ('POINT (' || i || ' ' || (i * 2) || ')')::GEOMETRY END AS g,
                   ST_AsWKB(('POINT (' || i || ' 1)')::GEOMETRY) AS b, 'POINT (' || i || ' 9)' AS t
            FROM range(10) r(i)
            """)
        #expect(handle.columns.map(\.typeName) == ["BIGINT", "GEOMETRY", "BLOB", "VARCHAR"])
        let cells = try await handle.cellBytes(rows: 2..<7, column: 1, limit: 1_000)
        #expect(cells.count == 5)
        guard case .bytes(let two) = cells[0], case .null = cells[1], case .tooLarge(let length) = cells[3], case .bytes(let six) = cells[4] else {
            Issue.record("\(cells)")
            return
        }
        #expect(try WKBReader.read(two).points == [GeoPoint(2, 4)] && WKBReader.read(six).points == [GeoPoint(6, 12)])
        #expect(length == 9 + 2000 * 16)
        // Asked for by itself with room, the long one comes whole.
        guard case .bytes(let whole) = try #require(try await handle.cellBytes(rows: 5..<6, column: 1, limit: 1 << 20).first) else { Issue.record("not whole"); return }
        #expect(whole.count == length)
        #expect(try WKBReader.read(whole).pointCount == 2000)
        // A BLOB as it is, text as its UTF-8; past the end nothing; a number has no bytes.
        guard case .bytes(let blob) = try #require(try await handle.cellBytes(rows: 4..<5, column: 2, limit: 100).first),
              case .bytes(let text) = try #require(try await handle.cellBytes(rows: 4..<5, column: 3, limit: 100).first) else { Issue.record("no bytes"); return }
        #expect(try WKBReader.read(blob).points == [GeoPoint(4, 1)])
        #expect(String(decoding: text, as: UTF8.self) == "POINT (4 9)")
        #expect(try await handle.cellBytes(rows: 8..<20, column: 1, limit: 100).count == 2)
        #expect(try await handle.cellBytes(rows: 50..<60, column: 1, limit: 100).isEmpty)
        await #expect(throws: EngineError.self) { _ = try await handle.cellBytes(rows: 0..<1, column: 0, limit: 100) }

        // In another order the rows asked for are those of that order.
        let sorted = try await handle.sorted(by: [SortKey(column: 0, ascending: false)])
        guard case .bytes(let first) = try #require(try await sorted.cellBytes(rows: 0..<1, column: 1, limit: 100).first) else { Issue.record("no bytes"); return }
        #expect(try WKBReader.read(first).points == [GeoPoint(9, 18)])
        let filtered = try await handle.filtered(by: ResultFilter(conditions: [ResultFilter.Condition(column: 0, test: .greater(.value("6")))]))
        guard case .bytes(let seven) = try #require(try await filtered.cellBytes(rows: 0..<1, column: 1, limit: 100).first) else { Issue.record("no bytes"); return }
        #expect(try WKBReader.read(seven).points == [GeoPoint(7, 14)])
    }
}
