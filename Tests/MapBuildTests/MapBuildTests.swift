// The build of the map file (Sources/MapBuild): the shapefile reader against files made here,
// byte by byte as the format has them; what of Natural Earth's tables becomes what on the map;
// and that the file that comes out is the same bytes wherever these tests run, which the builds rely on
// (scripts/build-map-data.sh pins the sum of the real one). Nothing is downloaded.
import Foundation
import Geometry
import MapBuild
import Testing

/// Shapefiles and their tables, written the way the format says.
enum Made {
    static func big(_ v: Int) -> [UInt8] { withUnsafeBytes(of: Int32(v).bigEndian) { Array($0) } }
    static func little(_ v: Int) -> [UInt8] { withUnsafeBytes(of: Int32(v).littleEndian) { Array($0) } }
    static func double(_ v: Double) -> [UInt8] { withUnsafeBytes(of: v.bitPattern.littleEndian) { Array($0) } }

    /// A .shp: `type` 5 is polygons, 3 lines, 1 points (a shape of one part with one point).
    static func shapes(type: Int, _ shapes: [[[GeoPoint]]]) -> Data {
        var records: [UInt8] = []
        for (number, parts) in shapes.enumerated() {
            var content = little(type)
            if type == 1 {
                content += double(parts[0][0].x) + double(parts[0][0].y)
            } else {
                let points = parts.flatMap { $0 }
                let xs = points.map(\.x), ys = points.map(\.y)
                content += double(xs.min() ?? 0) + double(ys.min() ?? 0) + double(xs.max() ?? 0) + double(ys.max() ?? 0)
                content += little(parts.count) + little(points.count)
                var first = 0
                for part in parts {
                    content += little(first)
                    first += part.count
                }
                for p in points { content += double(p.x) + double(p.y) }
            }
            records += big(number + 1) + big(content.count / 2) + content
        }
        var header = big(9994) + [UInt8](repeating: 0, count: 20) + big((100 + records.count) / 2) + little(1000) + little(type)
        header += [UInt8](repeating: 0, count: 100 - header.count)
        return Data(header + records)
    }

    /// A .dbf of text fields, each as wide as its longest value.
    static func table(_ fields: [String], _ rows: [[String]]) -> Data {
        let widths = fields.indices.map { i in max(1, rows.map { $0[i].utf8.count }.max() ?? 1) }
        let headerLength = 32 + 32 * fields.count + 1, rowLength = 1 + widths.reduce(0, +)
        var bytes: [UInt8] = [3, 126, 12, 15] + little(rows.count) + [UInt8(headerLength & 0xFF), UInt8(headerLength >> 8), UInt8(rowLength & 0xFF), UInt8(rowLength >> 8)]
        bytes += [UInt8](repeating: 0, count: 20)
        for (field, width) in zip(fields, widths) {
            var descriptor = Array(field.utf8.prefix(10))
            descriptor += [UInt8](repeating: 0, count: 11 - descriptor.count)
            descriptor += [UInt8(ascii: "C"), 0, 0, 0, 0, UInt8(width)] + [UInt8](repeating: 0, count: 15)
            bytes += descriptor
        }
        bytes.append(0x0D)
        for row in rows {
            bytes.append(0x20)
            for (value, width) in zip(row, widths) { bytes += Array(value.utf8) + [UInt8](repeating: 0x20, count: width - value.utf8.count) }
        }
        bytes.append(0x1A)
        return Data(bytes)
    }

    /// A ring of `n` points around a centre, closed, clockwise as a shapefile has an outer ring
    /// (`hole`: the other way round). Whole numbers divided, no sine: the same points everywhere.
    static func ring(_ n: Int, around c: GeoPoint, radius: Double, hole: Bool = false) -> [GeoPoint] {
        var points: [GeoPoint] = []
        for i in 0..<n {
            // A diamond with uneven sides: the point at `t` of the way round.
            let t = Double(i) / Double(n) * 4
            let side = Int(t), along = t - Double(side)
            let wobble = Double((i * 7919) % 13) / 97
            let r = radius * (1 - wobble / 10)
            let corners = [GeoPoint(0, r), GeoPoint(r * 1.7, 0), GeoPoint(0, -r), GeoPoint(-r * 1.7, 0), GeoPoint(0, r)]
            let a = corners[side], b = corners[side + 1]
            points.append(GeoPoint(c.x + a.x + (b.x - a.x) * along, c.y + a.y + (b.y - a.y) * along))
        }
        if hole { points.reverse() }
        points.append(points[0])
        return points
    }

