// The portable list of drawing operations (`MapScene` in Geometry) against the Mac's own drawing: the same
// geometries at the same view, once drawn by `MapRenderer`, once from the list, compared pixel by pixel.
import AppKit
import Foundation
import Testing
import Geometry
import VegaLite
@testable import GeometryViews

/// A `MapScene` drawn with Core Graphics and AppKit's text, operation by operation: what a drawer on another
/// toolkit does with its own calls. Here it is the proof that the list says everything: the picture it gives
/// is the one `MapRenderer` draws.
@MainActor enum SceneDrawing {
    static func font(_ font: MapFont) -> NSFont { .systemFont(ofSize: font.size, weight: font.weight == .medium ? .medium : .regular) }
    static func color(_ c: MapColor) -> NSColor { NSColor(srgbRed: c.red, green: c.green, blue: c.blue, alpha: c.alpha) }
    static func measure(_ text: String, _ font: MapFont) -> MapSize {
        let size = NSAttributedString(string: text, attributes: [.font: SceneDrawing.font(font)]).size()
        return MapSize(width: size.width, height: size.height)
    }
    static func rect(_ r: MapRect) -> CGRect { CGRect(x: r.x, y: r.y, width: r.width, height: r.height) }

    static func draw(_ scene: MapScene, in context: CGContext) {
        context.saveGState()
        context.clip(to: CGRect(x: 0, y: 0, width: scene.width, height: scene.height))
        var clipped = false
        func stroke(_ stroke: MapStroke) {
            context.setStrokeColor(color(stroke.color).cgColor)
            context.setLineWidth(stroke.width)
            context.setLineJoin(stroke.round ? .round : .bevel)
            context.setLineCap(stroke.round ? .round : .butt)
        }
        for op in scene.ops {
            switch op {
            case .fill(let r, let c):
                context.setFillColor(color(c).cgColor)
                context.fill(rect(r))
            case .clip(let r):
                context.saveGState()
                context.clip(to: rect(r))
                clipped = true
            case .unclip:
                if clipped { context.restoreGState() }
                clipped = false
            case .path(let path, let fill, let evenOdd, let line):
                let made = CGMutablePath()
                for figure in path.figures {
                    made.addLines(between: path.points[figure.start..<figure.start + figure.count].map { CGPoint(x: $0.x, y: $0.y) })
                    if figure.closed { made.closeSubpath() }
                }
                if let fill {
                    context.addPath(made)
                    context.setFillColor(color(fill).cgColor)
                    context.fillPath(using: evenOdd ? .evenOdd : .winding)
                }
                if let line {
                    context.addPath(made)
                    stroke(line)
                    context.strokePath()
                }
            case .ellipse(let r, let fill, let line):
                if let fill {
                    context.setFillColor(color(fill).cgColor)
                    context.fillEllipse(in: rect(r))
                }
                if let line {
                    stroke(line)
                    context.strokeEllipse(in: rect(r))
                }
            case .box(let r, let radius, let fill):
                context.addPath(CGPath(roundedRect: rect(r), cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.setFillColor(color(fill).cgColor)
                context.fillPath()
            case .text(let text):
                let at = CGPoint(x: text.origin.x, y: text.origin.y)
                if let halo = text.halo {
                    NSAttributedString(string: text.string, attributes: [.font: font(text.font), .strokeColor: color(halo), .strokeWidth: text.haloWidth / text.font.size * 100, .foregroundColor: color(halo)]).draw(at: at)
                }
                NSAttributedString(string: text.string, attributes: [.font: font(text.font), .foregroundColor: color(text.color)]).draw(at: at)
            }
        }
        context.restoreGState()
    }

    /// A picture of `width` by `height` points, one pixel a point, drawn by `body` with y pointing down.
    static func picture(width: Int, height: Int, _ body: (CGContext) -> Void) -> NSBitmapImageRep? {
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: graphics.cgContext, flipped: true)
        let context = graphics.cgContext
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        body(context)
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// The share of pixels in which two pictures differ by more than a twentieth in a colour.
    static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, let p = a.bitmapData, let q = b.bitmapData else { return 1 }
        var off = 0
        for y in 0..<a.pixelsHigh {
            for x in 0..<a.pixelsWide {
                let i = y * a.bytesPerRow + x * 4, j = y * b.bytesPerRow + x * 4
                if abs(Int(p[i]) - Int(q[j])) > 12 || abs(Int(p[i + 1]) - Int(q[j + 1])) > 12 || abs(Int(p[i + 2]) - Int(q[j + 2])) > 12 { off += 1 }
            }
        }
        return Double(off) / Double(a.pixelsWide * a.pixelsHigh)
    }
}

@MainActor @Suite struct TheSceneIsWhatTheMacDraws {
    nonisolated static let appsMap = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("build/map/world.duxmap")

