// The map panel without a screen: the session (what is shown, where, and what the hands do to
// it), the palette, and the scene: the list of drawing operations a drawer follows.
import Foundation
import Testing
@testable import Geometry

/// A text is as wide as it has letters, six points each, and one and a quarter of its size high.
private func measure(_ text: String, _ font: MapFont) -> MapSize { MapSize(width: Double(text.count) * 6, height: (font.size * 1.25).rounded()) }

private let lightShapes = ["#0996e1", "#ef6303", "#7d66ff"]

private func smallMap() throws -> WorldMap {
    var writer = MapFileWriter()
    writer.levels = [0, 2, 4]
    return try WorldMap(data: writer.write(TheMapFile.smallSource()).data)
}

private func paths(_ scene: MapScene) -> [(path: MapPath, fill: MapColor?, evenOdd: Bool, stroke: MapStroke?)] {
    scene.ops.compactMap { if case .path(let path, let fill, let evenOdd, let stroke) = $0 { return (path, fill, evenOdd, stroke) } else { return nil } }
}

private func ellipses(_ scene: MapScene) -> [(rect: MapRect, fill: MapColor?, stroke: MapStroke?)] {
    scene.ops.compactMap { if case .ellipse(let rect, let fill, let stroke) = $0 { return (rect, fill, stroke) } else { return nil } }
}

@Suite struct TheMapPalette {
    @Test func theColoursAreTheMacsInBothAppearances() {
        let light = MapPalette.standard(dark: false, shapes: lightShapes)
        #expect(light.water.argb == 0xFFDDE8F0 && light.land.argb == 0xFFF8F7F3 && light.border.argb == 0xFFA3A199 && light.stateBorder.argb == 0xFFC9C6BD)
        #expect(light.countyBorder.argb == 0xFFDCD9D1 && light.river.argb == 0xFFB9D0E2 && light.text.argb == 0xFF2D2D2D && light.secondaryText.argb == 0xFF77756F)
        #expect(light.grid == MapColor(white: 0, alpha: 0.09) && light.halo == MapColor(hex: 0xf8f7f3, alpha: 0.85) && light.plane.argb == 0xFFFFFFFF && !light.isDark)
        let dark = MapPalette.standard(dark: true, shapes: ["#2eafff"])
        #expect(dark.water.argb == 0xFF161B21 && dark.land.argb == 0xFF2B2C2E && dark.border.argb == 0xFF6B6D70 && dark.stateBorder.argb == 0xFF4B4D50)
        #expect(dark.countyBorder.argb == 0xFF3D3F42 && dark.river.argb == 0xFF27384A && dark.text.argb == 0xFFE6E6E6 && dark.secondaryText.argb == 0xFF9A9DA1)
        #expect(dark.grid == MapColor(white: 1, alpha: 0.09) && dark.halo == MapColor(hex: 0x2b2c2e, alpha: 0.85) && dark.plane.argb == 0xFF1E1E1E && dark.isDark)
        // The geometries' colours are handed in and go round.
        #expect(light.shape(0).argb == 0xFF0996E1 && light.shape(1).argb == 0xFFEF6303 && light.shape(3) == light.shape(0) && light.shape(-1) == light.shape(2))
        #expect(light.shape(0).withAlpha(0.24).argb >> 24 == 61)
    }
}

