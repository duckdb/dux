// The map panels of the window of dux for Windows: a result's geometries on the world's outlines, as on the Mac.
// A panel here is what the Mac's view keeps (Geometry's `MapSession`: the geometries, the part of the map in
// view, fit, pan and zoom) and its picture: the window says how large it is and what the hands did, and gets a
// PNG to show (`MapPicture`, drawn from Geometry's `MapScene`). While a gesture runs the window moves the picture
// it has; it asks for the real one when the gesture has settled.
//
// From the window:
//   {"cmd":"mapView","id":…,"width":…,"height":…,"scale":…,"dark":bool,"op":"show"|"fit"|"pan"|"zoom",
//    "dx":…,"dy":…,"factor":…,"x":…,"y":…}      → {"seq":n}; the picture arrives as the event below.
//       Sizes and distances are in the view's units, "scale" is pixels to a unit. A zoom without x and y is
//       around the middle. Several steps of one gesture can be sent at once: "steps":[{"op":…,…},…].
//   {"cmd":"mapReadout","id":…,"x":…,"y":…}      → {"text":…}: the coordinate under a point, at once.
//   {"cmd":"mapClose","id":…}                    → {"done":true}: the panel is closed (a map window that was closed).
//   A panel that is not there (closed, or never opened) answers {"gone":true}.
// To the window:
//   {"event":"map","id":…,"seq":n,"file":"<png>","width":…,"height":…,"spoken":…,"position":…,"note":…,"title":…,
//    "fitted":bool,"zoomOut":…,"zoomIn":…,"panUp":…,"panDown":…,"ms":…}
//       "spoken" is the sentence for a screen reader, "position" where the view is; "note" is there when the
//       geometries are shown without a map. The last five say how far the next gesture can go from this picture
//       (factors of zoom, distances the map can be dragged down and up), so that the window's moved picture stops
//       where the real one will. A picture's file is removed when the panel's next one has been announced.
//
// The map file: the one `DUX_MAP` names, else Map\world.duxmap in the program's folder. Without it the geometries
// stand on a graticule with a line that says so.
#if os(Windows)
import Foundation
import Geometry
import VegaLite

/// What draws a panel's pictures, one after the other on the drawing queue, never on the window's thread: the
/// whole world is some ten thousand line pieces.
private final class MapDrawing: @unchecked Sendable {
    private let builder: MapSceneBuilder
    private let lock = NSLock()
    private var wanted = 0

    init(world: MapWorldPaths?) { builder = MapSceneBuilder(world: world) }

    /// The newest picture that was asked for: older ones that have not been begun are not drawn.
    func want(_ seq: Int) { lock.withLock { wanted = seq } }
    func isWanted(_ seq: Int) -> Bool { lock.withLock { wanted == seq } }

    /// Only on the drawing queue.
    func draw(_ session: MapSession, dark: Bool, scale: Double, to file: URL) -> Bool {
        let palette = MapPalette.standard(dark: dark, shapes: dark ? ChartTheme.duckdbDarkCategories : ChartTheme.duckdbLightCategories)
        return MapPicture.png(builder.scene(session, palette: palette, measure: MapPicture.measure), scale: scale, to: file)
    }
}

@MainActor
final class MapPanels {
    private final class Panel {
        var session: MapSession
        let drawing: MapDrawing
        var title: String
        var seq = 0
        var scale = 1.0
        var dark = false
        /// The pictures that were announced and not removed yet.
        var files: [URL] = []

        init(session: MapSession, drawing: MapDrawing, title: String) {
            self.session = session
            self.drawing = drawing
            self.title = title
        }
    }

    private let scratch: URL
    private let environment: [String: String]
    private let emit: ([String: Any]) -> Void
    private var panels: [String: Panel] = [:]
    private var pictureNumber = 0
    private let queue = DispatchQueue(label: "org.duckdb.dux.map", qos: .userInitiated)
    private var looked = false
    private var loaded: MapWorldPaths?

    /// `scratch` is where the pictures are written; `emit` takes the events for the window.
    init(scratch: URL, environment: [String: String] = ProcessInfo.processInfo.environment, emit: @escaping ([String: Any]) -> Void) {
        self.scratch = scratch
        self.environment = environment
        self.emit = emit
    }

    // MARK: the map file

    /// Where the app's map file is: `DUX_MAP`, else Map\world.duxmap beside the program.
    static func mapFile(environment: [String: String], besideProgram: URL? = Bundle.main.executableURL?.deletingLastPathComponent()) -> URL? {
        if let path = environment["DUX_MAP"], !path.isEmpty { return URL(fileURLWithPath: path) }
        guard let file = besideProgram?.appendingPathComponent("Map").appendingPathComponent("world.duxmap"), FileManager.default.fileExists(atPath: file.path) else { return nil }
        return file
    }

    /// The world's outlines, opened when the first panel is; `nil` when the file is missing or damaged.
    private var world: MapWorldPaths? {
        if !looked {
            looked = true
            if let file = MapPanels.mapFile(environment: environment), let map = try? WorldMap(contentsOf: file) { loaded = MapWorldPaths(map: map) }
        }
        return loaded
    }
    var hasMap: Bool { world != nil }

    // MARK: for the grid

