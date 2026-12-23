// What is drawn: the sketch of a cell as pixels, and the map panel without a window (the
// colours of both appearances, the plane for what is not longitude and latitude, the words
// for VoiceOver, the gestures as far as they are arithmetic).
import AppKit
import Foundation
import Testing
import Geometry
@testable import GeometryViews

/// The colour of one pixel of a picture, as red, green, blue and alpha between 0 and 1.
@MainActor func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat) {
    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return (0, 0, 0, 0) }
    return (c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent)
}

@MainActor func inked(_ rep: NSBitmapImageRep) -> Int {
    var count = 0
    for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide where pixel(rep, x, y).a > 0.2 { count += 1 }
    }
    return count
}

@MainActor @Suite struct TheSketchAsPixels {
    @Test func anAreaIsFilledALineIsThinAPointIsADot() throws {
        let square = try WKTReader.read("POLYGON ((0 0, 10 0, 10 10, 0 10, 0 0), (3 3, 7 3, 7 7, 3 7, 3 3))")
        let area = try #require(GeometrySketchRenderer.image(GeometrySketch.make(square, width: 60, height: 60), color: .systemBlue, scale: 1))
        // Inside the ring a tint, in the hole nothing, on the outline the full colour.
        #expect(pixel(area, 10, 30).a > 0.1 && pixel(area, 10, 30).a < 0.6)
        #expect(pixel(area, 30, 30).a == 0)
        #expect(pixel(area, 30, 3).a > 0.5 || pixel(area, 30, 2).a > 0.5)
        #expect(pixel(area, 1, 1).a == 0)

        let line = try #require(GeometrySketchRenderer.image(GeometrySketch.make(try WKTReader.read("LINESTRING (0 0, 10 10)"), width: 60, height: 60), color: .systemBlue, scale: 1))
        #expect(pixel(line, 30, 30).a > 0.5 && pixel(line, 15, 15).a == 0)
        #expect(inked(line) < 400)

        let point = try #require(GeometrySketchRenderer.image(GeometrySketch.make(try WKTReader.read("POINT (4.9 52.37)"), width: 40, height: 18), color: .systemBlue, scale: 1))
        #expect(pixel(point, 20, 9).a > 0.9)
        #expect(inked(point) > 8 && inked(point) < 60)
    }

    @Test func aCellGetsASketchALabelAndWordsOrTheReasonWhyNot() throws {
        let column = try #require(GeometryColumn.detect(typeName: "GEOMETRY('OGC:CRS84')", samples: []))
        let value = GeometrySample.bytes(WKBWriter.write(try WKTReader.read("POLYGON ((4 52, 5 52, 5 53, 4 52))")))
        let content = try #require(GeometryCellContent.make(value, column: column, width: 40, height: 18))
        #expect(content.label == "POLYGON · 4 points" && content.sketch?.polygons.count == 1 && content.placement == .world)
        #expect(content.spoken.hasPrefix("Polygon with 4 points"))
        #expect(GeometryCellContent.make(.null, column: column, width: 40, height: 18) == nil)
        let broken = try #require(GeometryCellContent.make(.bytes(Data([1, 3, 0, 0, 0, 9])), column: column, width: 40, height: 18))
        #expect(broken.sketch == nil && broken.label == "Cannot draw: the value ends too early")
    }
}

@MainActor @Suite struct TheMapPanel {
    /// A map small enough to make in a test: one country and a name.
    static func smallMap() throws -> WorldMap {
        var source = MapSource()
        source.features.append(MapSourceFeature(layer: .land, rings: [[GeoPoint(-20, 10), GeoPoint(-20, 30), GeoPoint(20, 30), GeoPoint(20, 10), GeoPoint(-20, 10)]]))
        source.labels = [MapLabel(kind: .country, level: 0, position: GeoPoint(0, 20), name: "Somewhere")]
        var writer = MapFileWriter()
        writer.levels = [0, 2, 4]
        return try WorldMap(data: writer.write(source).data)
    }

    static func close(_ a: (r: CGFloat, g: CGFloat, b: CGFloat, a: CGFloat), _ color: NSColor) -> Bool {
        guard let c = color.usingColorSpace(.deviceRGB) else { return false }
        return abs(a.r - c.redComponent) < 0.04 && abs(a.g - c.greenComponent) < 0.04 && abs(a.b - c.blueComponent) < 0.04
    }

