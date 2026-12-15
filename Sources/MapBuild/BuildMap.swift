// Builds the app's map file from Natural Earth's shapefiles (ThirdParty/natural-earth has
// which files, their version and their licence; scripts/build-map-data.sh fetches them,
// checks them and calls this, and scripts/build-windows.ps1 does the same on Windows).
// Foundation only, so that the file is made wherever the app is built: `dux-map-build` is
// this as a program, and `geometry-check build-map` on a Mac is the same code.
//
// The same input gives the same file, byte for byte, on a Mac (arm64) and on Windows (x64),
// where it has been built: nothing here or in the writer depends on the order of a dictionary
// or on the machine's arithmetic beyond IEEE addition, multiplication, division and rounding.
// scripts/build-map-data.sh pins the file's sum, and both builds hold what they made against it.
//
// What goes in, all from the 1:10m set, so that every level of the pyramid is the same
// outline at another fineness and nothing jumps when the level changes:
//
//   admin_0_countries               the land, with coasts and borders as its outline; the
//                                   countries' names and their own shapes
//   admin_1_states_provinces_lines  the borders of states and provinces (each once)
//   admin_1_states_provinces        their names, at the points the table gives
//   admin_2_counties                the borders and names of counties (United States only)
//   lakes, rivers_lake_centerlines  water
//   populated_places_simple         the names of cities and towns
//
// When something first shows is the table's own `min_zoom` / `min_label` (a zoom of the
// usual web maps), turned into a depth of this map (`WorldMap.depth`): a depth's tiles would
// be drawn up to 640 points wide, a web zoom's 256 pixels, and the pyramid has two tiles side
// by side where the web has one, so a depth is about a zoom less 2.3.
import Foundation
import Geometry

/// What the program was not given.
public struct BuildMapUsage: Error, CustomStringConvertible {
    public var description: String
}

public enum BuildMap {
    public static let layers = ["ne_10m_admin_0_countries", "ne_10m_admin_1_states_provinces_lines", "ne_10m_admin_1_states_provinces",
                         "ne_10m_admin_2_counties", "ne_10m_lakes", "ne_10m_rivers_lake_centerlines", "ne_10m_populated_places_simple"]

