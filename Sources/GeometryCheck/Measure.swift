// What things cost: reading a value, its sketch for a cell, and a drawing of the map.
import AppKit
import Foundation
import Geometry
import GeometryViews

@MainActor enum Measure {
    static func median(_ rounds: Int = 9, _ body: () -> Void) -> Double {
        var times: [Double] = []
        for _ in 0..<rounds {
            let start = DispatchTime.now().uptimeNanoseconds
            body()
            times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
        }
        return times.sorted()[rounds / 2]
    }

    static func ring(_ n: Int) -> Geometry {
        var points: [GeoPoint] = []
        for i in 0..<n {
            let a = 2 * Double.pi * Double(i) / Double(n)
            let r = 8 + 1.4 * sin(9 * a) + 0.15 * sin(1700 * a)
            points.append(GeoPoint(12 + r * cos(a), 14 + r * sin(a)))
        }
        points.append(points[0])
        return Geometry(kind: .polygon, polygons: [GeoPolygon(rings: [points])])
    }

    static func format(_ ms: Double) -> String { ms < 1 ? String(format: "%.0f µs", ms * 1000) : String(format: "%.1f ms", ms) }

    static func run() async {
        print("per cell (median of 9; reading WKB, the sketch at 40 x 18 and at 200 x 120, the label, drawing 40 x 18 into a bitmap):")
        var cases: [(String, Geometry)] = [("POINT", Geometry(kind: .point, points: [GeoPoint(4.9, 52.37)]))]
        for n in [213, 10_000, 100_000, 1_000_000] { cases.append(("POLYGON of \(GeometryLabel.grouped(n + 1)) points", ring(n))) }
        if let country = worldMap()?.country("Canada") { cases.append(("Canada from the map file", country.geometry)) }
        let color = GeometryTheme.standard(dark: false).shape(0)
        for (name, geometry) in cases {
            let data = WKBWriter.write(geometry)
            let wkt = geometry.pointCount <= 100_001 ? "POLYGON((" + (geometry.polygons.first?.rings.first ?? []).map { "\($0.x) \($0.y)" }.joined(separator: ",") + "))" : ""
            var parsed = geometry
            let read = median { parsed = (try? WKBReader.read(data)) ?? geometry }
            var sketch = GeometrySketch(width: 40, height: 18)
            let small = median { sketch = GeometrySketch.make(parsed, width: 40, height: 18, options: SketchOptions(geographic: true)) }
            var largeSketch = sketch
            let large = median { largeSketch = GeometrySketch.make(parsed, width: 200, height: 120, options: SketchOptions(geographic: true)) }
            let label = median { _ = GeometryLabel.short(parsed) }
            let draw = median { _ = GeometrySketchRenderer.image(sketch, color: color) }
            var line = "  \(name) (\(data.count) bytes): read \(format(read)), sketch \(format(small)) (\(sketch.pointCount) points) / \(format(large)) (\(largeSketch.pointCount) points), label \(format(label)), draw \(format(draw))"
            if geometry.polygons.count == 1, !wkt.isEmpty, geometry.kind == .polygon {
                let text = median { _ = try? WKTReader.read(wkt) }
                line += "; as WKT (\(wkt.utf8.count) bytes) read \(format(text))"
            }
            print(line)
        }

        guard let map = worldMap() else {
            print("no map file: the map is not measured")
            return
        }
        print("the map, 760 x 480 points at 2x (first drawing of a place, then the median of 9 more):")
        func measureMap(_ name: String, items: [MapPanelItem], zoom: Double?, center: GeoPoint?) {
            let renderer = MapRenderer(map: map, theme: .standard(dark: false))
            renderer.setItems(items)
            var viewport = renderer.fittedViewport(width: 760, height: 480)
            if let center {
                let q = viewport.projection.forward(center)
                viewport.centerU = q.x
                viewport.centerV = q.y
            }
            if let zoom { viewport = viewport.zoomed(by: zoom) }
            guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1520, pixelsHigh: 960, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0), let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return }
            let context = graphics.cgContext
            context.translateBy(x: 0, y: 960)
            context.scaleBy(x: 2, y: -2)
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            let first = median(1) { renderer.draw(in: context, viewport: viewport) }
            let again = median { renderer.draw(in: context, viewport: viewport) }
            // A step of a drag: the same view moved by 40 points, tiles mostly known.
            var moved = viewport
            let pan = median {
                moved = moved.panned(byX: -40, y: 10)
                renderer.draw(in: context, viewport: moved)
            }
            NSGraphicsContext.current = nil
            renderer.showsLabels = false
            let bare = median { renderer.draw(in: context, viewport: viewport) }
            renderer.showsLabels = true
            print("  \(name): level \(renderer.drawnLevel), \(renderer.drawnTiles) tiles with \(GeometryLabel.grouped(renderer.drawnTilePoints)) points; first \(format(first)), again \(format(again)), panning \(format(pan)), without names \(format(bare))")
        }
        let amsterdam = MapPanelItem(geometry: Geometry(kind: .point, points: [GeoPoint(4.9041, 52.3676)]))
        measureMap("the world", items: [], zoom: nil, center: nil)
        measureMap("Europe", items: [amsterdam], zoom: 0.01, center: nil)
        measureMap("a country (France)", items: map.country("France").map { [MapPanelItem(geometry: $0.geometry)] } ?? [], zoom: nil, center: nil)
        measureMap("a province (around Amsterdam, 150 km)", items: [amsterdam], zoom: 0.25, center: nil)
        measureMap("a county (Travis County, 60 km)", items: [MapPanelItem(geometry: Geometry(kind: .point, points: [GeoPoint(-97.75, 30.3)]))], zoom: 0.6, center: nil)
        measureMap("a coast, deep (Norway, 30 km)", items: [MapPanelItem(geometry: Geometry(kind: .point, points: [GeoPoint(5.3, 60.4)]))], zoom: 1.2, center: nil)
        measureMap("a polygon of a million points", items: [MapPanelItem(geometry: ring(1_000_000))], zoom: nil, center: nil)
    }
}
