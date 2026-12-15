// Reading geometry values (Sources/Geometry): WKB as DuckDB hands it and as other writers
// make it, WKT, what is taken for a geometry column, and what a coordinate system means for
// drawing. The inputs are somebody else's bytes, so every reader is also fed nonsense.
import Foundation
import Testing
@testable import Geometry

func bytes(_ hex: String) -> Data { Data(GeometrySniffer.bytes(ofHex: hex) ?? []) }

@Suite struct ReadingWKB {
    @Test func aPointAsDuckDBWritesIt() throws {
        // hex('POINT(4.9 52.37)'::GEOMETRY::BLOB) of DuckDB 2.0.1.
        let g = try WKBReader.read(bytes("01010000009A999999999913408FC2F5285C2F4A40"))
        #expect(g.kind == .point)
        #expect(g.points == [GeoPoint(4.9, 52.37)])
        #expect(g.pointCount == 1 && g.partCount == 1)
        #expect(g.bounds == GeoBounds(minX: 4.9, minY: 52.37, maxX: 4.9, maxY: 52.37))
    }

    @Test func aThirdAndAFourthNumberAreReadPast() throws {
        // POINT Z (1 2 3) and POINT ZM (1 2 3 4): ISO codes 1001 and 3001.
        let z = try WKBReader.read(bytes("01E9030000000000000000F03F00000000000000400000000000000840"))
        #expect(z.points == [GeoPoint(1, 2)] && z.hasZ && !z.hasM)
        let zm = try WKBReader.read(bytes("01B90B0000000000000000F03F000000000000004000000000000008400000000000001040"))
        #expect(zm.points == [GeoPoint(1, 2)] && zm.hasZ && zm.hasM)
    }

    @Test func anEmptyPointIsNothingToDrawAndACollectionCountsItsMembers() throws {
        let empty = try WKBReader.read(bytes("0101000000000000000000F87F000000000000F87F"))
        #expect(empty.isEmpty && empty.kind == .point && empty.pointCount == 1)
        // GEOMETRYCOLLECTION(POINT EMPTY, LINESTRING(0 0, 1 1))
        let c = try WKBReader.read(bytes("0107000000020000000101000000000000000000F87F000000000000F87F01020000000200000000000000000000000000000000000000000000000000F03F000000000000F03F"))
        #expect(c.kind == .geometryCollection && c.partCount == 2)
        #expect(c.points.isEmpty && c.lines == [[GeoPoint(0, 0), GeoPoint(1, 1)]])
    }

    @Test func polygonsKeepTheirHolesAndMultiValuesTheirParts() throws {
        let polygon = Geometry(kind: .polygon, polygons: [GeoPolygon(rings: [
            [GeoPoint(0, 0), GeoPoint(4, 0), GeoPoint(4, 4), GeoPoint(0, 4), GeoPoint(0, 0)],
            [GeoPoint(1, 1), GeoPoint(2, 1), GeoPoint(2, 2), GeoPoint(1, 1)],
        ])])
        let back = try WKBReader.read(WKBWriter.write(polygon))
        #expect(back == polygon)
        #expect(back.holeCount == 1 && back.pointCount == 9)
        let multi = Geometry(kind: .multiPolygon, polygons: [polygon.polygons[0], GeoPolygon(rings: [[GeoPoint(9, 9), GeoPoint(10, 9), GeoPoint(10, 10), GeoPoint(9, 9)]])], partCount: 2)
        #expect(try WKBReader.read(WKBWriter.write(multi)) == multi)
        let lines = Geometry(kind: .multiLineString, lines: [[GeoPoint(0, 0), GeoPoint(1, 1)], [GeoPoint(2, 2), GeoPoint(3, 3), GeoPoint(4, 2)]], partCount: 2)
        #expect(try WKBReader.read(WKBWriter.write(lines)) == lines)
        let points = Geometry(kind: .multiPoint, points: [GeoPoint(1, 2), GeoPoint(3, 4)], partCount: 2)
        #expect(try WKBReader.read(WKBWriter.write(points)) == points)
    }