    /// A panel for these geometries, zoomed to all of them. `crs` is the coordinate system of their column's type as
    /// DuckDB gives it (`nil` when it has none). A panel that had this id is replaced.
    func open(id: String, items: [MapItem], crs: String?, title: String) {
        close(id: id)
        let world = self.world
        panels[id] = Panel(session: MapSession(items: items, crs: crs, hasMap: world != nil), drawing: MapDrawing(world: world), title: title)
    }

    func close(id: String) {
        guard let panel = panels.removeValue(forKey: id) else { return }
        panel.drawing.want(-1)
        for file in panel.files { try? FileManager.default.removeItem(at: file) }
    }

    /// Closes every panel whose id begins so (a result that went: its rows' maps).
    func closeAll(prefix: String) {
        for id in panels.keys where id.hasPrefix(prefix) { close(id: id) }
    }

    var openIds: [String] { panels.keys.sorted() }
    func session(id: String) -> MapSession? { panels[id]?.session }

    // MARK: from the window

    func command(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        switch name {
        case "mapView":
            guard let id = command["id"] as? String, let panel = panels[id] else { return ["gone": true] }
            func number(_ key: String, in step: [String: Any]) -> Double? { (step[key] as? NSNumber)?.doubleValue }
            if let width = number("width", in: command), let height = number("height", in: command), width >= 1, height >= 1,
               width != panel.session.viewport.width || height != panel.session.viewport.height {
                panel.session = panel.session.resized(width: width, height: height)
            }
            if let scale = number("scale", in: command), scale > 0 { panel.scale = min(4, max(0.5, scale)) }
            if let dark = command["dark"] as? Bool { panel.dark = dark }
            for step in command["steps"] as? [[String: Any]] ?? [command] {
                switch step["op"] as? String ?? "show" {
                case "fit":
                    panel.session = panel.session.fitted()
                case "pan":
                    panel.session = panel.session.panned(byX: number("dx", in: step) ?? 0, y: number("dy", in: step) ?? 0)
                case "zoom":
                    let factor = number("factor", in: step) ?? 1
                    guard factor > 0, factor.isFinite else { break }
                    var anchor: GeoPoint?
                    if let x = number("x", in: step), let y = number("y", in: step) { anchor = GeoPoint(x, y) }
                    panel.session = panel.session.zoomed(by: factor, around: anchor)
                default:
                    break
                }
            }
            return ["seq": picture(of: panel, id: id)]
        case "mapReadout":
            guard let id = command["id"] as? String, let panel = panels[id] else { return ["gone": true] }
            let x = (command["x"] as? NSNumber)?.doubleValue ?? 0, y = (command["y"] as? NSNumber)?.doubleValue ?? 0
            return ["text": panel.session.readout(at: GeoPoint(x, y))]
        case "mapClose":
            // (A window of its own was closed: its panel goes with it.)
            guard let id = command["id"] as? String, panels[id] != nil else { return ["gone": true] }
            close(id: id)
            return ["done": true]
        default:
            return nil
        }
    }

    // MARK: the picture

    /// Has the panel drawn as it is now; the number the picture will come with.
    private func picture(of panel: Panel, id: String) -> Int {
        panel.seq += 1
        pictureNumber += 1
        let seq = panel.seq, session = panel.session, dark = panel.dark, scale = panel.scale, drawing = panel.drawing
        let file = scratch.appendingPathComponent("map-\(pictureNumber).png")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        drawing.want(seq)
        queue.async { [weak self] in
            // (A gesture that went on while this one waited: only the newest is drawn.)
            guard drawing.isWanted(seq) else { return }
            let began = Date()
            let drawn = drawing.draw(session, dark: dark, scale: scale, to: file)
            let ms = Date().timeIntervalSince(began) * 1000
            let owner = self
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let owner, owner.panels[id] === panel else {
                        try? FileManager.default.removeItem(at: file)
                        return
                    }
                    owner.announce(panel, id: id, seq: seq, session: session, file: drawn ? file : nil, ms: ms)
                }
            }
        }
        return seq
    }

    private func announce(_ panel: Panel, id: String, seq: Int, session: MapSession, file: URL?, ms: Double) {
        let viewport = session.viewport
        var event: [String: Any] = ["event": "map", "id": id, "seq": seq, "width": viewport.width, "height": viewport.height, "title": panel.title,
                                    "spoken": session.spokenDescription(), "position": session.spokenPosition(), "fitted": session.followsFit, "ms": (ms * 10).rounded() / 10]
        if let note = session.note { event["note"] = note }
        if let file { event["file"] = file.path } else { event["problem"] = "The map could not be drawn." }
        // How far a gesture can go from here: the zoom's limits, and how far the world can be dragged before its edge is at the view's.
        event["zoomOut"] = viewport.minScale / viewport.scale
        event["zoomIn"] = viewport.maxScale / viewport.scale
        if let worldHeight = viewport.projection.worldHeight {
            let half = viewport.height / 2 / viewport.scale
            event["panDown"] = max(0, (viewport.centerV - half) * viewport.scale)
            event["panUp"] = max(0, (worldHeight - half - viewport.centerV) * viewport.scale)
        }
        emit(event)
        // (The window has the new picture: the ones before it are not needed again.)
        for old in panel.files { try? FileManager.default.removeItem(at: old) }
        panel.files = file.map { [$0] } ?? []
    }
}
#endif