@Suite struct TheMapSession {
    @Test func itFitsMovesZoomsAndKeepsTheFitWhenItIsResized() throws {
        let square = MapItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16))"), title: "g")
        var session = MapSession(items: [square], hasMap: true, width: 400, height: 300)
        #expect(session.placement == .world && session.projection == .mercator && session.note == nil && session.followsFit)
        let extent = try #require(session.extent)
        #expect(session.viewport == MapViewport(projection: .mercator, width: 400, height: 300).fitted(to: extent))
        let fit = session.viewport
        // Resized while it shows the fit: fitted to the new size.
        session = session.resized(width: 800, height: 300)
        #expect(session.followsFit && session.viewport == session.fittedViewport(width: 800, height: 300) && session.viewport.width == 800)
        session = session.resized(width: 400, height: 300)
        #expect(session.viewport == fit)
        // Panned: the map follows the pointer; it is no longer the fit, and a new size keeps the middle and the zoom.
        session = session.panned(byX: 50, y: -20)
        #expect(!session.followsFit && session.viewport == fit.panned(byX: 50, y: -20))
        let moved = session.viewport
        session = session.resized(width: 500, height: 200)
        #expect(session.viewport.scale == moved.scale && session.viewport.centerU == moved.centerU && session.viewport.width == 500)
        session = session.resized(width: 400, height: 300)
        // Zoomed around a point: what is under it stays under it.
        let anchor = GeoPoint(100, 80)
        let under = session.viewport.coordinate(at: anchor)
        session = session.zoomed(by: 2, around: anchor)
        let after = session.viewport.coordinate(at: anchor)
        #expect(session.viewport.scale == moved.scale * 2 && abs(after.x - under.x) < 1e-9 && abs(after.y - under.y) < 1e-9)
        // Back to the fit.
        session = session.fitted()
        #expect(session.followsFit && session.viewport == fit)
    }

    @Test func theZoomHasTheMacsLimits() throws {
        var session = MapSession(items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], hasMap: true, width: 400, height: 300)
        for _ in 0..<60 { session = session.zoomed(by: 2) }
        #expect(session.viewport.scale == MapViewport.maxWorldScale)
        for _ in 0..<60 { session = session.zoomed(by: 0.5) }
        #expect(session.viewport.scale == session.viewport.minScale && session.viewport.scale == 300)
        // Without a geometry: the whole world, and zooming out of it changes nothing, so it stays the fit.
        var empty = MapSession(items: [], hasMap: true, width: 400, height: 300)
        #expect(empty.viewport.scale == 300 && empty.followsFit)
        empty = empty.zoomed(by: 0.5)
        #expect(empty.followsFit)
    }

    @Test func theWordsAreTheMacs() throws {
        let point = MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"), title: "g")
        var session = MapSession(items: [point], hasMap: true, width: 400, height: 300)
        #expect(session.spokenDescription() == "g: Point at 52.37° N, 4.90° E, shown on a map of the world")
        #expect(session.readout(at: GeoPoint(200, 150)) == MapReadout.text(at: GeoPoint(200, 150), in: session.viewport))
        #expect(session.readout(at: GeoPoint(200, 150)).hasPrefix("52.37") && session.spokenPosition().hasPrefix("Centred on 52.37"))
        session = MapSession(items: [point, MapItem(geometry: try WKTReader.read("POINT (13.4 52.5)")), MapItem(geometry: try WKTReader.read("LINESTRING (4.9 52.37, 13.4 52.5)"))], hasMap: true)
        #expect(session.spokenDescription() == "3 geometries: 1 line, 2 points, from 52.37° N, 4.90° E to 52.50° N, 13.40° E, shown on a map of the world")
        #expect(MapSession(items: [], hasMap: true).spokenDescription() == "Map without a geometry")
        // Not longitude and latitude: a plane and the line that says why; so does a build without the map file.
        let far = MapSession(items: [MapItem(geometry: try WKTReader.read("POINT (121000 487000)"))], hasMap: true, width: 400, height: 300)
        #expect(far.projection == .plane && far.note == "The coordinates are not longitude and latitude (outside ±180 and ±90): shown without a map.")
        #expect(far.spokenDescription().hasSuffix("shown without a map.") && far.readout(at: GeoPoint(200, 150)).hasPrefix("x 121,0"))
        let named = MapSession(items: [point], crs: "EPSG:28992", hasMap: true)
        #expect(named.note == "The coordinate system (EPSG:28992) is not longitude and latitude: shown without a map.")
        let bare = MapSession(items: [point], hasMap: false, width: 400, height: 300)
        #expect(bare.note == MapSession.noMapNote && bare.projection == .mercator && MapSession(items: [], hasMap: false).note == nil)
        // Under a note the shapes are fitted into what is below it.
        let extent = try #require(bare.extent)
        #expect(bare.viewport == MapViewport(projection: .mercator, width: 400, height: 266).fitted(to: extent).resized(width: 400, height: 300).panned(byX: 0, y: 17))
    }
}