    @Test func bigEndianAndTheExtendedFormWithAnSRIDAreRead() throws {
        // POINT(1 2), big-endian.
        let big = try WKBReader.read(bytes("00000000013FF00000000000004000000000000000"))
        #expect(big.points == [GeoPoint(1, 2)])
        // SRID=4326;POINT(1 2) in the extended form; and with the Z flag.
        let extended = try WKBReader.read(bytes("0101000020E6100000000000000000F03F0000000000000040"))
        #expect(extended.points == [GeoPoint(1, 2)] && extended.srid == 4326)
        let extendedZ = try WKBReader.read(bytes("01010000A0E6100000000000000000F03F00000000000000400000000000000840"))
        #expect(extendedZ.points == [GeoPoint(1, 2)] && extendedZ.hasZ && extendedZ.srid == 4326)
    }

    @Test func whatIsNotDrawnSaysSo() {
        // CIRCULARSTRING (8) and a type that does not exist.
        #expect(throws: GeometryError.unsupported("CIRCULARSTRING")) { try WKBReader.read(bytes("010800000000000000")) }
        #expect(throws: GeometryError.self) { try WKBReader.read(bytes("016300000000000000")) }
        #expect(throws: GeometryError.self) { try WKBReader.read(bytes("050100000000000000")) }
        #expect(throws: GeometryError.truncated) { try WKBReader.read(Data()) }
    }

    @Test func aValueCutAnywhereFailsAndNeverTraps() throws {
        let whole = WKBWriter.write(Geometry(kind: .geometryCollection, points: [GeoPoint(1, 2)], lines: [[GeoPoint(0, 0), GeoPoint(1, 1)]],
                                             polygons: [GeoPolygon(rings: [[GeoPoint(0, 0), GeoPoint(4, 0), GeoPoint(4, 4), GeoPoint(0, 0)]])], partCount: 3))
        #expect(try WKBReader.read(whole).partCount == 3)
        for length in 0..<whole.count {
            #expect(throws: GeometryError.self) { try WKBReader.read(whole.prefix(length)) }
        }
    }

    @Test func aCountThatTheBytesCannotHoldCostsNothing() {
        // A line of four billion points, a polygon of four billion rings, a collection of as many members.
        for hex in ["0102000000FFFFFFFF", "0103000000FFFFFFFF", "0107000000FFFFFFFF", "010300000001000000FFFFFFFF0000000000000000"] {
            #expect(throws: GeometryError.truncated) { try WKBReader.read(bytes(hex)) }
        }
    }

    @Test func collectionsInsideCollectionsEndSomewhere() {
        var deep = Data()
        for _ in 0..<100 { deep.append(contentsOf: [1, 7, 0, 0, 0, 1, 0, 0, 0]) }
        deep.append(bytes("0101000000000000000000F03F0000000000000040"))
        #expect(throws: GeometryError.tooDeep) { try WKBReader.read(deep) }
    }

    @Test func randomBytesNeverTrap() {
        var state: UInt64 = 0x9E3779B97F4A7C15
        func next() -> UInt64 {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return state
        }
        var read = 0
        for round in 0..<20_000 {
            let length = Int(next() % 96)
            var data = Data((0..<length).map { _ in UInt8(truncatingIfNeeded: next()) })
            // Half of them begin like a value, so that the reader gets past the header.
            if round % 2 == 0, data.count >= 5 {
                data[0] = UInt8(next() % 2)
                data[data[0] == 1 ? 1 : 4] = UInt8(1 + next() % 7)
                for i in (data[0] == 1 ? 2...4 : 1...3) { data[i] = 0 }
            }
            if (try? WKBReader.read(data)) != nil { read += 1 }
            _ = GeometrySniffer.looksLikeWKB(data)
        }
        // Some of the made-up headers are followed by enough bytes to be a point.
        #expect(read > 0)
    }
}

