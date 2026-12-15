// geometry-check: the geometry views without the app. For working on them, for their
// pictures, and for building the map file; not part of the app's bundle.
//
//   geometry-check sheet <out.png> [--dark]
//       the sketches of the test geometries as a grid cell shows them, at 40 x 18 and 200 x 120
//   geometry-check map <out.png> (--sql <query> | --wkt <text> | --country <name> | --test <name>)...
//                  [--dark] [--width n] [--height n] [--zoom factor] [--center lon,lat] [--pointer x,y]
//       the map panel with the geometries of every GEOMETRY, WKB or WKT column of the query's
//       result (and of the other sources given), as the view draws itself
//   geometry-check shots <folder>      every picture of the set, light and dark
//   geometry-check show (--sql ... | --wkt ... | --country ... | --test ...)   the panel in a window
//   geometry-check measure             what a sketch and a drawing of the map cost
//   geometry-check build-map <folder> <out.duxmap> [--info <text>] [--report]
//       the map file from unpacked Natural Earth archives (scripts/build-map-data.sh); the
//       builder is Sources/MapBuild, which `dux-map-build` runs where there is no AppKit
//
// Queries run on the app's engine in memory; `--home <folder>` is where it keeps its files
// (a temporary folder without it). The map file is the one WorldMapFile finds; `--map-file`
// names another.
import AppKit
import DuckDBEngine
import Foundation
import Geometry
import GeometryViews
import MapBuild

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}

let arguments = Array(CommandLine.arguments.dropFirst())
func option(_ name: String) -> String? {
    guard let i = arguments.firstIndex(of: name), i + 1 < arguments.count else { return nil }
    return arguments[i + 1]
}
func options(_ name: String) -> [String] {
    arguments.indices.filter { arguments[$0] == name && $0 + 1 < arguments.count }.map { arguments[$0 + 1] }
}

/// The geometries SQL can make for a test, by name.
enum TestGeometry {
    static let all: [(name: String, sql: String)] = [
        ("point", "SELECT 'POINT(4.9041 52.3676)'::GEOMETRY AS g"),
        ("line", "SELECT 'LINESTRING(4.9041 52.3676, 4.4777 51.9244, 4.3517 50.8503, 2.3522 48.8566, 7.2620 43.7102, 12.4964 41.9028)'::GEOMETRY AS g"),
        ("hole", "SELECT 'POLYGON((-9.2 38.6, -6.0 36.2, -1.6 37.2, 0.3 39.6, 3.2 41.9, -1.8 43.4, -8.9 43.6, -9.2 38.6), (-5.2 39.0, -2.6 39.0, -2.6 41.4, -5.2 41.4, -5.2 39.0))'::GEOMETRY AS g"),
        ("antimeridian", """
            SELECT 'MULTIPOLYGON(((177.2 -18.3, 178.7 -18.3, 178.7 -17.3, 177.2 -17.3, 177.2 -18.3)), ((179.2 -17.0, 180 -17.0, 180 -16.1, 179.2 -16.1, 179.2 -17.0)), \
            ((-180 -17.0, -179.6 -17.0, -179.6 -16.1, -180 -16.1, -180 -17.0)), ((-179.2 -18.9, -178.4 -18.9, -178.4 -18.2, -179.2 -18.2, -179.2 -18.9)))'::GEOMETRY AS g
            """),
        // A million points: a circle of eight degrees with two waves on it, around a point in the Sahel.
        ("large", """
            SELECT ('POLYGON((' || string_agg(format('{:.6f} {:.6f}', 12 + r * cos(a), 14 + r * sin(a)), ',' ORDER BY i) || '))')::GEOMETRY AS g
            FROM (SELECT i, 2 * pi() * (i % 1000000) / 1000000 AS a, 8 + 1.4 * sin(9 * 2 * pi() * (i % 1000000) / 1000000) + 0.15 * sin(1700 * 2 * pi() * (i % 1000000) / 1000000) AS r
                  FROM range(1000001) t(i))
            """),
        // Metres of the Dutch national grid, with the system said in full (DuckDB without the
        // spatial extension takes a definition, not the bare code).
        ("projected", """
            SELECT ST_SetCRS('POLYGON((117400 485100, 120900 483300, 125600 484900, 127200 488600, 123900 491900, 119300 491100, 117400 485100), \
            (121000 486500, 123000 486500, 123000 488500, 121000 488500, 121000 486500))'::GEOMETRY,
            '{"type": "ProjectedCRS", "name": "Amersfoort / RD New", "id": {"authority": "EPSG", "code": 28992}}') AS g
            """),
        // The same numbers with nothing said about them.
        ("metres", "SELECT 'LINESTRING(117400 485100, 120900 483300, 125600 484900, 127200 488600, 123900 491900)'::GEOMETRY AS g"),
        ("collection", "SELECT 'GEOMETRYCOLLECTION(POINT(13.4 52.5), LINESTRING(13.4 52.5, 14.4 50.1, 16.4 48.2), POLYGON((18.9 47.3, 19.3 47.3, 19.3 47.7, 18.9 47.7, 18.9 47.3)))'::GEOMETRY AS g"),
        ("points", "SELECT ('MULTIPOINT(' || string_agg(format('{:.3f} {:.3f}', -100 + 12 * sin(i * 0.7) * (i % 17) / 17, 40 + 6 * cos(i * 1.3) * (i % 13) / 13), ',') || ')')::GEOMETRY AS g FROM range(300) t(i)"),
    ]
    static func sql(_ name: String) -> String {
        guard let found = all.first(where: { $0.name == name }) else { fail("no test geometry \"\(name)\": \(all.map(\.name).joined(separator: ", "))") }
        return found.sql
    }
}