    /// The seven layers of a small world, as the archives unpack: <folder>/<name>/<name>.shp and .dbf.
    static func world(in folder: URL) throws {
        func write(_ layer: String, type: Int, _ shapes: [[[GeoPoint]]], _ fields: [String], _ rows: [[String]]) throws {
            let name = "ne_10m_" + layer
            let inner = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
            try Made.shapes(type: type, shapes).write(to: inner.appendingPathComponent(name + ".shp"))
            try table(fields, rows).write(to: inner.appendingPathComponent(name + ".dbf"))
        }
        // Two countries: one of two islands, one with a hole in it; the second has its codes in the other column.
        try write("admin_0_countries", type: 5,
                  [[ring(90, around: GeoPoint(-3.21, 40.37), radius: 7.3), ring(24, around: GeoPoint(-17.9, 28.6), radius: 0.9)],
                   [ring(300, around: GeoPoint(101.3, 14.9), radius: 21.7), ring(40, around: GeoPoint(100.1, 15.2), radius: 3.1, hole: true)]],
                  ["NAME", "ISO_A2", "ISO_A2_EH", "ISO_A3", "ISO_A3_EH", "LABEL_X", "LABEL_Y", "MIN_LABEL"],
                  [["Hispania", "HI", "HI", "HIS", "HIS", "-3.4648", "40.0906", "3"], ["Côte d'Été", "-99", "CE", "-99", "CET", "101.25", "15.1", "4.7"]])
        try write("admin_1_states_provinces_lines", type: 3, [[[GeoPoint(-9.1, 40.2), GeoPoint(-3.33, 41.07), GeoPoint(2.9, 39.6)]]], ["MIN_ZOOM"], [["5.5"]])
        try write("admin_1_states_provinces", type: 5, [[ring(12, around: GeoPoint(-6, 40), radius: 2)], [ring(12, around: GeoPoint(0, 40), radius: 2)]],
                  ["name", "longitude", "latitude", "min_label"], [["Lusitania", "-6.01", "40.02", "6"], ["", "0.1", "40.1", "6"]])
        try write("admin_2_counties", type: 5, [[ring(16, around: GeoPoint(-6.5, 40.5), radius: 0.4)]], ["NAME", "longitude", "latitude", "MIN_ZOOM", "MIN_LABEL"],
                  [["Emerita", "-6.5", "40.5", "8", "9"]])
        try write("lakes", type: 5, [[ring(30, around: GeoPoint(99.7, 16.3), radius: 1.9)]], ["min_zoom"], [["4"]])
        try write("rivers_lake_centerlines", type: 3, [[[GeoPoint(89.97, 21.3), GeoPoint(93.1, 19.44), GeoPoint(96.61, 17.9), GeoPoint(98.2, 16.9)], [GeoPoint(179.2, 10), GeoPoint(180, 10.4)]]],
                  ["min_zoom"], [["6.1"]])
        try write("populated_places_simple", type: 1, [[[GeoPoint(-3.7033, 40.4167)]], [[GeoPoint(100.5167, 13.75)]], [[GeoPoint(1, 2)]]],
                  ["name", "min_zoom"], [["Mantua", "3.7"], ["Krung Thep", "2"], ["", "2"]])
    }