@Suite struct TheMapScene {
    @Test func theWorldIsDrawnInTheMacsOrder() throws {
        let builder = MapSceneBuilder(map: try smallMap())
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let square = MapItem(geometry: try WKTReader.read("POLYGON ((-4 16, 4 16, 4 24, -4 24, -4 16), (-1 19, 1 19, 1 21, -1 21, -1 19))"))
        let session = MapSession(items: [square], hasMap: true, width: 400, height: 300)
        let scene = builder.scene(session, palette: palette, measure: measure)
        #expect(scene.width == 400 && scene.height == 300 && scene.tiles > 0 && scene.tilePoints > 0)
        // The ground is water.
        #expect(scene.ops.first == .fill(MapRect(x: 0, y: 0, width: 400, height: 300), palette.water))
        // Every tile's piece is inside its own rectangle, never nested.
        var open = false, kinds: [String] = []
        for op in scene.ops {
            switch op {
            case .clip:
                #expect(!open)
                open = true
            case .unclip:
                #expect(open)
                open = false
            case .path(_, let fill, let evenOdd, let stroke):
                if open {
                    if fill == palette.land { kinds.append("land") }
                    else if fill == palette.water { kinds.append("lake") }
                    else if stroke?.color == palette.border { kinds.append("coast") }
                    else if stroke?.color == palette.stateBorder { kinds.append("state") }
                    else if stroke?.color == palette.river { kinds.append("river") }
                    #expect(stroke?.round != true && !evenOdd)
                }
            default: break
            }
        }
        #expect(!open)
        // Land first, then the lines on it, lakes over rivers, coasts and borders last.
        var order: [String] = []
        for kind in kinds where order.last != kind { order.append(kind) }
        #expect(order.first == "land" && order.last == "coast" && order == order.filter { ["land", "state", "river", "lake", "coast"].contains($0) })
        if let s = order.firstIndex(of: "state"), let l = order.firstIndex(of: "lake") { #expect(s < l) }
        let widths = Dictionary(paths(scene).compactMap { p in p.stroke.map { ($0.color, $0.width) } }, uniquingKeysWith: { a, _ in a })
        #expect(widths[palette.border] == 0.75 && widths[palette.grid] == 1)
        // The geometry: filled even-odd (its hole stays open) with the first colour thinned, outlined in it, round.
        let shape = try #require(paths(scene).first { $0.evenOdd })
        #expect(shape.fill == palette.shape(0).withAlpha(0.24) && shape.stroke == MapStroke(color: palette.shape(0), width: 1.75, round: true))
        #expect(shape.path.figures.count == 2 && shape.path.figures.allSatisfy { $0.closed })
        let box = try #require(shape.path.box)
        #expect(abs(box.midX - 200) < 1 && abs(box.midY - 150) < 1 && box.width > 200 && box.maxX < 400)
        let dark = builder.scene(session, palette: MapPalette.standard(dark: true, shapes: ["#2eafff"]), measure: measure)
        #expect(paths(dark).first { $0.evenOdd }?.fill?.alpha == 0.30)
        // After the world: the graticule, the shape, the names, the scale; and the scale bar is a round length.
        let texts = scene.texts
        #expect(texts.last?.string.hasSuffix(" km") == true && texts.last?.font == MapFont(size: 10) && texts.last?.halo == nil)
        #expect(texts.contains { $0.string.hasSuffix("°N") && $0.font == MapFont(size: 9) && $0.color == palette.secondaryText })
        guard case .box(let plate, let radius, let fill)? = scene.ops.dropLast(2).last else { Issue.record("the scale has no box"); return }
        #expect(radius == 5 && fill == palette.box && plate.minX == 6 && plate.maxY == 300 - 14 + 8)
        // The same view twice is the same list.
        #expect(builder.scene(session, palette: palette, measure: measure) == scene)
    }

    @Test func onlyWhatIsInSightIsInTheList() throws {
        let builder = MapSceneBuilder(map: try smallMap())
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        var session = MapSession(items: [], hasMap: true, width: 400, height: 300)
        let whole = builder.scene(session, palette: palette, measure: measure)
        #expect(whole.level == 0 && whole.tiles >= 1)
        // Deep inside the country, away from its edges and its lake: the land's tile is one piece that covers the view.
        session = session.moved(to: MapViewport(projection: .mercator, width: 400, height: 300).fitted(to: GeoExtent(bounds: GeoBounds(minX: 10, minY: 22, maxX: 11, maxY: 23))))
        let inside = builder.scene(session, palette: palette, measure: measure)
        #expect(inside.level == 4 && inside.tiles < 12 && inside.tilePoints < whole.tilePoints + 40)
        #expect(paths(inside).contains { $0.fill == palette.land } && !paths(inside).contains { $0.fill == palette.water })
        // Out at sea: water, a graticule and a scale, nothing else.
        session = session.moved(to: MapViewport(projection: .mercator, width: 400, height: 300).fitted(to: GeoExtent(bounds: GeoBounds(minX: -150, minY: -42, maxX: -149, maxY: -41))))
        let sea = builder.scene(session, palette: palette, measure: measure)
        #expect(sea.tiles == 0 && paths(sea).allSatisfy { $0.stroke?.color == palette.grid || $0.stroke?.color == palette.text })
        // The world goes round: seen across the antimeridian, the country is drawn where it is on either side.
        var wide = MapSession(items: [], hasMap: true, width: 900, height: 300)
        wide = wide.panned(byX: 440, y: 0)
        let round = builder.scene(wide, palette: palette, measure: measure)
        let lands = paths(round).filter { $0.fill == palette.land }.compactMap(\.path.box)
        #expect(lands.contains { $0.midX < 300 } && lands.contains { $0.midX > 600 })
    }

    @Test func farOutTheOutlinesAreReduced() throws {
        // A coast of many small steps: at the size it was made for all of them, far out a few.
        var source = MapSource()
        var ring: [GeoPoint] = []
        for i in 0...720 { ring.append(GeoPoint(-60 + Double(i) / 6, 40 + (i % 2 == 0 ? 0 : 0.02))) }
        ring += [GeoPoint(60, 10), GeoPoint(-60, 10), ring[0]]
        source.features.append(MapSourceFeature(layer: .land, rings: [ring]))
        var writer = MapFileWriter()
        writer.levels = [3]
        let builder = MapSceneBuilder(map: try WorldMap(data: writer.write(source).data))
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let near = builder.scene(MapSession(items: [], hasMap: true, width: 400, height: 300).zoomed(by: 40, around: GeoPoint(200, 110)), palette: palette, measure: measure)
        let far = builder.scene(MapSession(items: [], hasMap: true, width: 400, height: 300), palette: palette, measure: measure)
        #expect(near.level == 3 && far.level == 3)
        let nearPoints = paths(near).filter { $0.fill == palette.land }.reduce(0) { $0 + $1.path.points.count }
        let farPoints = paths(far).filter { $0.fill == palette.land }.reduce(0) { $0 + $1.path.points.count }
        #expect(nearPoints > 100 && farPoints > 8 && farPoints < 200, "near \(nearPoints), far \(farPoints)")
    }

    @Test func linesPointsAndWhatIsTooSmallToSee() throws {
        let builder = MapSceneBuilder(map: try smallMap())
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let items = [MapItem(geometry: try WKTReader.read("LINESTRING (-10 12, 0 20, 10 14)")), MapItem(geometry: try WKTReader.read("MULTIPOINT ((-5 15), (5 25))")),
                     MapItem(geometry: try WKTReader.read("POLYGON ((0 20, 0.001 20, 0.001 20.001, 0 20.001, 0 20))"))]
        let session = MapSession(items: items, hasMap: true, width: 400, height: 300)
        let scene = builder.scene(session, palette: palette, measure: measure)
        // The line in the first colour, two and a half points wide, round, not filled.
        let line = try #require(paths(scene).first { $0.stroke?.width == 2.5 })
        #expect(line.fill == nil && line.stroke == MapStroke(color: palette.shape(0), width: 2.5, round: true) && line.path.figures == [MapPath.Figure(start: 0, count: 3, closed: false)])
        // The points in the second: markers of nine points with a white edge.
        let markers = ellipses(scene).filter { $0.fill == palette.shape(1) }
        #expect(markers.count == 2 && markers.allSatisfy { $0.rect.width == 9 && $0.stroke == MapStroke(color: MapColor(white: 1), width: 1.5, round: true) })
        let at = session.viewport.view(of: GeoPoint(-5, 15))
        #expect(markers.contains { abs($0.rect.midX - at.x) < 0.01 && abs($0.rect.midY - at.y) < 0.01 })
        // The area of a hundred metres is a speck at this zoom and has a ring of eighteen points around it.
        let ring = try #require(ellipses(scene).first { $0.fill == nil && $0.stroke?.color == palette.shape(2) })
        #expect(ring.rect.width == 18 && ring.stroke?.width == 1.5)
        let middle = session.viewport.view(of: GeoPoint(0.0005, 20.0005))
        #expect(abs(ring.rect.midX - middle.x) < 1 && abs(ring.rect.midY - middle.y) < 1)
        // Many points get small markers.
        var many: [String] = []
        for i in 0..<300 { many.append("(\(Double(i % 20) - 10) \(Double(i / 20) + 12))") }
        let crowd = MapSession(items: [MapItem(geometry: try WKTReader.read("MULTIPOINT (" + many.joined(separator: ", ") + ")"))], hasMap: true, width: 400, height: 300)
        let small = ellipses(MapSceneBuilder(map: nil).scene(crowd, palette: palette, measure: measure))
        #expect(small.count == 300 && small.allSatisfy { $0.rect.width == 5 && $0.stroke?.width == 0.75 })
        // Zoomed within the same factor of two the outline is the one that was made, placed anew.
        let again = builder.scene(session.zoomed(by: 0.9), palette: palette, measure: measure)
        #expect(paths(again).first { $0.stroke?.width == 2.5 }?.path.figures.first?.count == 3)
    }

    @Test func namesByRankWithoutOverlapAndNotInTheCorners() throws {
        var source = TheMapFile.smallSource()
        source.labels += [MapLabel(kind: .country, level: 0, position: GeoPoint(1, 20.2), name: "Elsewhere"), MapLabel(kind: .state, level: 0, position: GeoPoint(0, 27), name: "North"),
                          MapLabel(kind: .county, level: 9, position: GeoPoint(0, 12), name: "Deep")]
        var writer = MapFileWriter()
        writer.levels = [0, 2, 4]
        let builder = MapSceneBuilder(map: try WorldMap(data: writer.write(source).data))
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let country = MapSession(items: [MapItem(geometry: try WKTReader.read("POLYGON ((-20 10, 20 10, 20 30, -20 30, -20 10))"))], hasMap: true, width: 400, height: 300)
        let scene = builder.scene(country, palette: palette, measure: measure)
        let names = scene.texts.filter { $0.halo != nil }
        // Of two countries in the same place the first by name stands; the state is written in capitals; what is for a deeper zoom is not there.
        #expect(names.map(\.string) == ["Elsewhere", "NORTH"])
        #expect(names[0].font == MapFont(size: 11, weight: .medium) && names[0].color == palette.text && names[0].halo == palette.halo && abs(names[0].haloWidth - 3.08) < 1e-9)
        #expect(names[1].font == MapFont(size: 10) && names[1].color == palette.secondaryText)
        // A country's name is centred on its place.
        let place = country.viewport.view(of: GeoPoint(1, 20.2))
        #expect(abs(names[0].origin.x + 27 - place.x) < 0.01 && abs(names[0].origin.y + 7 - place.y) < 0.01)
        // Deep in: the town with its dot, the name right of it; the countries' names are gone.
        var deep = MapSession(items: [], hasMap: true, width: 400, height: 300)
        deep = deep.moved(to: deep.viewport.fitted(to: GeoExtent(bounds: GeoBounds(minX: -10, minY: 12, maxX: -9, maxY: 12.5))))
        let town = builder.scene(deep, palette: palette, measure: measure)
        #expect(town.texts.filter { $0.halo != nil }.map(\.string) == ["Ville d'Été"])
        let dot = try #require(ellipses(town).first { $0.fill == palette.land })
        #expect(dot.rect.width == 4 && dot.stroke == MapStroke(color: palette.secondaryText, width: 1))
        #expect(town.texts.first { $0.halo != nil }?.origin.x == dot.rect.midX + 6)
        // A name that would stand under the buttons (top right) is left out.
        var corner = MapSession(items: [], hasMap: true, width: 400, height: 300)
        corner = corner.moved(to: country.viewport)
        let offset = country.viewport.view(of: GeoPoint(1, 20.2))
        corner = corner.panned(byX: 370 - offset.x, y: 12 - offset.y)
        #expect(!builder.scene(corner, palette: palette, measure: measure).texts.contains { $0.string == "Elsewhere" })
        // Without names when they are switched off.
        builder.showsLabels = false
        #expect(builder.scene(country, palette: palette, measure: measure).texts.allSatisfy { $0.halo == nil })
    }

    @Test func aPlaneOrABuildWithoutTheMapHasPlainGroundAndTheNote() throws {
        let palette = MapPalette.standard(dark: true, shapes: ["#2eafff"])
        let far = MapSession(items: [MapItem(geometry: try WKTReader.read("LINESTRING (121000 487000, 122000 488000)"))], hasMap: true, width: 400, height: 300)
        let plane = MapSceneBuilder(map: try smallMap()).scene(far, palette: palette, measure: measure)
        #expect(plane.ops.first == .fill(MapRect(x: 0, y: 0, width: 400, height: 300), palette.plane) && plane.tiles == 0)
        #expect(!plane.ops.contains { if case .clip = $0 { return true } else { return false } })
        // No scale where there is no ground; the note is the last thing, centred near the top on its box.
        let note = try #require(plane.texts.last)
        #expect(note.string == far.note && note.font == MapFont(size: 11) && note.origin.y == 20 && note.color == palette.text)
        #expect(!plane.texts.contains { $0.string.hasSuffix(" km") || $0.string.hasSuffix(" m") })
        guard case .box(let plate, _, let fill)? = plane.ops.dropLast().last else { Issue.record("the note has no box"); return }
        #expect(fill == MapColor(white: 0.12, alpha: 0.82) && plate.minX == note.origin.x - 8 && plate.width == Double(note.string.count) * 6 + 16)
        // The grid's labels are plain numbers.
        #expect(plane.texts.contains { $0.string.contains("121,") })
        // Longitude and latitude in a build without the map: the graticule in degrees, a scale, and the other note.
        let bare = MapSession(items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], hasMap: false, width: 400, height: 300)
        let grid = MapSceneBuilder(map: nil).scene(bare, palette: palette, measure: measure)
        #expect(grid.ops.first == .fill(MapRect(x: 0, y: 0, width: 400, height: 300), palette.plane) && grid.texts.last?.string == MapSession.noMapNote)
        #expect(grid.texts.contains { $0.string.hasSuffix("°E") } && grid.texts.contains { $0.string.hasSuffix(" km") })
        #expect(ellipses(grid).count == 1)
    }