@Suite struct ReadingWKT {
    @Test func theSevenKindsRead() throws {
        #expect(try WKTReader.read("POINT (4.9 52.37)").points == [GeoPoint(4.9, 52.37)])
        #expect(try WKTReader.read("linestring(0 0, 1 1,2 0)").lines == [[GeoPoint(0, 0), GeoPoint(1, 1), GeoPoint(2, 0)]])
        let polygon = try WKTReader.read("POLYGON ((0 0, 4 0, 4 4, 0 4, 0 0), (1 1, 2 1, 2 2, 1 1))")
        #expect(polygon.polygons.count == 1 && polygon.holeCount == 1 && polygon.pointCount == 9)
        let multi = try WKTReader.read("MULTIPOLYGON (((0 0, 1 0, 1 1, 0 0)), ((5 5, 6 5, 6 6, 5 5), (5.2 5.1, 5.8 5.1, 5.8 5.6, 5.2 5.1)))")
        #expect(multi.kind == .multiPolygon && multi.partCount == 2 && multi.polygons.count == 2 && multi.holeCount == 1)
        #expect(try WKTReader.read("MULTILINESTRING ((0 0, 1 1), (2 2, 3 3))").lines.count == 2)
        let collection = try WKTReader.read("GEOMETRYCOLLECTION (POINT (1 2), LINESTRING (0 0, 1 1), GEOMETRYCOLLECTION (POINT (3 4)))")
        #expect(collection.kind == .geometryCollection && collection.partCount == 3 && collection.points.count == 2 && collection.lines.count == 1)
    }

    @Test func bothSpellingsOfAMultiPointAndTheOtherVariants() throws {
        #expect(try WKTReader.read("MULTIPOINT (1 2, 3 4)").points == [GeoPoint(1, 2), GeoPoint(3, 4)])
        #expect(try WKTReader.read("MULTIPOINT ((1 2), (3 4))").points == [GeoPoint(1, 2), GeoPoint(3, 4)])
        let z = try WKTReader.read("POINT Z (1 2 3)")
        #expect(z.points == [GeoPoint(1, 2)] && z.hasZ)
        #expect(try WKTReader.read("POINTZM(1 2 3 4)").points == [GeoPoint(1, 2)])
        #expect(try WKTReader.read("LINESTRING M (0 0 5, 1 1 6)").hasM)
        let withSRID = try WKTReader.read("SRID=28992;POINT(121000 487000)")
        #expect(withSRID.srid == 28992 && withSRID.points == [GeoPoint(121000, 487000)])
        #expect(try WKTReader.read("POINT(-1.5e2 +.5)").points == [GeoPoint(-150, 0.5)])
    }

    @Test func emptyValuesAreEmpty() throws {
        for text in ["POINT EMPTY", "POLYGON EMPTY", "MULTIPOLYGON EMPTY", "GEOMETRYCOLLECTION EMPTY", "LINESTRING  EMPTY"] {
            #expect(try WKTReader.read(text).isEmpty, "\(text)")
        }
        #expect(try WKTReader.read("GEOMETRYCOLLECTION (POINT EMPTY, POINT (1 1))").partCount == 2)
    }

    @Test func aTextThatWasCutOrIsSomethingElseFails() {
        let whole = "MULTIPOLYGON (((0 0, 1 0, 1 1, 0 0)), ((5 5, 6 5, 6 6, 5 5)))"
        for length in 0..<whole.count {
            #expect(throws: GeometryError.self, "\(whole.prefix(length))") { try WKTReader.read(String(whole.prefix(length))) }
        }
        for text in ["", "hello", "POINT", "POINT (1)", "POINT (1 2) and more", "POINT (a b)", "CIRCLE (1 2 3)", "POLYGON (0 0, 1 1)", "POINT (1 2 3 4 5)", "((1 2))",
                     "CIRCULARSTRING (0 0, 1 1, 2 0)", String(repeating: "GEOMETRYCOLLECTION(", count: 200)] {
            #expect(throws: GeometryError.self, "\(text)") { try WKTReader.read(text) }
        }
    }