    static func scratch() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("map-build-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}

/// FNV-1a over the bytes: enough to say "these very bytes" in one number.
func fingerprint(_ data: Data) -> UInt64 {
    var hash: UInt64 = 0xcbf29ce484222325
    for byte in data { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
    return hash
}

@Suite struct TheShapefileReader {
    @Test func shapesAndRowsAreReadAsWritten() throws {
        let folder = try Made.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Made.world(in: folder)
        let countries = try Shapefile.read(folder, "ne_10m_admin_0_countries")
        #expect(countries.count == 2 && countries[0].parts.count == 2 && countries[1].parts.map(\.count) == [301, 41])
        #expect(countries[0].parts[0] == Made.ring(90, around: GeoPoint(-3.21, 40.37), radius: 7.3))
        // A column is found whatever its case; text is UTF-8 and trimmed; a number is a number or nothing.
        #expect(countries[1].text("name") == "Côte d'Été" && countries[1].text("Name") == "Côte d'Été" && countries[1].text("missing") == "")
        #expect(countries[1].number("MIN_LABEL") == 4.7 && countries[1].number("NAME") == nil)
        let places = try Shapefile.read(folder, "ne_10m_populated_places_simple")
        #expect(places.map(\.parts) == [[[GeoPoint(-3.7033, 40.4167)]], [[GeoPoint(100.5167, 13.75)]], [[GeoPoint(1, 2)]]])
        #expect(places[2].attributes["name"] == nil)
        let rivers = try Shapefile.read(folder, "ne_10m_rivers_lake_centerlines")
        #expect(rivers.count == 1 && rivers[0].parts.map(\.count) == [4, 2])
    }

    @Test func whatIsNotAShapefileIsRefusedAndNeverTraps() throws {
        let good = Made.shapes(type: 5, [[Made.ring(8, around: GeoPoint(0, 0), radius: 1)]])
        #expect(try Shapefile.shapes(good, name: "t").count == 1)
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(Data("not a shapefile".utf8), name: "t") }
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(Data(repeating: 0, count: 200), name: "t") }
        // A record that says it is longer than the file, counts that do not fit their record, a type that is not read.
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(good.prefix(good.count - 9), name: "t") }
        var counts = good
        counts.replaceSubrange(148..<152, with: Made.little(1_000_000))
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(counts, name: "t") }
        var parts = good
        parts.replaceSubrange(152..<156, with: Made.little(-5))
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(parts, name: "t") }
        var type = good
        type.replaceSubrange(108..<112, with: Made.little(31))
        #expect(throws: ShapefileError.self) { try Shapefile.shapes(type, name: "t") }
        // Every cut of the file and every single damaged byte: an error or shapes, never a trap.
        for length in stride(from: 0, to: good.count, by: 3) { _ = try? Shapefile.shapes(good.prefix(length), name: "t") }
        for at in 0..<min(good.count, 160) {
            var broken = good
            broken[at] ^= 0xFF
            _ = try? Shapefile.shapes(broken, name: "t")
        }

        let table = Made.table(["name", "n"], [["a", "1"], ["bcd", "22"]])
        #expect(try Shapefile.table(table, name: "t") == [["name": "a", "n": "1"], ["name": "bcd", "n": "22"]])
        #expect(throws: ShapefileError.self) { try Shapefile.table(Data([1, 2, 3]), name: "t") }
        #expect(throws: ShapefileError.self) { try Shapefile.table(table.prefix(table.count - 4), name: "t") }
        for at in 0..<table.count {
            var broken = table
            broken[at] ^= 0xFF
            _ = try? Shapefile.table(broken, name: "t")
        }
    }

    @Test func shapesWithoutTheirRowsAreRefused() throws {
        let folder = try Made.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Made.world(in: folder)
        let lakes = folder.appendingPathComponent("ne_10m_lakes")
        try Made.table(["min_zoom"], [["4"], ["5"]]).write(to: lakes.appendingPathComponent("ne_10m_lakes.dbf"))
        #expect(throws: ShapefileError.self) { try Shapefile.read(folder, "ne_10m_lakes") }
        #expect(throws: (any Error).self) { try Shapefile.read(folder, "ne_10m_not_there") }
    }
}