    @Test func landWaterAndTheGeometryInBothAppearances() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        view.renderer.showsLabels = false
        view.renderer.showsGraticule = false
        // A square inside the country; the view fits it with a margin, so land is around it.
        view.show([MapPanelItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16))"))])
        for dark in [false, true] {
            let rep = try #require(view.picture(dark: dark))
            let theme = GeometryTheme.standard(dark: dark)
            let scale = rep.pixelsWide / 400
            // Left of the square, at its height: land. In the middle: the shape's tint over land.
            #expect(TheMapPanel.close(pixel(rep, 20 * scale, 150 * scale), theme.land), "dark \(dark)")
            let middle = pixel(rep, 200 * scale, 150 * scale)
            #expect(!TheMapPanel.close(middle, theme.land) && !TheMapPanel.close(middle, theme.water))
        }
        // Far out, the sea is there too.
        view.setViewport(view.viewport.zoomed(by: 0.05))
        let rep = try #require(view.picture(dark: false))
        let scale = rep.pixelsWide / 400
        let sea = view.viewport.view(of: GeoPoint(-60, 20))
        #expect(TheMapPanel.close(pixel(rep, Int(sea.x) * scale, Int(sea.y) * scale), GeometryTheme.standard(dark: false).water))
        #expect(view.renderer.drawnTiles > 0)
    }

    @Test func whatIsNotLongitudeAndLatitudeGetsAPlaneAndANote() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        let metres = try WKTReader.read("POLYGON ((117400 485100, 127200 485100, 127200 491900, 117400 491900, 117400 485100))")
        view.show([MapPanelItem(geometry: metres)])
        #expect(view.renderer.projection == .plane)
        #expect(view.renderer.note == "The coordinates are not longitude and latitude (outside ±180 and ±90): shown without a map.")
        let rep = try #require(view.picture(dark: false))
        let scale = rep.pixelsWide / 400
        #expect(TheMapPanel.close(pixel(rep, 6 * scale, 200 * scale), GeometryTheme.standard(dark: false).plane))
        #expect(view.renderer.drawnTiles == 0)

        // Numbers that could be degrees, with a system that says they are not.
        view.show([MapPanelItem(geometry: try WKTReader.read("POINT (10 20)"))], crs: "EPSG:28992")
        #expect(view.renderer.note == "The coordinate system (EPSG:28992) is not longitude and latitude: shown without a map.")
        // And with one that says they are, or none.
        view.show([MapPanelItem(geometry: try WKTReader.read("POINT (10 20)"))], crs: "OGC:CRS84")
        #expect(view.renderer.projection == .mercator && view.renderer.note == nil)
    }

    @Test func pointsHaveTheirNamesBesideThemTheirOwnSizeAndOneColour() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        view.renderer.showsLabels = false
        view.renderer.showsGraticule = false
        let places = [("West", -10.0, 20.0, 4.0), ("East", 10.0, 20.0, 12.0)]
        view.show(places.map { MapPanelItem(geometry: Geometry(kind: .point, points: [GeoPoint($0.1, $0.2)]), label: $0.0, radius: $0.3, colorIndex: 0) })
        let rep = try #require(view.picture(dark: false))
        let scale = rep.pixelsWide / 400
        let theme = GeometryTheme.standard(dark: false)
        #expect(view.renderer.drawnItemLabels == 2)
        // Both dots in the first colour (by its place the second would have the second colour); the larger one is larger.
        let west = view.viewport.view(of: GeoPoint(-10, 20)), east = view.viewport.view(of: GeoPoint(10, 20))
        #expect(TheMapPanel.close(pixel(rep, Int(west.x) * scale, Int(west.y) * scale), theme.shape(0)))
        #expect(TheMapPanel.close(pixel(rep, Int(east.x) * scale, Int(east.y) * scale), theme.shape(0)))
        #expect(TheMapPanel.close(pixel(rep, Int(east.x + 8) * scale, Int(east.y) * scale), theme.shape(0)))
        #expect(!TheMapPanel.close(pixel(rep, Int(west.x + 8) * scale, Int(west.y) * scale), theme.shape(0)))
        // To the right of the western dot its name is written: something there is neither land nor the dot.
        var written = 0
        for x in Int(west.x + 9)..<Int(west.x + 34) {
            for y in Int(west.y - 5)..<Int(west.y + 5) where !TheMapPanel.close(pixel(rep, x * scale, y * scale), theme.land) { written += 1 }
        }
        #expect(written > 10)
        // Under the pointer: the name of the point it is on, then where that is; away from every point, only where.
        #expect(view.renderer.label(near: east, in: view.viewport) == "East" && view.renderer.label(near: GeoPoint(200, 40), in: view.viewport) == nil)
        view.readOut(at: west)
        #expect(view.readOutText?.hasPrefix("West  ·  ") == true)
        view.readOut(at: GeoPoint(200, 40))
        #expect(view.readOutText?.contains("West") == false)
        // An item without these is drawn as it always was: by its place, the usual size, no name.
        view.show([MapPanelItem(geometry: Geometry(kind: .point, points: [GeoPoint(0, 20)]))])
        _ = view.picture(dark: false)
        #expect(view.renderer.drawnItemLabels == 0)
    }

    @Test func theViewFitsZoomsAndMoves() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        view.show([MapPanelItem(geometry: try WKTReader.read("LINESTRING (4 52, 6 53)"))])
        let fitted = view.viewport
        let a = fitted.view(of: GeoPoint(4, 52)), b = fitted.view(of: GeoPoint(6, 53))
        #expect(a.x >= 47.9 && b.x <= 352.1 && b.y >= 35.9 && a.y <= 264.1)
        view.zoomIn(nil)
        #expect(view.viewport.scale == fitted.scale * 2)
        view.zoomOut(nil)
        view.zoomOut(nil)
        #expect(view.viewport.scale == fitted.scale / 2)
        view.zoomToFit(nil)
        #expect(view.viewport == fitted)
        // A view that shows the fit keeps showing it when it is resized; one that was moved keeps its place.
        view.setFrameSize(NSSize(width: 800, height: 600))
        #expect(abs(view.viewport.scale - fitted.scale * 2) < 1e-6)
        view.setViewport(view.viewport.panned(byX: 100, y: 0))
        let moved = view.viewport
        view.setFrameSize(NSSize(width: 400, height: 300))
        #expect(view.viewport.scale == moved.scale && view.viewport.centerU == moved.centerU)
        #expect(view.picture(dark: true) != nil)
    }

    @Test func whileItIsMovedTheWorldIsItsLastPictureAndDrawnAnewWhenTheGestureEnds() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        view.renderer.showsLabels = false
        view.renderer.showsGraticule = false
        // (A line from corner to corner around the country: land in the middle of the view, water around it.)
        view.show([MapPanelItem(geometry: try WKTReader.read("LINESTRING (-40 -5, -40 45, 40 45, 40 -5)"))])
        _ = try #require(view.picture(dark: false))
        #expect(view.renderer.worldDrawings == 1 && !view.isMoving)
        // The same view drawn again (a row that scrolled back in): nothing of the world is drawn anew.
        _ = view.picture(dark: false)
        #expect(view.renderer.worldDrawings == 1)
        // Steps of a gesture: the picture, moved; land is still where the land now is.
        let theme = GeometryTheme.standard(dark: false)
        for _ in 0..<5 {
            view.gestureStepForChecks(panX: 12, zoom: 1.02)
            let rep = try #require(view.picture(dark: false))
            let scale = Double(rep.pixelsWide) / 400
            let land = view.viewport.view(of: GeoPoint(-15, 20)), water = view.viewport.view(of: GeoPoint(-15, 38))
            #expect(TheMapPanel.close(pixel(rep, Int(land.x * scale), Int(land.y * scale)), theme.land))
            #expect(TheMapPanel.close(pixel(rep, Int(water.x * scale), Int(water.y * scale)), theme.water))
        }
        #expect(view.isMoving && view.renderer.worldDrawings == 1)
        // The gesture is over: one full drawing, of the view as it now is.
        view.settleNow()
        _ = view.picture(dark: false)
        #expect(!view.isMoving && view.renderer.worldDrawings == 2)
        // Out of its window the view lets its picture go.
        view.renderer.forgetPicture()
        _ = view.picture(dark: false)
        #expect(view.renderer.worldDrawings == 3)
    }

    @Test func withoutTheMapFileTheShapeIsOnAGridWithALineThatSaysSo() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: nil)
        #expect(view.renderer.note == nil)
        view.show([MapPanelItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16))"))])
        #expect(view.renderer.note == MapRenderer.noMapNote && view.renderer.placement.isWorld)
        // The shape is fitted into what is under the note.
        #expect(view.viewport.view(of: GeoPoint(0, 24)).y >= 34 + 20 && view.viewport.view(of: GeoPoint(0, 16)).y <= 300 - 20)
        let rep = try #require(view.picture(dark: false))
        let scale = rep.pixelsWide / 400
        // No land and no water: the ground of a plane, and the shape on it.
        #expect(TheMapPanel.close(pixel(rep, 6 * scale, 200 * scale), GeometryTheme.standard(dark: false).plane))
        #expect(!TheMapPanel.close(pixel(rep, 200 * scale, 150 * scale), GeometryTheme.standard(dark: false).plane))
        #expect(view.renderer.worldDrawings == 0)
    }

    @Test func aMapInsideSomethingThatScrollsHasAButtonForAWindowAndStandsBackFromTheEdge() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: nil)
        func buttons() -> [NSView] { view.subviews.compactMap { $0 as? NSStackView }.first?.arrangedSubviews.filter { !$0.isHidden } ?? [] }
        #expect(buttons().map { $0.accessibilityLabel() } == ["Zoom Out", "Zoom In", "Zoom to Fit"] && view.scrollPans)
        var opened = 0
        view.onOpenLarge = { opened += 1 }
        #expect(buttons().map { $0.accessibilityLabel() } == ["Zoom Out", "Zoom In", "Zoom to Fit", "Open in a Window"])
        #expect(buttons().last?.accessibilityPerformPress() == true && opened == 1)
        view.trailingInset = 22
        view.layoutSubtreeIfNeeded()
        #expect(buttons().last.map { view.bounds.maxX - $0.convert($0.bounds, to: view).maxX } == 22)
        // What was moved by hand is kept for another view of the same geometries; the fit is not.
        view.show([MapPanelItem(geometry: try WKTReader.read("LINESTRING (4 52, 6 53)"))])
        #expect(view.movedViewport == nil)
        var changes = 0
        view.onViewportChange = { changes += 1 }
        view.zoomIn(nil)
        let kept = try #require(view.movedViewport)
        let other = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: nil)
        other.show([MapPanelItem(geometry: try WKTReader.read("LINESTRING (4 52, 6 53)"))])
        other.restore(kept)
        #expect(other.viewport == view.viewport && changes == 1)
    }

    @Test func whatVoiceOverHears() throws {
        let view = MapPanelView(frame: NSRect(x: 0, y: 0, width: 400, height: 300), map: try TheMapPanel.smallMap())
        #expect(view.accessibilityRole() == .image)
        #expect(view.accessibilityLabel() == "Map without a geometry")
        view.show([MapPanelItem(geometry: try WKTReader.read("POINT (4.9 52.37)"), title: "g")])
        #expect(view.accessibilityLabel() == "g: Point at 52.37° N, 4.90° E, shown on a map of the world")
        let value = try #require(view.accessibilityValue() as? String)
        #expect(value.hasPrefix("Centred on 52.37") && value.contains(" km is "))
        view.show([MapPanelItem(geometry: try WKTReader.read("POINT (4.9 52.37)")), MapPanelItem(geometry: try WKTReader.read("POINT (13.4 52.5)")),
                   MapPanelItem(geometry: try WKTReader.read("LINESTRING (4.9 52.37, 13.4 52.5)"))])
        #expect(view.accessibilityLabel() == "3 geometries: 1 line, 2 points, from 52.37° N, 4.90° E to 52.50° N, 13.40° E, shown on a map of the world")
        #expect(view.accessibilityCustomActions()?.map(\.name) == ["Zoom In", "Zoom Out", "Zoom to Fit"])
        view.show([MapPanelItem(geometry: try WKTReader.read("POINT (121000 487000)"))])
        #expect(view.accessibilityLabel()?.hasSuffix("shown without a map.") == true)
    }

    @Test func theColoursAreThoseOfTheCharts() {
        let light = GeometryTheme.standard(dark: false), dark = GeometryTheme.standard(dark: true)
        #expect(!light.isDark && dark.isDark && light.shapes.count >= 6 && light.shapes.count == dark.shapes.count)
        #expect(light.shape(0) != dark.shape(0) && light.shape(light.shapes.count) == light.shape(0) && light.shape(-1) == light.shape(light.shapes.count - 1))
        #expect(light.land != light.water && dark.land != dark.water)
    }

    @Test func theMapFileIsFoundWhereItIsSaidToBe() {
        #expect(WorldMapFile.url(environment: ["DUCKDB_APP_MAP_FILE": "/somewhere/else.duxmap"])?.path == "/somewhere/else.duxmap")
    }
}