    @Test func textAndBinaryOfTheSameValueAreTheSameShapes() throws {
        let text = "GEOMETRYCOLLECTION (POINT (13.4 52.5), LINESTRING (13.4 52.5, 14.4 50.1), POLYGON ((18.9 47.3, 19.3 47.3, 19.3 47.7, 18.9 47.3)))"
        let fromText = try WKTReader.read(text)
        #expect(try WKBReader.read(WKBWriter.write(fromText)) == fromText)
    }
}

@Suite struct WhichColumnsAreGeometries {
    @Test func aGeometryTypeIsOneWithItsCoordinateSystem() {
        #expect(GeometryColumn.detect(typeName: "GEOMETRY") == GeometryColumn(encoding: .wkb, crs: nil))
        #expect(GeometryColumn.detect(typeName: "GEOMETRY('OGC:CRS84')") == GeometryColumn(encoding: .wkb, crs: "OGC:CRS84"))
        #expect(GeometryColumn.detect(typeName: "GEOMETRY('EPSG:28992')", geometryEncoding: .wkt) == GeometryColumn(encoding: .wkt, crs: "EPSG:28992"))
        let json = #"{"type":"ProjectedCRS","name":"it''s"}"#
        #expect(GeometryColumn.detect(typeName: "GEOMETRY('\(json)')")?.crs == #"{"type":"ProjectedCRS","name":"it's"}"#)
        #expect(GeometryColumn.detect(typeName: "INTEGER") == nil)
        #expect(GeometryColumn.detect(typeName: "GEOMETRY[]") == nil)
    }

    @Test func aBlobColumnIsOneOnlyWhenEveryValueOfTheSampleIsWKB() {
        let point = GeometrySample.bytes(bytes("01010000009A999999999913408FC2F5285C2F4A40"))
        let line = GeometrySample.bytes(WKBWriter.write(Geometry(kind: .lineString, lines: [[GeoPoint(0, 0), GeoPoint(1, 1)]])))
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [point, .null, line])?.encoding == .wkb)
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [.null, .null]) == nil)
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: []) == nil)
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [point, .bytes(Data([1, 2, 3]))]) == nil)
        // A PNG, a hash, a UUID's bytes, a point with a byte too many.
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [.bytes(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13]))]) == nil)
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [.bytes(Data((0..<32).map { UInt8($0 * 7 & 0xFF) }))]) == nil)
        #expect(GeometryColumn.detect(typeName: "BLOB", samples: [.bytes(bytes("01010000009A999999999913408FC2F5285C2F4A4000"))]) == nil)
    }

    @Test func aTextColumnIsOneOnlyWhenEveryValueOfTheSampleIsWKTOrHex() {
        #expect(GeometryColumn.detect(typeName: "VARCHAR", samples: [.text("POINT (1 2)"), .text("SRID=4326;LINESTRING(0 0, 1 1)"), .null])?.encoding == .wkt)
        #expect(GeometryColumn.detect(typeName: "VARCHAR", samples: [.text("01010000009A999999999913408FC2F5285C2F4A40")])?.encoding == .hexWKB)
        for text in ["POINT is a word", "Polygon Inc.", "Point Reyes", "POINT", "0101", "LINESTRING (0 0", "point(1 2) x", "0x0101000000"] {
            #expect(GeometryColumn.detect(typeName: "VARCHAR", samples: [.text(text)]) == nil, "\(text)")
        }
        #expect(GeometryColumn.detect(typeName: "VARCHAR", samples: [.text("POINT (1 2)"), .text("see above")]) == nil)
        #expect(GeometryColumn.detect(typeName: "VARCHAR", samples: [.null]) == nil)
    }

    @Test func aColumnReadsItsValuesAndFailsSoftly() throws {
        let column = GeometryColumn(encoding: .wkt)
        #expect(try column.read(.null) == nil)
        #expect(try column.read(.text("POINT (1 2)"))?.points == [GeoPoint(1, 2)])
        #expect(throws: GeometryError.self) { try column.read(.text("POINT (1")) }
        #expect(try GeometryColumn(encoding: .hexWKB).read(.text("01010000009A999999999913408FC2F5285C2F4A40"))?.kind == .point)
        #expect(throws: GeometryError.self) { try GeometryColumn(encoding: .hexWKB).read(.text("zz")) }
    }
}