    /// Shapes with a name, a size of their own and one colour (the rows of an answer on a map): the name stands
    /// beside its point or in the middle of its area, the names of the world leave it room, a dot has the radius
    /// it was given, and the read-out says the name of the shape under the pointer.
    @Test func shapesHaveANameASizeAndOneColour() throws {
        let builder = MapSceneBuilder(map: try smallMap())
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let items = [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"), label: "Amsterdam", radius: 12, colorIndex: 0),
                     MapItem(geometry: try WKTReader.read("POINT (9.19 45.46)"), label: "Milan", radius: 3, colorIndex: 0),
                     MapItem(geometry: try WKTReader.read("POLYGON ((6 46, 10 46, 10 48, 6 48, 6 46))"), label: "An area with a name that is far too long", colorIndex: 0),
                     MapItem(geometry: try WKTReader.read("POINT (7 50)"))]
        let session = MapSession(items: items, hasMap: true, width: 600, height: 400)
        let scene = builder.scene(session, palette: palette, measure: measure)
        // The dots: the radius that was given, the usual one without; one colour for the ones that share a place in the palette.
        let dots = ellipses(scene).filter { $0.fill != nil && $0.fill != palette.land }
        #expect(dots.map { $0.rect.width } == [24, 6, 9] && dots[0].fill == palette.shape(0) && dots[1].fill == palette.shape(0) && dots[2].fill == palette.shape(3))
        #expect(paths(scene).contains { $0.evenOdd && $0.stroke?.color == palette.shape(0) })
        // The names, in the font of the items' names: beside the point (clear of its dot), in the middle of the area, cut when long.
        let names = scene.texts.filter { $0.font == MapFont(size: 11, weight: .medium) && $0.color == palette.text }
        let amsterdam = try #require(names.first { $0.string == "Amsterdam" }), anchor = try #require(session.labelAnchor(of: 0))
        #expect(amsterdam.origin.x == anchor.x + 16 && amsterdam.halo == palette.halo)
        #expect(names.contains { $0.string == "Milan" } && names.contains { $0.string == "An area with a name that is…" })
        #expect(builder.itemNames(of: session, measure: measure).count == 3 && session.labelAnchor(of: 3) == nil)
        // No name of the world stands on a name of an item or on its dot.
        let taken = builder.itemNames(of: session, measure: measure).flatMap { [$0.rect, $0.mark] }
        for text in scene.texts where text.halo != nil && !names.contains(text) {
            let size = measure(text.string, text.font)
            #expect(!taken.contains { $0.intersects(MapRect(x: text.origin.x, y: text.origin.y, width: size.width, height: size.height)) }, "\(text.string)")
        }
        // Under the pointer: the name, then the place; away from every shape the place alone.
        #expect(session.readout(at: anchor) == "Amsterdam  ·  " + MapReadout.text(at: anchor, in: session.viewport))
        #expect(session.label(near: GeoPoint(anchor.x + 11, anchor.y)) == "Amsterdam" && session.label(near: GeoPoint(anchor.x + 13, anchor.y)) == nil)
        #expect(session.readout(at: GeoPoint(5, 5)) == MapReadout.text(at: GeoPoint(5, 5), in: session.viewport))
        // Many points without a size of their own are small dots.
        let many = MapSession(items: try (0..<201).map { MapItem(geometry: try WKTReader.read("POINT (\(Double($0) / 10) 50)")) }, hasMap: true, width: 600, height: 400)
        #expect(ellipses(builder.scene(many, palette: palette, measure: measure)).filter { $0.fill == palette.shape(0) }.allSatisfy { $0.rect.width == 5 })
    }