    /// Which parts of the source go in, to say what each costs.
    public struct Parts: OptionSet, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let countries = Parts(rawValue: 1)
        public static let states = Parts(rawValue: 2)
        public static let counties = Parts(rawValue: 4)
        public static let water = Parts(rawValue: 8)
        public static let places = Parts(rawValue: 16)
        public static let all: Parts = [.countries, .states, .counties, .water, .places]
    }

    public static func level(zoom: Double?, least: Int = 0, levels: Int) -> Int {
        guard let zoom else { return least }
        return max(least, min(levels - 1, Int((zoom - 2.3).rounded(.up))))
    }

    /// Outer rings (clockwise in a shapefile) each begin a polygon; the rings after one are its holes.
    public static func polygons(_ parts: [[GeoPoint]]) -> [GeoPolygon] {
        var out: [GeoPolygon] = []
        for ring in parts where ring.count >= 4 {
            var twiceArea = 0.0
            for i in 1..<ring.count { twiceArea += (ring[i].x - ring[i - 1].x) * (ring[i].y + ring[i - 1].y) }
            if twiceArea >= 0 || out.isEmpty { out.append(GeoPolygon(rings: [ring])) } else { out[out.count - 1].rings.append(ring) }
        }
        return out
    }

    public static func source(from folder: URL, parts: Parts = .all, levels: Int, countryNames prefix: String = "ne_10m") throws -> MapSource {
        var source = MapSource()
        func name(_ layer: String) -> String { prefix + layer }
        if parts.contains(.countries) {
            for record in try Shapefile.read(folder, name("_admin_0_countries")) {
                source.features.append(MapSourceFeature(layer: .land, rings: record.parts))
                let label = record.text("NAME")
                func code(_ a: String, _ b: String) -> String {
                    let first = record.text(a)
                    return first.isEmpty || first.hasPrefix("-") ? (record.text(b).hasPrefix("-") ? "" : record.text(b)) : first
                }
                source.countries.append(MapCountry(name: label, code2: code("ISO_A2", "ISO_A2_EH"), code3: code("ISO_A3", "ISO_A3_EH"),
                                                   geometry: Geometry(kind: .multiPolygon, polygons: polygons(record.parts))))
                if let x = record.number("LABEL_X"), let y = record.number("LABEL_Y"), !label.isEmpty {
                    source.labels.append(MapLabel(kind: .country, level: level(zoom: record.number("MIN_LABEL"), levels: levels), position: GeoPoint(x, y), name: label))
                }
            }
        }
        if parts.contains(.states) {
            for record in try Shapefile.read(folder, name("_admin_1_states_provinces_lines")) {
                source.features.append(MapSourceFeature(layer: .admin1, minLevel: level(zoom: record.number("MIN_ZOOM"), least: 2, levels: levels), rings: record.parts))
            }
            // Only the table of the areas is used: a name and where to put it.
            for record in try Shapefile.read(folder, name("_admin_1_states_provinces")) {
                let label = record.text("name")
                guard !label.isEmpty, let x = record.number("longitude"), let y = record.number("latitude") else { continue }
                source.labels.append(MapLabel(kind: .state, level: level(zoom: record.number("min_label"), least: 3, levels: levels), position: GeoPoint(x, y), name: label))
            }
        }
        if parts.contains(.counties) {
            for record in try Shapefile.read(folder, name("_admin_2_counties")) {
                source.features.append(MapSourceFeature(layer: .admin2, minLevel: level(zoom: record.number("MIN_ZOOM"), least: 5, levels: levels), rings: record.parts))
                let label = record.text("NAME")
                guard !label.isEmpty, let x = record.number("longitude"), let y = record.number("latitude") else { continue }
                source.labels.append(MapLabel(kind: .county, level: level(zoom: record.number("MIN_LABEL"), least: 6, levels: levels), position: GeoPoint(x, y), name: label))
            }
        }
        if parts.contains(.water) {
            for record in try Shapefile.read(folder, name("_lakes")) {
                source.features.append(MapSourceFeature(layer: .lakes, minLevel: level(zoom: record.number("min_zoom"), least: 1, levels: levels), rings: record.parts))
            }
            for record in try Shapefile.read(folder, name("_rivers_lake_centerlines")) {
                source.features.append(MapSourceFeature(layer: .rivers, minLevel: level(zoom: record.number("min_zoom"), least: 2, levels: levels), rings: record.parts))
            }
        }
        if parts.contains(.places) {
            for record in try Shapefile.read(folder, name("_populated_places_simple")) {
                guard let p = record.parts.first?.first, !record.text("name").isEmpty else { continue }
                source.labels.append(MapLabel(kind: .place, level: level(zoom: record.number("min_zoom"), least: 1, levels: levels), position: p, name: record.text("name")))
            }
        }
        return source
    }

    static func megabytes(_ bytes: Int) -> String { String(format: "%.2f MB", Double(bytes) / 1_048_576) }

    /// `<natural-earth-folder> <out> [--info <text>] [--report]`; `program` is what the usage line calls it.
    public static func run(_ arguments: [String], program: String) throws {
        guard arguments.count >= 2 else { throw BuildMapUsage(description: "usage: \(program) <folder of unpacked Natural Earth archives> <out.duxmap> [--info <text>] [--report]") }
        let folder = URL(fileURLWithPath: arguments[0])
        let writer = MapFileWriter()
        var source = try source(from: folder, levels: 8)
        if let i = arguments.firstIndex(of: "--info"), i + 1 < arguments.count { source.info = arguments[i + 1] }
        let started = Date()
        let (data, stats) = writer.write(source)
        try data.write(to: URL(fileURLWithPath: arguments[1]))
        print("wrote \(arguments[1]): \(megabytes(stats.totalBytes)), \(stats.tileCount) tiles, \(source.labels.count) names, \(source.countries.count) countries, in \(String(format: "%.1f", Date().timeIntervalSince(started))) s")
        print("  tile index \(megabytes(stats.indexBytes)), names \(megabytes(stats.labelBytes)), country shapes \(megabytes(stats.countryBytes))")
        print("  by level:")
        for level in stats.tiles.keys.sorted() {
            let cells = stats.tiles[level]!
            let points = cells.values.reduce(0) { $0 + $1.points }
            let detail = MapLayer.allCases.compactMap { layer in cells[layer].map { "\(layer) \(megabytes($0.bytes))" } }.joined(separator: ", ")
            print("    level \(level) (tiles of \(MapTileID.size(level: level))°): \(megabytes(stats.bytes(level: level))), \(points) points: \(detail)")
        }
        print("  by layer: " + MapLayer.allCases.map { "\($0) \(megabytes(stats.bytes(layer: $0)))" }.joined(separator: ", "))
        guard arguments.contains("--report") else { return }
        // What each choice would cost, each as a whole file of its own.
        func size(_ name: String, _ parts: Parts, levels: [Int], prefix: String = "ne_10m") {
            var w = MapFileWriter()
            w.levels = levels
            guard let s = try? self.source(from: folder, parts: parts, levels: 8, countryNames: prefix) else {
                print("  \(name): its files are not in the folder")
                return
            }
            let (_, st) = w.write(s)
            print("  \(name): \(megabytes(st.totalBytes)) (\(st.tileCount) tiles)")
        }
        print("alternatives:")
        size("1:110m countries only, levels 0 and 2", .countries, levels: [0, 2], prefix: "ne_110m")
        size("1:50m countries only, levels 0, 2 and 4", .countries, levels: [0, 2, 4], prefix: "ne_50m")
        size("1:10m countries only", .countries, levels: [1, 3, 5, 7])
        size("1:10m countries and states", [.countries, .states], levels: [1, 3, 5, 7])
        size("1:10m countries, states, counties", [.countries, .states, .counties], levels: [1, 3, 5, 7])
        size("1:10m countries, states, counties, water", [.countries, .states, .counties, .water], levels: [1, 3, 5, 7])
        size("1:10m all, every level 0 to 7", .all, levels: Array(0...7))
        size("1:10m all, levels 1, 3, 5, 6", .all, levels: [1, 3, 5, 6])
    }
}