/// What a source gave: geometries, and the coordinate system of their column.
struct Loaded {
    var items: [MapPanelItem] = []
    var crs: String?
    var cells: [(title: String, sample: GeometrySample, column: GeometryColumn)] = []
}

/// Runs a query on the app's engine and reads every column of it that holds geometries.
/// GEOMETRY columns are asked for as WKB in hex, which a result's text carries whole; BLOB
/// columns as hex too; text as it is.
func load(sql: String, into loaded: inout Loaded) async {
    let home = option("--home").map { URL(fileURLWithPath: $0) } ?? FileManager.default.temporaryDirectory.appendingPathComponent("geometry-check-\(getpid())")
    do {
        let engine = try LocalEngine(configuration: .init(resultStoreDirectory: home.appendingPathComponent("results")))
        var instanceOptions = InstanceOptions()
        instanceOptions.autoinstallExtensions = false
        instanceOptions.extensionDirectory = home.appendingPathComponent("extensions")
        // The engine's own idea of a home stays inside the folder given, like its extensions.
        instanceOptions.settings = ["home_directory": home.path, "secret_directory": home.appendingPathComponent("secrets").path]
        let instance = try await engine.open(.memory, options: instanceOptions)
        let session = try instance.newSession()
        func rows(_ statement: String) async throws -> (columns: [ResultColumn], page: ResultPage) {
            let outcome = await session.run(statement, onProgress: nil)
            switch outcome.status {
            case .result(let handle):
                let page = try await handle.page(offset: 0, count: 500, structured: false, textLimit: nil)
                return (handle.columns, page)
            case .failed(let error): fail("the query failed: \(error.message)")
            default: fail("the statement returned no rows")
            }
        }
        let trimmed = sql.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t;"))
        let first = try await rows("SELECT * FROM (\(trimmed)) LIMIT 0")
        var picked: [(index: Int, name: String, type: String)] = []
        var selection: [String] = []
        for (i, column) in first.columns.enumerated() {
            let quoted = "\"" + column.name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            let upper = column.typeName.uppercased()
            if upper.hasPrefix("GEOMETRY") {
                selection.append("hex(ST_AsWKB(\(quoted)))")
            } else if upper == "BLOB" {
                selection.append("hex(\(quoted))")
            } else if upper == "VARCHAR" {
                selection.append(quoted)
            } else {
                continue
            }
            // The engine names the type without its parameter; DuckDB's own `typeof` says the
            // coordinate system too.
            var type = column.typeName
            if upper.hasPrefix("GEOMETRY") {
                let named = try await rows("SELECT typeof(\(quoted)) FROM (\(trimmed)) LIMIT 1").page
                if named.rowCount > 0, let full = named.text(row: 0, column: 0) { type = full }
            }
            picked.append((i, column.name, type))
        }
        guard !picked.isEmpty else { fail("the query has no GEOMETRY, BLOB or VARCHAR column") }
        let result = try await rows("SELECT \(selection.joined(separator: ", ")) FROM (\(trimmed))")
        for (position, column) in picked.enumerated() {
            var samples: [GeometrySample] = []
            for row in 0..<result.page.rowCount {
                guard let text = result.page.text(row: row, column: position) else { samples.append(.null); continue }
                if column.type.uppercased() == "VARCHAR" {
                    samples.append(.text(text))
                } else if let bytes = GeometrySniffer.bytes(ofHex: text) {
                    samples.append(.bytes(Data(bytes)))
                } else {
                    samples.append(.bytes(Data()))
                }
            }
            guard let detected = GeometryColumn.detect(typeName: column.type, samples: samples) else { continue }
            if detected.crs != nil { loaded.crs = detected.crs }
            for (row, sample) in samples.enumerated() {
                let title = result.page.rowCount == 1 ? column.name : "\(column.name), row \(row + 1)"
                loaded.cells.append((title, sample, detected))
                if let geometry = try? detected.read(sample) { loaded.items.append(MapPanelItem(geometry: geometry, title: title)) }
            }
        }
        await instance.close()
        await engine.shutdown()
        if option("--home") == nil { try? FileManager.default.removeItem(at: home) }
    } catch {
        fail("the engine: \(error)")
    }
}