@Suite struct WhatACoordinateSystemMeansForDrawing {
    @Test func identifiersDefinitionsAndNothing() {
        #expect(CoordinateSystemKind(crs: nil) == .unknown)
        #expect(CoordinateSystemKind(crs: "") == .unknown)
        #expect(CoordinateSystemKind(crs: "OGC:CRS84") == .geographic(name: "OGC:CRS84"))
        #expect(CoordinateSystemKind(crs: "epsg:4326") == .geographic(name: "epsg:4326"))
        #expect(CoordinateSystemKind(crs: "EPSG:28992") == .other(name: "EPSG:28992"))
        #expect(CoordinateSystemKind(crs: "EPSG:3857") == .other(name: "EPSG:3857"))
        #expect(CoordinateSystemKind(crs: #"{"type": "GeographicCRS", "name": "WGS 84 (CRS84)"}"#) == .geographic(name: "WGS 84 (CRS84)"))
        #expect(CoordinateSystemKind(crs: #"{"type": "ProjectedCRS", "name": "Amersfoort / RD New", "id": {"authority": "EPSG", "code": 28992}}"#) == .other(name: "EPSG:28992"))
        #expect(CoordinateSystemKind(crs: "{not json") == .other(name: "an unreadable definition"))
        #expect(CoordinateSystemKind(crs: #"GEOGCRS["WGS 84",DATUM["World Geodetic System 1984"]]"#) == .geographic(name: "WGS 84"))
        #expect(CoordinateSystemKind(crs: #"PROJCRS["WGS 84 / UTM zone 31N",BASEGEOGCRS["WGS 84"]]"#) == .other(name: "WGS 84 / UTM zone 31N"))
        #expect(CoordinateSystemKind(srid: 4326) == .geographic(name: "EPSG:4326"))
    }

    @Test func onTheWorldOnlyWhatIsLongitudeAndLatitude() {
        let amsterdam = GeoBounds(GeoPoint(4.9, 52.37))
        let metres = GeoBounds(minX: 117_400, minY: 483_300, maxX: 127_200, maxY: 491_900)
        #expect(GeometryPlacement.decide(crs: nil, bounds: amsterdam) == .world)
        #expect(GeometryPlacement.decide(crs: "OGC:CRS84", bounds: amsterdam) == .world)
        #expect(GeometryPlacement.decide(crs: nil, bounds: nil) == .world)
        #expect(!GeometryPlacement.decide(crs: nil, bounds: metres).isWorld)
        #expect(!GeometryPlacement.decide(crs: "EPSG:28992", bounds: amsterdam).isWorld)
        #expect(!GeometryPlacement.decide(crs: nil, srid: 3857, bounds: amsterdam).isWorld)
        #expect(!GeometryPlacement.decide(crs: nil, bounds: GeoBounds(minX: 0, minY: 0, maxX: 10, maxY: 91)).isWorld)
        #expect(!GeometryPlacement.decide(crs: nil, bounds: GeoBounds(minX: 170, minY: 0, maxX: 190, maxY: 10)).isWorld)
        // Degrees that were not wrapped at the antimeridian are still degrees when the system says so.
        #expect(GeometryPlacement.decide(crs: "OGC:CRS84", bounds: GeoBounds(minX: 170, minY: 0, maxX: 190, maxY: 10)).isWorld)
        if case .plane(let note) = GeometryPlacement.decide(crs: "EPSG:28992", bounds: metres) {
            #expect(note == "The coordinate system (EPSG:28992) is not longitude and latitude: shown without a map.")
        }
    }
}