    /// The same geometries at the same view, once by `MapRenderer`, once from the scene's list: the share of pixels
    /// that differ. (Not always none: the renderer draws the world into a picture first and shows that, which
    /// rounds the edges of a line here and there otherwise. Three in a thousand were seen at most.)
    static func compare(map: WorldMap?, items: [MapItem], crs: String? = nil, width: Int, height: Int, dark: Bool, move: (MapSession) -> MapSession = { $0 }) throws -> Double {
        let theme = GeometryTheme.standard(dark: dark)
        let renderer = MapRenderer(map: map, theme: theme)
        renderer.setItems(items.map { MapPanelItem(geometry: $0.geometry, title: $0.title) }, crs: crs)
        let session = move(MapSession(items: items, crs: crs, hasMap: map != nil, width: Double(width), height: Double(height)))
        #expect(move(session.fitted()).viewport == session.viewport)
        if session.followsFit { #expect(session.viewport == renderer.fittedViewport(width: Double(width), height: Double(height))) }
        #expect(session.spokenDescription() == renderer.spokenDescription() && session.note == renderer.note)
        let mac = try #require(SceneDrawing.picture(width: width, height: height) { renderer.draw(in: $0, viewport: session.viewport) })
        let palette = MapPalette.standard(dark: dark, shapes: dark ? ChartTheme.duckdbDarkCategories : ChartTheme.duckdbLightCategories)
        let scene = MapSceneBuilder(map: map).scene(session, palette: palette, measure: SceneDrawing.measure)
        let listed = try #require(SceneDrawing.picture(width: width, height: height) { SceneDrawing.draw(scene, in: $0) })
        #expect(inked(mac) == width * height)
        return SceneDrawing.difference(mac, listed)
    }

    @Test func thePaletteIsTheTheme() {
        for dark in [false, true] {
            let theme = GeometryTheme.standard(dark: dark)
            let palette = MapPalette.standard(dark: dark, shapes: dark ? ChartTheme.duckdbDarkCategories : ChartTheme.duckdbLightCategories)
            func same(_ a: MapColor, _ b: NSColor) -> Bool { SceneDrawing.color(a) == b.usingColorSpace(.sRGB) }
            #expect(same(palette.water, theme.water) && same(palette.land, theme.land) && same(palette.border, theme.border) && same(palette.stateBorder, theme.stateBorder))
            #expect(same(palette.countyBorder, theme.countyBorder) && same(palette.river, theme.river) && same(palette.text, theme.text) && same(palette.secondaryText, theme.secondaryText))
            #expect(same(palette.halo, theme.halo) && same(palette.plane, theme.plane) && palette.shapes.count == theme.shapes.count)
            for i in palette.shapes.indices { #expect(same(palette.shape(i), theme.shape(i))) }
            #expect(palette.grid.alpha == 0.09 && palette.grid.red == (dark ? 1 : 0))
        }
    }

    @Test func aSmallMapWithEveryKindOfGeometry() throws {
        var source = MapSource()
        source.features.append(MapSourceFeature(layer: .land, rings: [[GeoPoint(-20, 10), GeoPoint(-20, 30), GeoPoint(20, 30), GeoPoint(20, 10), GeoPoint(-20, 10)]]))
        source.features.append(MapSourceFeature(layer: .lakes, minLevel: 1, rings: [[GeoPoint(1, 15), GeoPoint(1, 17), GeoPoint(4, 17), GeoPoint(4, 15), GeoPoint(1, 15)]]))
        source.features.append(MapSourceFeature(layer: .admin1, minLevel: 2, rings: [[GeoPoint(-20, 20), GeoPoint(20, 20)]]))
        source.features.append(MapSourceFeature(layer: .rivers, minLevel: 3, rings: [[GeoPoint(-10, 12), GeoPoint(-9, 13), GeoPoint(-8.5, 15)]]))
        source.labels = [MapLabel(kind: .country, level: 0, position: GeoPoint(0, 20), name: "Somewhere"), MapLabel(kind: .place, level: 3, position: GeoPoint(-9.5, 12.25), name: "Ville d'Été"),
                         MapLabel(kind: .state, level: 1, position: GeoPoint(8, 26), name: "North")]
        var writer = MapFileWriter()
        writer.levels = [0, 2, 4]
        let map = try WorldMap(data: writer.write(source).data)
        let items = [MapItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16), (-1 19, 1 19, 1 21, -1 21, -1 19))"), title: "a"),
                     MapItem(geometry: try WKTReader.read("LINESTRING (-12 11, -9 13, -6 12, 2 14)")), MapItem(geometry: try WKTReader.read("MULTIPOINT ((-10 25), (6 12))")),
                     MapItem(geometry: try WKTReader.read("POLYGON ((10 20, 10.001 20, 10.001 20.001, 10 20.001, 10 20))"))]
        for dark in [false, true] {
            #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: items, width: 400, height: 300, dark: dark) < 0.002, "fitted, dark \(dark)")
            #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: items, width: 640, height: 200, dark: dark) { $0.zoomed(by: 0.07) } < 0.002, "far out, dark \(dark)")
            #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: items, width: 400, height: 300, dark: dark) { $0.zoomed(by: 3.3, around: GeoPoint(60, 250)).panned(byX: 31, y: -17) } < 0.002, "deep, dark \(dark)")
        }
        // Without the map file, and on a plane.
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: nil, items: items, width: 400, height: 300, dark: false) < 0.002)
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: items, crs: "EPSG:28992", width: 400, height: 300, dark: true) < 0.002)
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: [], width: 400, height: 300, dark: false) < 0.002)
    }

    @Test(.enabled(if: FileManager.default.fileExists(atPath: TheSceneIsWhatTheMacDraws.appsMap.path), "build/map/world.duxmap is not built"))
    func theAppsMapFromTheWorldToAStreet() throws {
        let map = try WorldMap(contentsOf: TheSceneIsWhatTheMacDraws.appsMap)
        let amsterdam = [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"), title: "Amsterdam")]
        let fiji = [MapItem(geometry: try WKTReader.read("MULTIPOLYGON (((177 -18, 179.9 -18, 179.9 -16, 177 -16, 177 -18)), ((-179.9 -17, -178 -17, -178 -16, -179.9 -16, -179.9 -17)))"))]
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: [], width: 1200, height: 240, dark: false) < 0.005, "the world in a row")
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: [], width: 900, height: 600, dark: true) < 0.005, "the world in a window")
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: amsterdam, width: 900, height: 600, dark: false) < 0.005, "a city")
        for factor in [0.01, 0.1, 4, 60, 2000] {
            #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: amsterdam, width: 640, height: 420, dark: factor < 1) { $0.zoomed(by: factor, around: GeoPoint(200, 300)) } < 0.005, "zoomed by \(factor)")
        }
        #expect(try TheSceneIsWhatTheMacDraws.compare(map: map, items: fiji, width: 640, height: 420, dark: false) { $0.zoomed(by: 0.2) } < 0.005, "across the antimeridian")
    }
}