@Suite struct TheMapBuilder {
    @Test func theTablesBecomeOutlinesNamesAndCountries() throws {
        let folder = try Made.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Made.world(in: folder)
        let source = try BuildMap.source(from: folder, levels: 8)
        // Outlines: two countries, a border, a county, a lake, a river, in the order the builder reads them.
        #expect(source.features.map(\.layer) == [.land, .land, .admin1, .admin2, .lakes, .rivers])
        // A web zoom is a depth 2.3 less, rounded up, and never below what its layer starts at.
        #expect(source.features.map(\.minLevel) == [0, 0, 4, 6, 2, 4])
        #expect(BuildMap.level(zoom: nil, least: 3, levels: 8) == 3 && BuildMap.level(zoom: 20, levels: 8) == 7 && BuildMap.level(zoom: 0, levels: 8) == 0)
        // Names: the countries where the table puts them, a state and a county that have a name, the towns that have one.
        #expect(source.labels == [
            MapLabel(kind: .country, level: 1, position: GeoPoint(-3.4648, 40.0906), name: "Hispania"),
            MapLabel(kind: .country, level: 3, position: GeoPoint(101.25, 15.1), name: "Côte d'Été"),
            MapLabel(kind: .state, level: 4, position: GeoPoint(-6.01, 40.02), name: "Lusitania"),
            MapLabel(kind: .county, level: 7, position: GeoPoint(-6.5, 40.5), name: "Emerita"),
            MapLabel(kind: .place, level: 2, position: GeoPoint(-3.7033, 40.4167), name: "Mantua"),
            MapLabel(kind: .place, level: 1, position: GeoPoint(100.5167, 13.75), name: "Krung Thep"),
        ])
        // Countries: a code that the table marks as missing (-99) is taken from the column beside it.
        #expect(source.countries.map(\.name) == ["Hispania", "Côte d'Été"])
        #expect(source.countries.map(\.code2) == ["HI", "CE"] && source.countries.map(\.code3) == ["HIS", "CET"])
        // Two islands are two polygons; a ring that runs the other way is a hole of the one before it.
        #expect(source.countries[0].geometry.polygons.map(\.rings.count) == [1, 1])
        #expect(source.countries[1].geometry.polygons.map(\.rings.count) == [2])
        // A part of the world alone.
        let water = try BuildMap.source(from: folder, parts: .water, levels: 8)
        #expect(water.features.map(\.layer) == [.lakes, .rivers] && water.labels.isEmpty && water.countries.isEmpty)
    }

    @Test func theProgramWritesAMapTheAppReads() throws {
        let folder = try Made.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Made.world(in: folder.appendingPathComponent("in"))
        let out = folder.appendingPathComponent("small.duxmap")
        try BuildMap.run([folder.appendingPathComponent("in").path, out.path, "--info", "a small world"], program: "test")
        let map = try WorldMap(contentsOf: out)
        #expect(map.levels == [1, 3, 5, 7] && map.info == "a small world" && map.labels.count == 6)
        #expect(map.country("CE")?.name == "Côte d'Été" && map.country("his")?.geometry.polygons.count == 2)
        // The lake is in the tile around it from the level it begins at, as an area inside the land.
        let around = GeoBounds(minX: 99.6, minY: 16.2, maxX: 99.8, maxY: 16.4)
        let coarse = try #require(map.tiles(level: 1, touching: around).first.flatMap { map.tile($0) })
        #expect(coarse.layers[.land] != nil && coarse.layers[.lakes] == nil)
        let fine = try #require(map.tiles(level: 5, touching: around).first.flatMap { map.tile($0) })
        #expect(fine.layers[.land] != nil && fine.layers[.lakes] != nil)
        // The county's border only at the deepest level.
        let county = GeoBounds(minX: -6.6, minY: 40.4, maxX: -6.4, maxY: 40.6)
        #expect(map.tiles(level: 5, touching: county).first.flatMap { map.tile($0) }?.layers[.admin2] == nil)
        #expect(map.tiles(level: 7, touching: county).first.flatMap { map.tile($0) }?.layers[.admin2] != nil)

        #expect(throws: BuildMapUsage.self) { try BuildMap.run([folder.path], program: "test") }
        #expect(throws: (any Error).self) { try BuildMap.run([folder.appendingPathComponent("nothing").path, out.path], program: "test") }
    }

    /// The builds hold the real map against one pinned sum, whichever machine made it. This is the
    /// same promise in small: outlines that are simplified, cut at tile edges and rounded, and
    /// numbers read from text, give these very bytes wherever this runs (a Mac and Windows, so far).
    @Test func theSameInputGivesTheSameBytesOnEveryMachine() throws {
        let folder = try Made.scratch()
        defer { try? FileManager.default.removeItem(at: folder) }
        try Made.world(in: folder)
        var source = try BuildMap.source(from: folder, levels: 8)
        source.info = "a small world"
        let (data, statistics) = MapFileWriter().write(source)
        #expect(MapFileWriter().write(source).data == data)
        #expect(statistics.totalBytes == data.count)
        #expect(data.count == theSmallWorld.bytes, "the small world is \(data.count) bytes")
        #expect(fingerprint(data) == theSmallWorld.fingerprint, "the small world's fingerprint is 0x\(String(fingerprint(data), radix: 16))")
    }
}

/// What the small world of these tests weighs and is, as first built (on a Mac, arm64). It
/// changes when the builder or the writer changes what they make, and then the real map's sum
/// in scripts/build-map-data.sh moves as well.
let theSmallWorld = (bytes: 37264, fingerprint: UInt64(0x8d2c_3d35_c228_fe1b))