func worldMap() -> WorldMap? {
    if let path = option("--map-file") {
        guard let map = try? WorldMap(contentsOf: URL(fileURLWithPath: path)) else { fail("\(path) is not a map file") }
        return map
    }
    return WorldMapFile.shared
}

/// Everything the arguments name, in their order of kind: queries, tests, texts, countries.
func loadAll() async -> Loaded {
    var loaded = Loaded()
    for sql in options("--sql") { await load(sql: sql, into: &loaded) }
    for name in options("--test") { await load(sql: TestGeometry.sql(name), into: &loaded) }
    for text in options("--wkt") {
        do {
            let geometry = try WKTReader.read(text)
            loaded.items.append(MapPanelItem(geometry: geometry, title: "text"))
            loaded.cells.append(("text", .text(text), GeometryColumn(encoding: .wkt)))
        } catch {
            fail("--wkt: \(GeometryLabel.failure(error))")
        }
    }
    for name in options("--country") {
        guard let country = worldMap()?.country(name) else { fail("no country \"\(name)\" in the map file") }
        loaded.items.append(MapPanelItem(geometry: country.geometry, title: country.name))
    }
    return loaded
}

func write(_ rep: NSBitmapImageRep?, to path: String) {
    guard let data = rep?.representation(using: .png, properties: [:]) else { fail("no picture for \(path)") }
    do { try data.write(to: URL(fileURLWithPath: path)) } catch { fail("\(path): \(error.localizedDescription)") }
    print("wrote \(path)")
}

/// The panel for what was loaded, with the view the arguments ask for.
@MainActor func panel(_ loaded: Loaded, width: Double, height: Double, zoom: Double? = nil, center: GeoPoint? = nil, pointer: GeoPoint? = nil) -> MapPanelView {
    let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: width, height: height), map: worldMap())
    view.show(loaded.items, crs: loaded.crs)
    var viewport = view.viewport
    if let center {
        let q = viewport.projection.forward(center)
        viewport.centerU = q.x
        viewport.centerV = q.y
    }
    if let zoom { viewport = viewport.zoomed(by: zoom) }
    if center != nil || zoom != nil { view.setViewport(viewport) }
    if let pointer { view.readOut(at: pointer) }
    return view
}

func pair(_ text: String?) -> GeoPoint? {
    guard let parts = text?.split(separator: ",").compactMap({ Double($0.trimmingCharacters(in: .whitespaces)) }), parts.count == 2 else { return nil }
    return GeoPoint(parts[0], parts[1])
}

@MainActor func run() async {
    guard let command = arguments.first else { fail("usage: geometry-check sheet|map|shots|show|measure|build-map …") }
    _ = NSApplication.shared
    switch command {
    case "build-map":
        do { try BuildMap.run(Array(arguments.dropFirst()), program: "geometry-check build-map") } catch let usage as BuildMapUsage { fail(usage.description) } catch { fail("build-map: \(error)") }
    case "sheet":
        guard arguments.count >= 2 else { fail("usage: geometry-check sheet <out.png> [--dark]") }
        var loaded = Loaded()
        for test in TestGeometry.all { await load(sql: test.sql, into: &loaded) }
        if let country = worldMap()?.country("Italy") {
            let wkb = Pictures.wkb(of: country.geometry)
            loaded.cells.append(("country", .bytes(wkb), GeometryColumn(encoding: .wkb)))
        }
        loaded.cells.append(("damaged", .bytes(Data([1, 3, 0, 0, 0, 9, 9, 9, 9])), GeometryColumn(encoding: .wkb)))
        write(Pictures.sheet(loaded.cells, dark: arguments.contains("--dark")), to: arguments[1])
    case "map":
        guard arguments.count >= 2 else { fail("usage: geometry-check map <out.png> --sql <query> …") }
        let loaded = await loadAll()
        let view = panel(loaded, width: Double(option("--width") ?? "") ?? 760, height: Double(option("--height") ?? "") ?? 480,
                         zoom: Double(option("--zoom") ?? ""), center: pair(option("--center")), pointer: pair(option("--pointer")))
        write(view.picture(dark: arguments.contains("--dark")), to: arguments[1])
        print(view.accessibilityLabel() ?? "")
        print(view.accessibilityValue() as? String ?? "")
    case "shots":
        guard arguments.count >= 2 else { fail("usage: geometry-check shots <folder>") }
        await Pictures.shots(into: URL(fileURLWithPath: arguments[1]))
    case "measure":
        await Measure.run()
    case "show":
        let loaded = await loadAll()
        let controller = MapPanelViewController(items: loaded.items, crs: loaded.crs, size: NSSize(width: 820, height: 540), map: worldMap())
        let window = NSWindow(contentViewController: controller)
        window.title = "Geometry"
        window.styleMask.insert(.resizable)
        window.center()
        NSApp.setActivationPolicy(.regular)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in exit(0) }
        return
    default:
        fail("unknown command \(command)")
    }
    exit(0)
}

Task { @MainActor in await run() }
NSApplication.shared.run()
