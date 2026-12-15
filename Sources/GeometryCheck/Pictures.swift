// The pictures: a sheet of sketches as grid cells show them, and the set of the map panel.
import AppKit
import Foundation
import Geometry
import GeometryViews

@MainActor enum Pictures {
    static func wkb(of geometry: Geometry) -> Data { WKBWriter.write(geometry) }

    /// One row per value: its name, the cell as a grid shows it (a sketch of 40 x 18 points and
    /// the label), and the sketch at 200 x 120.
    static func sheet(_ cells: [(title: String, sample: GeometrySample, column: GeometryColumn)], dark: Bool) -> NSBitmapImageRep? {
        let rowHeight: CGFloat = 132, width: CGFloat = 760, scale: CGFloat = 2
        let height = CGFloat(cells.count) * rowHeight + 34
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        let theme = GeometryTheme.standard(dark: dark)
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: graphics.cgContext, flipped: true)
        defer { NSGraphicsContext.current = previous }
        let context = graphics.cgContext
        context.translateBy(x: 0, y: height * scale)
        context.scaleBy(x: scale, y: -scale)
        appearance.performAsCurrentDrawingAppearance {
            (dark ? NSColor(srgbRed: 0.118, green: 0.118, blue: 0.118, alpha: 1) : NSColor.white).setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            let small = NSFont.systemFont(ofSize: 10), mono = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
            func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ font: NSFont, _ color: NSColor) {
                NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color]).draw(at: NSPoint(x: x, y: y))
            }
            text("value", 12, 10, small, .secondaryLabelColor)
            text("in a cell: 40 × 18 and the label", 130, 10, small, .secondaryLabelColor)
            text("200 × 120", 540, 10, small, .secondaryLabelColor)
            for (i, cell) in cells.enumerated() {
                let y = 30 + CGFloat(i) * rowHeight
                NSColor.separatorColor.setFill()
                NSRect(x: 0, y: y - 0.5, width: width, height: 1).fill()
                text(cell.title, 12, y + 8, small, .secondaryLabelColor)
                // The cell: a row of a grid, 22 points high.
                let cellRect = NSRect(x: 130, y: y + 6, width: 380, height: 22)
                NSColor.separatorColor.setStroke()
                NSBezierPath(rect: cellRect.insetBy(dx: -0.5, dy: -0.5)).stroke()
                if let content = GeometryCellContent.make(cell.sample, column: cell.column, width: 40, height: 18) {
                    var x = cellRect.minX + 4
                    if let sketch = content.sketch {
                        GeometrySketchRenderer.draw(sketch, in: context, at: CGPoint(x: x, y: cellRect.minY + 2), color: theme.shape(0))
                        x += 46
                    }
                    text(content.label, x, cellRect.minY + 4, mono, content.sketch == nil ? .secondaryLabelColor : .labelColor)
                    if case .plane = content.placement { text("not longitude and latitude", 130, cellRect.maxY + 6, small, .tertiaryLabelColor) }
                } else {
                    text("NULL", cellRect.minX + 4, cellRect.minY + 4, mono, .tertiaryLabelColor)
                }
                let box = NSRect(x: 540, y: y + 6, width: 200, height: 120)
                NSColor.separatorColor.setStroke()
                NSBezierPath(rect: box.insetBy(dx: -0.5, dy: -0.5)).stroke()
                if let content = GeometryCellContent.make(cell.sample, column: cell.column, width: 200, height: 120), let sketch = content.sketch {
                    GeometrySketchRenderer.draw(sketch, in: context, at: box.origin, color: theme.shape(0), lineWidth: 1.5)
                    text("\(GeometryLabel.grouped(sketch.pointCount)) of \(GeometryLabel.grouped(content.geometry?.pointCount ?? 0)) points drawn", 130, y + 52, small, .tertiaryLabelColor)
                }
            }
        }
        return rep
    }

    struct Shot {
        var name: String
        var arguments: [String]
        var zoom: Double?
        var center: GeoPoint?
        var pointer: GeoPoint?
        var both = false
    }

    /// The set: every case the panel has to get right, and the map at three depths.
    static let shotList: [Shot] = [
        Shot(name: "point", arguments: ["--test", "point"], pointer: GeoPoint(380, 240), both: true),
        Shot(name: "country", arguments: ["--country", "Italy"], both: true),
        Shot(name: "antimeridian", arguments: ["--test", "antimeridian"], both: true),
        Shot(name: "several", arguments: ["--test", "point", "--test", "line", "--test", "hole", "--test", "collection"], both: true),
        Shot(name: "zoomed-in", arguments: ["--test", "line"], zoom: 9, center: GeoPoint(4.75, 52.1), pointer: GeoPoint(500, 190)),
        Shot(name: "projected", arguments: ["--test", "projected"], pointer: GeoPoint(420, 260), both: true),
        Shot(name: "metres-without-a-system", arguments: ["--test", "metres"]),
        Shot(name: "large", arguments: ["--test", "large"]),
        Shot(name: "points", arguments: ["--test", "points"]),
        Shot(name: "world", arguments: ["--country", "Brazil"], zoom: 0.12),
        Shot(name: "depth-country", arguments: ["--country", "Germany", "--wkt", "POINT(13.405 52.52)"]),
        Shot(name: "depth-province", arguments: ["--wkt", "POLYGON((4.75 52.30, 5.02 52.30, 5.02 52.43, 4.75 52.43, 4.75 52.30))"], zoom: 0.22, center: GeoPoint(4.9, 52.55), both: true),
        Shot(name: "depth-county", arguments: ["--wkt", "POLYGON((-97.84 30.20, -97.66 30.20, -97.66 30.34, -97.84 30.34, -97.84 30.20))"], zoom: 0.2, center: GeoPoint(-97.75, 30.3), both: true),
        Shot(name: "depth-city", arguments: ["--wkt", "LINESTRING(4.8952 52.3702, 4.9041 52.3676, 4.9123 52.3731)"], zoom: 0.8),
    ]

    static func shots(into folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var all = Loaded()
        for test in TestGeometry.all { await load(sql: test.sql, into: &all) }
        if let country = worldMap()?.country("Italy") {
            all.cells.append(("country", .bytes(wkb(of: country.geometry)), GeometryColumn(encoding: .wkb)))
        }
        all.cells.append(("damaged", .bytes(Data([1, 3, 0, 0, 0, 9, 9, 9, 9])), GeometryColumn(encoding: .wkb)))
        write(sheet(all.cells, dark: false), to: folder.appendingPathComponent("sheet-light.png").path)
        write(sheet(all.cells, dark: true), to: folder.appendingPathComponent("sheet-dark.png").path)
        for shot in shotList {
            var loaded = Loaded()
            var i = 0
            while i + 1 < shot.arguments.count {
                let value = shot.arguments[i + 1]
                switch shot.arguments[i] {
                case "--test": await load(sql: TestGeometry.sql(value), into: &loaded)
                case "--country":
                    guard let country = worldMap()?.country(value) else { fail("no country \(value) in the map file") }
                    loaded.items.append(MapPanelItem(geometry: country.geometry, title: country.name))
                default:
                    guard let geometry = try? WKTReader.read(value) else { fail("a shot's text does not read") }
                    loaded.items.append(MapPanelItem(geometry: geometry))
                }
                i += 2
            }
            for dark in shot.both ? [false, true] : [false] {
                let view = panel(loaded, width: 760, height: 480, zoom: shot.zoom, center: shot.center, pointer: shot.pointer)
                write(view.picture(dark: dark), to: folder.appendingPathComponent("map-\(shot.name)-\(dark ? "dark" : "light").png").path)
            }
        }
    }
}