    @Test func acrossTheAntimeridianItIsOneShape() throws {
        let fiji = MapItem(geometry: try WKTReader.read("MULTIPOLYGON (((177 -18, 179.9 -18, 179.9 -16, 177 -16, 177 -18)), ((-179.9 -17, -178 -17, -178 -16, -179.9 -16, -179.9 -17)))"))
        let session = MapSession(items: [fiji], hasMap: true, width: 400, height: 300)
        let scene = MapSceneBuilder(map: try smallMap()).scene(session, palette: MapPalette.standard(dark: false, shapes: lightShapes), measure: measure)
        let shapes = paths(scene).filter { $0.evenOdd }.compactMap(\.path.box)
        // One copy of it lies whole in the view, both parts together.
        #expect(shapes.contains { $0.minX > 20 && $0.maxX < 380 && $0.width > 200 })
    }
}

/// With the map file the app ships: the whole world in a row of a grid (five times round, at that shape) stays some ten thousand points a copy.
@Suite(.enabled(if: FileManager.default.fileExists(atPath: appsMapURL.path), "build/map/world.duxmap is not built"))
struct TheAppsMapAsAScene {
    @Test func theWholeWorldAndACity() throws {
        let builder = MapSceneBuilder(map: try WorldMap(contentsOf: appsMapURL))
        let palette = MapPalette.standard(dark: false, shapes: lightShapes)
        let world = builder.scene(MapSession(items: [], hasMap: true, width: 1200, height: 240), palette: palette, measure: measure)
        #expect(world.level == 1 && world.tiles > 4 && world.tilePoints > 2_000 && world.tilePoints < 120_000, "\(world.tilePoints) points")
        let names = world.texts.filter { $0.halo != nil }.map(\.string)
        #expect(names.count > 3 && names.count <= 70, "\(names)")
        let city = MapSession(items: [MapItem(geometry: try WKTReader.read("POINT (4.9 52.37)"))], hasMap: true, width: 900, height: 600)
        let near = builder.scene(city, palette: palette, measure: measure)
        #expect(near.level == 7 && near.tiles > 0 && near.texts.contains { $0.string == "Amsterdam" })
    }
}
