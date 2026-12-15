// The map panels of the window, without the window: a panel is opened on geometries, the window's commands size,
// move and zoom it, and each time a picture arrives that exists and has the size that was asked for. (What is in
// the picture is decided by Geometry's MapScene and tested there, on both platforms.)
#if os(Windows)
import Foundation
import Geometry
import Testing
@testable import DuxCore

@MainActor
@Suite(.serialized)
struct MapCoreTests {
    final class Events {
        var all: [[String: Any]] = []
        func picture(_ id: String, _ seq: Int) -> [String: Any]? { all.first { $0["id"] as? String == id && $0["seq"] as? Int == seq } }
    }

    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dux-map-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    /// A map small enough to make here: one country with a name.
    static func smallMapFile() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var source = MapSource()
        source.features.append(MapSourceFeature(layer: .land, rings: [[GeoPoint(-20, 10), GeoPoint(-20, 30), GeoPoint(20, 30), GeoPoint(20, 10), GeoPoint(-20, 10)]]))
        source.labels = [MapLabel(kind: .country, level: 0, position: GeoPoint(0, 20), name: "Somewhere")]
        var writer = MapFileWriter()
        writer.levels = [0, 2, 4]
        let file = folder.appendingPathComponent("small.duxmap")
        try writer.write(source).data.write(to: file)
        return file
    }

    static func panels(map: URL?, _ events: Events) -> MapPanels {
        MapPanels(scratch: folder.appendingPathComponent("pictures-\(UUID().uuidString)", isDirectory: true), environment: map.map { ["DUX_MAP": $0.path] } ?? ["DUX_MAP": folder.appendingPathComponent("none.duxmap").path]) { events.all.append($0) }
    }

    static func wait(_ what: String, seconds: Double = 30, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { Issue.record("waited \(seconds) s for: \(what)"); return }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
    }

    /// The width and height a PNG file says it has.
    static func pngSize(_ path: String) -> (width: Int, height: Int)? {
        guard let data = FileManager.default.contents(atPath: path), data.count > 24, data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
        func number(_ at: Int) -> Int { data[at..<at + 4].reduce(0) { $0 << 8 | Int($1) } }
        return (number(16), number(20))
    }

    /// Sends a command and waits for the picture it announces.
    static func view(_ panels: MapPanels, _ events: Events, _ command: [String: Any]) async throws -> [String: Any] {
        var command = command
        command["cmd"] = "mapView"
        let answer = panels.command("mapView", command) ?? [:]
        guard let seq = answer["seq"] as? Int, let id = command["id"] as? String else { return answer }
        try await wait("picture \(seq) of \(id)") { events.picture(id, seq) != nil }
        return events.picture(id, seq) ?? [:]
    }

    @Test func aPanelIsOpenedSizedMovedZoomedFittedAndClosed() async throws {
        let events = Events()
        let panels = MapCoreTests.panels(map: try MapCoreTests.smallMapFile(), events)
        #expect(panels.hasMap)
        let square = MapItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16))"), title: "row 3")
        panels.open(id: "sql:7:3", items: [square], crs: nil, title: "geom, row 3")
        // What is not a map command is not answered here; a panel that is not there is gone.
        #expect(panels.command("rows", [:]) == nil)
        #expect(panels.command("mapView", ["id": "other", "width": 10, "height": 10])?["gone"] as? Bool == true)
        #expect(panels.command("mapReadout", ["id": "other", "x": 1, "y": 1])?["gone"] as? Bool == true)

        // The first picture: the size in the view's units, twice as many pixels at scale 2.
        var shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 600, "height": 240, "scale": 2, "dark": false, "op": "show"])
        #expect(shown["event"] as? String == "map" && shown["seq"] as? Int == 1 && shown["width"] as? Double == 600 && shown["height"] as? Double == 240)
        #expect(shown["title"] as? String == "geom, row 3" && shown["note"] == nil && shown["fitted"] as? Bool == true)
        #expect((shown["spoken"] as? String)?.hasPrefix("row 3: Polygon") == true && (shown["spoken"] as? String)?.hasSuffix("shown on a map of the world") == true)
        #expect((shown["position"] as? String)?.hasPrefix("Centred on 20.") == true)
        let first = try #require(shown["file"] as? String)
        let size = try #require(MapCoreTests.pngSize(first))
        #expect(size.width == 1200 && size.height == 480)
        let fit = try #require(panels.session(id: "sql:7:3")).viewport
        #expect(fit.width == 600 && fit.height == 240)
        // How far the next gesture can go from this picture.
        #expect(shown["zoomOut"] as? Double == fit.minScale / fit.scale && shown["zoomIn"] as? Double == MapViewport.maxWorldScale / fit.scale)
        #expect((shown["panDown"] as? Double ?? 0) > 100 && (shown["panUp"] as? Double ?? 0) > 100)

        // The read-out under a point, at once: the middle of the square.
        #expect((panels.command("mapReadout", ["id": "sql:7:3", "x": 300, "y": 120])?["text"] as? String)?.hasPrefix("20.") == true)

        // Dragged: the map follows; the picture before it is removed once the new one is announced.
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 600, "height": 240, "scale": 2, "dark": false, "op": "pan", "dx": 40, "dy": -10])
        #expect(panels.session(id: "sql:7:3")?.viewport == fit.panned(byX: 40, y: -10) && shown["fitted"] as? Bool == false && shown["seq"] as? Int == 2)
        let second = try #require(shown["file"] as? String)
        #expect(second != first && FileManager.default.fileExists(atPath: second) && !FileManager.default.fileExists(atPath: first))

        // Zoomed around a point, in dark and at another scale and size.
        let before = try #require(panels.session(id: "sql:7:3")).viewport
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 600, "height": 240, "scale": 1.5, "dark": true, "op": "zoom", "factor": 2, "x": 100, "y": 50])
        #expect(panels.session(id: "sql:7:3")?.viewport == before.zoomed(by: 2, around: GeoPoint(100, 50)))
        let thirdFile = try #require(shown["file"] as? String)
        let third = try #require(MapCoreTests.pngSize(thirdFile))
        #expect(third.width == 900 && third.height == 360)
        // Several steps of one gesture at once; a zoom without a point is around the middle.
        let moved = try #require(panels.session(id: "sql:7:3")).viewport
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "steps": [["op": "pan", "dx": -5, "dy": 3], ["op": "zoom", "factor": 0.5], ["op": "pan", "dx": 7, "dy": 0]]])
        #expect(panels.session(id: "sql:7:3")?.viewport == moved.panned(byX: -5, y: 3).zoomed(by: 0.5).panned(byX: 7, y: 0))

        // Resized while moved: the middle and the zoom stay. Fitted again: all of the square, and a new size is fitted too.
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 300, "height": 200, "op": "show"])
        #expect(shown["width"] as? Double == 300 && shown["fitted"] as? Bool == false)
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 600, "height": 240, "op": "fit"])
        #expect(panels.session(id: "sql:7:3")?.viewport == fit && shown["fitted"] as? Bool == true)
        shown = try await MapCoreTests.view(panels, events, ["id": "sql:7:3", "width": 900, "height": 600, "scale": 1, "op": "show"])
        #expect(panels.session(id: "sql:7:3")?.viewport == panels.session(id: "sql:7:3")?.fittedViewport(width: 900, height: 600))
        let last = try #require(shown["file"] as? String)
        #expect(MapCoreTests.pngSize(last)?.width == 900 && MapCoreTests.pngSize(last)?.height == 600)

        // Closed: its picture goes with it, and the window is told it is gone.
        panels.close(id: "sql:7:3")
        #expect(!FileManager.default.fileExists(atPath: last) && panels.openIds.isEmpty)
        #expect(panels.command("mapView", ["id": "sql:7:3", "op": "show"])?["gone"] as? Bool == true)
    }

    @Test func onlyTheNewestPictureOfAGestureIsKeptAndPanelsCloseByPrefix() async throws {
        let events = Events()
        let panels = MapCoreTests.panels(map: try MapCoreTests.smallMapFile(), events)
        let point = MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))
        for id in ["sql:1:0", "sql:1:1", "sql:2:0", "ask:9:0"] { panels.open(id: id, items: [point], crs: nil, title: id) }
        // Three commands in a row: the last one's picture arrives, and no file of an earlier one is left behind.
        var last = 0
        for i in 0..<3 { last = panels.command("mapView", ["id": "sql:1:0", "width": 400, "height": 300, "op": "pan", "dx": Double(i), "dy": 0])?["seq"] as? Int ?? 0 }
        #expect(last == 3)
        try await MapCoreTests.wait("the newest picture") { events.picture("sql:1:0", 3) != nil }
        let newest = try #require(events.picture("sql:1:0", 3)?["file"] as? String)
        let pictures = (try? FileManager.default.contentsOfDirectory(atPath: (newest as NSString).deletingLastPathComponent)) ?? []
        #expect(pictures.count == 1, "\(pictures)")
        // A picture under way when its panel closes is not announced, and not left on the disk.
        _ = panels.command("mapView", ["id": "sql:2:0", "width": 400, "height": 300, "op": "show"])
        panels.closeAll(prefix: "sql:")
        #expect(panels.openIds == ["ask:9:0"])
        try await Task.sleep(nanoseconds: 400_000_000)
        #expect(!events.all.contains { $0["id"] as? String == "sql:2:0" })
        // The same id again is a new panel: zoomed to its own geometries, its pictures counted from one.
        panels.open(id: "ask:9:0", items: [MapItem(geometry: try WKTReader.read("POINT (13.4 52.5)"))], crs: nil, title: "again")
        let shown = try await MapCoreTests.view(panels, events, ["id": "ask:9:0", "width": 400, "height": 300, "op": "show"])
        #expect(shown["seq"] as? Int == 1 && shown["title"] as? String == "again" && (shown["spoken"] as? String)?.contains("13.40° E") == true)
        // The window closes a panel of its own.
        #expect(panels.command("mapClose", ["id": "ask:9:0"])?["done"] as? Bool == true && panels.command("mapClose", ["id": "ask:9:0"])?["gone"] as? Bool == true)
        panels.closeAll(prefix: "")
        let folder = (try #require(shown["file"] as? String) as NSString).deletingLastPathComponent
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).isEmpty)
    }

    @Test func withoutTheMapFileOrWithOtherCoordinatesThereIsANote() async throws {
        let events = Events()
        let panels = MapCoreTests.panels(map: nil, events)
        #expect(!panels.hasMap)
        panels.open(id: "a", items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], crs: nil, title: "a")
        var shown = try await MapCoreTests.view(panels, events, ["id": "a", "width": 400, "height": 300, "op": "show"])
        #expect(shown["note"] as? String == "This build has no world map: shown on a grid of longitude and latitude." && MapCoreTests.pngSize(shown["file"] as? String ?? "")?.width == 400)
        panels.open(id: "b", items: [MapItem(geometry: try WKTReader.read("LINESTRING (121000 487000, 122000 488000)"))], crs: "EPSG:28992", title: "b")
        shown = try await MapCoreTests.view(panels, events, ["id": "b", "width": 400, "height": 300, "op": "zoom", "factor": 4])
        #expect(shown["note"] as? String == "The coordinate system (EPSG:28992) is not longitude and latitude: shown without a map." && shown["panUp"] == nil)
        #expect((panels.command("mapReadout", ["id": "b", "x": 200, "y": 150])?["text"] as? String)?.hasPrefix("x 121,") == true)
        panels.closeAll(prefix: "")
        // Where the file is looked for: the one that is named, else Map\world.duxmap beside the program.
        #expect(MapPanels.mapFile(environment: ["DUX_MAP": "C:\\elsewhere\\w.duxmap"], besideProgram: nil)?.path.hasSuffix("w.duxmap") == true)
        #expect(MapPanels.mapFile(environment: [:], besideProgram: MapCoreTests.folder) == nil)
        let beside = MapCoreTests.folder.appendingPathComponent("Map", isDirectory: true)
        try FileManager.default.createDirectory(at: beside, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: try MapCoreTests.smallMapFile(), to: beside.appendingPathComponent("world.duxmap"))
        #expect(MapPanels.mapFile(environment: [:], besideProgram: MapCoreTests.folder)?.lastPathComponent == "world.duxmap")
        #expect(MapPanels.mapFile(environment: ["DUX_MAP": ""], besideProgram: MapCoreTests.folder)?.lastPathComponent == "world.duxmap")
    }

    /// With the map file of the app (`DUX_MAP_FOR_TESTS` names it): what a picture costs, printed. The whole world in a
    /// row of the grid, in a window, and a city; the first of each with the tiles still to be read, then again.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: ProcessInfo.processInfo.environment["DUX_MAP_FOR_TESTS"] ?? ""), "DUX_MAP_FOR_TESTS names no map file"))
    func whatAPictureCosts() async throws {
        let events = Events()
        let panels = MapCoreTests.panels(map: URL(fileURLWithPath: ProcessInfo.processInfo.environment["DUX_MAP_FOR_TESTS"] ?? ""), events)
        panels.open(id: "world", items: [], crs: nil, title: "world")
        panels.open(id: "city", items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], crs: nil, title: "city")
        for (id, width, height, scale) in [("world", 1200, 240, 1.0), ("world", 1200, 240, 2.0), ("world", 900, 600, 1.0), ("world", 900, 600, 2.0), ("city", 900, 600, 1.0), ("city", 900, 600, 2.0)] {
            var times: [Double] = []
            for dark in [false, true, false] {
                let shown = try await MapCoreTests.view(panels, events, ["id": id, "width": width, "height": height, "scale": scale, "dark": dark, "op": "show"])
                times.append(shown["ms"] as? Double ?? -1)
                #expect(MapCoreTests.pngSize(shown["file"] as? String ?? "")?.width == Int(Double(width) * scale))
            }
            print("MAP PICTURE \(id) \(width)x\(height) at \(scale): first \(times[0]) ms, then \(times[1]) and \(times[2]) ms")
        }
        panels.closeAll(prefix: "")
        // The same in its parts: making the list (the shared code), and following it with GDI+ and writing the PNG.
        let builder = MapSceneBuilder(map: try WorldMap(contentsOf: URL(fileURLWithPath: ProcessInfo.processInfo.environment["DUX_MAP_FOR_TESTS"] ?? "")))
        let palette = MapPalette.standard(dark: false, shapes: ["#0996e1"])
        let file = MapCoreTests.folder.appendingPathComponent("cost.png")
        for (name, session) in [("world 1200x240", MapSession(items: [], hasMap: true, width: 1200, height: 240)), ("world 900x600", MapSession(items: [], hasMap: true, width: 900, height: 600)),
                                ("city 900x600", MapSession(items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], hasMap: true, width: 900, height: 600))] {
            _ = builder.scene(session, palette: palette, measure: MapPicture.measure)
            var began = Date()
            let scene = builder.scene(session, palette: palette, measure: MapPicture.measure)
            let listed = Date().timeIntervalSince(began) * 1000
            began = Date()
            #expect(MapPicture.png(scene, scale: 1, to: file))
            let drawn = Date().timeIntervalSince(began) * 1000
            print("MAP PARTS \(name): \(scene.tiles) tiles, \(scene.tilePoints) points, \(scene.ops.count) operations; the list \((listed * 10).rounded() / 10) ms, drawing and PNG \((drawn * 10).rounded() / 10) ms")
        }
    }
}
#endif
