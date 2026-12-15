// The sketch of a geometry and its label, the arithmetic of the map view (projection,
// viewport, graticule, scale, read-out) and the map file: written small, read back, and the
// app's own file as it is in the repository.
import Foundation
import Testing
@testable import Geometry

func circle(_ n: Int, around c: GeoPoint = GeoPoint(12, 14), radius: Double = 8) -> Geometry {
    var points: [GeoPoint] = []
    for i in 0..<n {
        let a = 2 * Double.pi * Double(i) / Double(n)
        points.append(GeoPoint(c.x + radius * cos(a), c.y + radius * sin(a)))
    }
    points.append(points[0])
    return Geometry(kind: .polygon, polygons: [GeoPolygon(rings: [points])])
}

@Suite struct TheSketch {
    @Test func itFitsThePictureAndKeepsTheShape() {
        // Twice as wide as high, in a square picture: it fills the width and half the height.
        let g = Geometry(kind: .polygon, polygons: [GeoPolygon(rings: [[GeoPoint(0, 0), GeoPoint(20, 0), GeoPoint(20, 10), GeoPoint(0, 10), GeoPoint(0, 0)]])])
        let sketch = GeometrySketch.make(g, width: 100, height: 100)
        let ring = sketch.polygons[0][0]
        let xs = ring.map(\.x), ys = ring.map(\.y)
        #expect(abs(xs.min()! - 2.5) < 0.3 && abs(xs.max()! - 97.5) < 0.3)
        #expect(abs((ys.max()! - ys.min()!) - 47.5) < 0.6)
        #expect(abs((ys.max()! + ys.min()!) / 2 - 50) < 0.3)
        // North is up: the corner with the largest y is at the top.
        #expect(ring.first!.y > 50)
    }

    @Test func aPointIsADotALineIsALineAnAreaIsAnArea() {
        let point = GeometrySketch.make(Geometry(kind: .point, points: [GeoPoint(4.9, 52.37)]), width: 40, height: 18)
        #expect(point.dots == [GeoPoint(20, 9)] && point.lines.isEmpty && point.polygons.isEmpty)
        let line = GeometrySketch.make(Geometry(kind: .lineString, lines: [[GeoPoint(0, 0), GeoPoint(5, 5), GeoPoint(10, 0)]]), width: 40, height: 18)
        #expect(line.lines.count == 1 && line.polygons.isEmpty && line.dots.isEmpty)
        let area = GeometrySketch.make(circle(64), width: 40, height: 18)
        #expect(area.polygons.count == 1 && area.lines.isEmpty)
        // A line without height (all on one latitude) is still a line, in the middle.
        let flat = GeometrySketch.make(Geometry(kind: .lineString, lines: [[GeoPoint(0, 3), GeoPoint(10, 3)]]), width: 40, height: 18)
        #expect(flat.lines == [[GeoPoint(2.5, 9), GeoPoint(37.5, 9)]])
        #expect(GeometrySketch.make(Geometry(kind: .polygon), width: 40, height: 18).isEmpty)
    }

    @Test func aMillionPointsBecomeAFewHundred() {
        let g = circle(1_000_000)
        let small = GeometrySketch.make(g, width: 40, height: 18)
        let large = GeometrySketch.make(g, width: 200, height: 120)
        #expect(small.pointCount < 80 && small.pointCount >= 8)
        #expect(large.pointCount < 400 && large.pointCount > small.pointCount)
        for p in large.polygons[0][0] { #expect(p.x >= 0 && p.x <= 200 && p.y >= 0 && p.y <= 120) }
        // The reduced outline is still the circle: every point at the radius, to half a point.
        for p in large.polygons[0][0] {
            #expect(abs(hypot(p.x - 100, p.y - 60) - 57.5) < 0.6)
        }
    }

    @Test func manySmallPartsStayVisibleAndBounded() {
        // A thousand islands, each a hundredth of the extent: dots, not nothing.
        var polygons: [GeoPolygon] = []
        for i in 0..<1000 {
            let x = Double(i % 40), y = Double(i / 40)
            polygons.append(GeoPolygon(rings: [[GeoPoint(x, y), GeoPoint(x + 0.01, y), GeoPoint(x + 0.01, y + 0.01), GeoPoint(x, y)]]))
        }
        let sketch = GeometrySketch.make(Geometry(kind: .multiPolygon, polygons: polygons, partCount: 1000), width: 200, height: 120)
        #expect(sketch.polygons.isEmpty && sketch.dots.count > 100 && sketch.dots.count <= SketchOptions().maxDots)
        // A million points in one place are one dot.
        let heap = Geometry(kind: .multiPoint, points: Array(repeating: GeoPoint(1, 1), count: 100_000) + [GeoPoint(2, 2)], partCount: 100_001)
        #expect(GeometrySketch.make(heap, width: 40, height: 18).dots.count == 2)
    }

    @Test func acrossTheAntimeridianItIsOneShape() {
        let fiji = Geometry(kind: .multiPolygon, polygons: [
            GeoPolygon(rings: [[GeoPoint(177, -18), GeoPoint(180, -18), GeoPoint(180, -16), GeoPoint(177, -16), GeoPoint(177, -18)]]),
            GeoPolygon(rings: [[GeoPoint(-180, -18), GeoPoint(-178, -18), GeoPoint(-178, -16), GeoPoint(-180, -16), GeoPoint(-180, -18)]]),
        ], partCount: 2)
        let extent = fiji.extent(geographic: true)!
        #expect(extent.shiftsWest && extent.bounds == GeoBounds(minX: 177, minY: -18, maxX: 182, maxY: -16))
        #expect(fiji.extent(geographic: false)!.bounds.width == 360)
        let sketch = GeometrySketch.make(fiji, width: 200, height: 120, options: SketchOptions(geographic: true))
        // The two parts touch: the first ends where the second begins.
        let first = sketch.polygons[0][0].map(\.x).max()!, second = sketch.polygons[1][0].map(\.x).min()!
        #expect(abs(first - second) < 0.3)
        // Something that really spans the world is left alone.
        let wide = Geometry(kind: .lineString, lines: [[GeoPoint(-170, 0), GeoPoint(0, 10), GeoPoint(170, 0)]])
        #expect(wide.extent(geographic: true)!.shiftsWest == false)
    }

    @Test func degreesOfLongitudeAreNarrowerInTheNorth() {
        // A degree by a degree at 60° north is half as wide as high.
        let g = Geometry(kind: .polygon, polygons: [GeoPolygon(rings: [[GeoPoint(10, 59.5), GeoPoint(11, 59.5), GeoPoint(11, 60.5), GeoPoint(10, 60.5), GeoPoint(10, 59.5)]])])
        let ring = GeometrySketch.make(g, width: 100, height: 100, options: SketchOptions(geographic: true)).polygons[0][0]
        let width = ring.map(\.x).max()! - ring.map(\.x).min()!, height = ring.map(\.y).max()! - ring.map(\.y).min()!
        #expect(abs(width / height - 0.5) < 0.02)
    }
}

@Suite struct TheLabel {
    @Test func whatStandsBesideASketch() throws {
        #expect(GeometryLabel.short(try WKTReader.read("POINT (4.9 52.37)")) == "POINT 4.90, 52.37")
        #expect(GeometryLabel.short(circle(213)) == "POLYGON · 214 points")
        #expect(GeometryLabel.short(try WKTReader.read("MULTIPOLYGON (((0 0, 1 0, 1 1, 0 0)), ((5 5, 6 5, 6 6, 5 5)), ((8 8, 9 8, 9 9, 8 8)))")) == "MULTIPOLYGON · 3 parts")
        #expect(GeometryLabel.short(try WKTReader.read("LINESTRING (0 0, 1 1)")) == "LINESTRING · 2 points")
        #expect(GeometryLabel.short(try WKTReader.read("MULTIPOINT (1 1)")) == "MULTIPOINT · 1 part")
        #expect(GeometryLabel.short(circle(1_000_000)) == "POLYGON · 1,000,001 points")
        #expect(GeometryLabel.short(try WKTReader.read("POLYGON EMPTY")) == "POLYGON EMPTY")
        #expect(GeometryLabel.short(try WKTReader.read("POINT (121000 487000.4)")) == "POINT 121000, 487000")
        #expect(GeometryLabel.short(try WKTReader.read("POINT (-0.001 0)")) == "POINT 0.00, 0.00")
        #expect(GeometryLabel.failure(GeometryError.truncated) == "Cannot draw: the value ends too early")
    }

    @Test func whatVoiceOverSays() throws {
        #expect(GeometryLabel.spoken(try WKTReader.read("POINT (4.9 52.37)")) == "Point at 52.37° N, 4.90° E")
        #expect(GeometryLabel.spoken(try WKTReader.read("POLYGON ((0 0, 4 0, 4 4, 0 0), (1 1, 2 1, 2 2, 1 1))"))
                == "Polygon with 8 points, 1 hole, from 0.00° N, 0.00° E to 4.00° N, 4.00° E")
        #expect(GeometryLabel.spoken(try WKTReader.read("LINESTRING (100000 200000, 110000 210000)"), placement: .plane(note: ""))
                == "Line with 2 points, from 100000, 200000 to 110000, 210000")
    }
}

@Suite struct TheMapsArithmetic {
    @Test func theProjectionGoesThereAndBack() {
        for projection in [MapProjection.mercator, .equirectangular, .plane] {
            for p in [GeoPoint(4.9, 52.37), GeoPoint(-122.4, 37.8), GeoPoint(179.9, -45), GeoPoint(0, 0)] {
                let back = projection.inverse(projection.forward(p))
                #expect(abs(back.x - p.x) < 1e-9 && abs(back.y - p.y) < 1e-9)
            }
        }
        #expect(MapProjection.mercator.forward(GeoPoint(0, 0)) == GeoPoint(0.5, 0.5))
        // The world is a square between the limits, and the poles do not run away.
        #expect(abs(MapProjection.mercator.forward(GeoPoint(180, MapProjection.mercatorLimit)).y) < 1e-9)
        #expect(MapProjection.mercator.forward(GeoPoint(0, 90)).y.isFinite)
        // Mercator keeps shapes: a small square of ground is square at any latitude.
        let a = MapProjection.mercator.forward(GeoPoint(10, 60)), b = MapProjection.mercator.forward(GeoPoint(10.01, 60.005))
        #expect(abs((b.x - a.x) / (a.y - b.y) - 1) < 0.01)
    }

    @Test func zoomingKeepsWhatIsUnderThePointerAndPanningFollowsIt() {
        let v = MapViewport(projection: .mercator, width: 800, height: 500, centerU: 0.51, centerV: 0.33, scale: 20_000)
        let anchor = GeoPoint(600, 120)
        let under = v.coordinate(at: anchor)
        let zoomed = v.zoomed(by: 3, around: anchor)
        #expect(zoomed.scale == 60_000)
        let still = zoomed.coordinate(at: anchor)
        #expect(abs(still.x - under.x) < 1e-9 && abs(still.y - under.y) < 1e-9)
        let panned = v.panned(byX: 50, y: -20)
        let moved = panned.view(of: under)
        #expect(abs(moved.x - 650) < 1e-6 && abs(moved.y - 100) < 1e-6)
    }

    @Test func theWorldStaysInTheViewAndGoesRound() {
        var v = MapViewport(projection: .mercator, width: 800, height: 500, scale: 10)
        #expect(v.scale == 500)   // no smaller than the world in the view
        v = v.zoomed(by: 1e12)
        #expect(v.scale == MapViewport.maxWorldScale)
        v = MapViewport(projection: .mercator, width: 800, height: 500, scale: 2000).panned(byX: 0, y: 1e6)
        #expect(abs(v.toPlane(GeoPoint(0, 0)).y) < 1e-9)   // the top edge is the top of the world
        v = MapViewport(projection: .mercator, width: 800, height: 500, scale: 2000).panned(byX: 5000, y: 0)
        #expect(v.centerU >= 0 && v.centerU < 2)
        let c = v.coordinate(at: GeoPoint(400, 250))
        #expect(c.x >= -180 && c.x <= 180)
    }

    @Test func fittingShowsEverythingWithAMargin() {
        let extent = GeoExtent(bounds: GeoBounds(minX: 3.3, minY: 50.7, maxX: 7.2, maxY: 53.6))
        let v = MapViewport(projection: .mercator, width: 760, height: 480).fitted(to: extent)
        let a = v.view(of: GeoPoint(3.3, 53.6)), b = v.view(of: GeoPoint(7.2, 50.7))
        #expect(a.x >= 760 * 0.12 - 0.01 && b.x <= 760 * 0.88 + 0.01 && a.y >= 480 * 0.12 - 0.01 && b.y <= 480 * 0.88 + 0.01)
        #expect(abs((a.x + b.x) / 2 - 380) < 0.01 && abs((a.y + b.y) / 2 - 240) < 0.01)
        // One of the two directions is used to the margin.
        #expect(abs(a.y - 480 * 0.12) < 0.01 || abs(a.x - 760 * 0.12) < 0.01)
        // A point gets a neighbourhood, not the deepest zoom.
        let point = MapViewport(projection: .mercator, width: 760, height: 480).fitted(to: GeoExtent(bounds: GeoBounds(GeoPoint(4.9, 52.37))))
        #expect(point.scale < 1_000_000 && point.scale > 100_000)
        // Across the antimeridian the middle is beyond 180°.
        let fiji = MapViewport(projection: .mercator, width: 760, height: 480).fitted(to: GeoExtent(bounds: GeoBounds(minX: 177, minY: -18, maxX: 182, maxY: -16), shiftsWest: true))
        #expect(abs(fiji.coordinate(at: GeoPoint(380, 240)).x - 179.5) < 1e-6)
        // A plane: metres in, the same margin.
        let plane = MapViewport(projection: .plane, width: 760, height: 480).fitted(to: GeoExtent(bounds: GeoBounds(minX: 117_400, minY: 483_300, maxX: 127_200, maxY: 491_900)))
        let corner = plane.view(of: GeoPoint(117_400, 491_900))
        #expect(corner.x >= 91 && corner.y >= 57.5 && corner.y < 58)
    }

    @Test func theGraticuleHasRoundSteps() {
        #expect(Graticule.step(unitsPerPoint: 0.45, degrees: true) == 45)
        #expect(Graticule.step(unitsPerPoint: 0.1, degrees: true) == 10)
        #expect(Graticule.step(unitsPerPoint: 0.001, degrees: true) == 0.1)
        #expect(Graticule.step(unitsPerPoint: 13, degrees: false) == 1000)
        #expect(Graticule.step(unitsPerPoint: 0.03, degrees: false) == 2)
        let v = MapViewport(projection: .mercator, width: 760, height: 480).fitted(to: GeoExtent(bounds: GeoBounds(minX: 3.3, minY: 50.7, maxX: 7.2, maxY: 53.6)))
        let graticule = Graticule(viewport: v)
        #expect(graticule.step == 1)
        #expect(graticule.xs.contains(5) && graticule.ys.contains(52) && graticule.xs.count < 20)
        #expect(Graticule.label(5, step: 1, axis: .x, degrees: true) == "5°E")
        #expect(Graticule.label(-0.5, step: 0.5, axis: .y, degrees: true) == "0.5°S")
        #expect(Graticule.label(0, step: 10, axis: .x, degrees: true) == "0°")
        #expect(Graticule.label(190, step: 10, axis: .x, degrees: true) == "170°W")
        #expect(Graticule.label(120_000, step: 2000, axis: .x, degrees: false) == "120,000")
    }

    @Test func theScaleIsARoundLengthAndTheReadOutAsFineAsTheZoom() {
        let scale = MapScale(metresPerPoint: 137, maxPoints: 120)!
        #expect(scale.metres == 10_000 && scale.label == "10 km" && abs(scale.points - 72.99) < 0.01)
        #expect(MapScale(metresPerPoint: 0.31)!.label == "20 m")
        #expect(MapScale(metresPerPoint: 40_000)!.label == "2,000 km")
        #expect(MapScale(metresPerPoint: nil) == nil)
        // At the equator a world of 40,075 points is a kilometre to the point; at 60° north half that.
        let equator = MapViewport(projection: .mercator, width: 800, height: 500, scale: 40_075.016686)
        #expect(abs(equator.metresPerPoint! - 1000) < 1e-6)
        let north = MapViewport(projection: .mercator, width: 800, height: 500, centerV: MapProjection.mercator.forward(GeoPoint(0, 60)).y, scale: 40_075.016686)
        #expect(abs(north.metresPerPoint! - 500) < 1e-6)
        #expect(MapReadout.geographic(longitude: 4.8952, latitude: 52.3702, decimals: 4) == "52.3702° N, 4.8952° E")
        #expect(MapReadout.geographic(longitude: -70.5, latitude: -33.25, decimals: 2) == "33.25° S, 70.50° W")
        #expect(MapReadout.decimals(degreesPerPoint: 0.5) == 1 && MapReadout.decimals(degreesPerPoint: 0.0004) == 4)
        let plane = MapViewport(projection: .plane, width: 100, height: 100, centerU: 121_000, centerV: -487_000, scale: 0.05)
        #expect(MapReadout.text(at: GeoPoint(50, 50), in: plane) == "x 121,000   y 487,000")
    }
}

@Suite struct TheMapFile {
    static func smallSource() -> MapSource {
        var source = MapSource()
        // A country of 40 by 20 degrees with a lake in it, a border line across, a river.
        source.features.append(MapSourceFeature(layer: .land, rings: [[GeoPoint(-20, 10), GeoPoint(-20, 30), GeoPoint(20, 30), GeoPoint(20, 10), GeoPoint(-20, 10)]]))
        source.features.append(MapSourceFeature(layer: .lakes, minLevel: 1, rings: [[GeoPoint(1, 15), GeoPoint(1, 17), GeoPoint(4, 17), GeoPoint(4, 15), GeoPoint(1, 15)]]))
        source.features.append(MapSourceFeature(layer: .admin1, minLevel: 2, rings: [[GeoPoint(-20, 20), GeoPoint(20, 20)]]))
        source.features.append(MapSourceFeature(layer: .rivers, minLevel: 3, rings: [[GeoPoint(-10, 12), GeoPoint(-9, 13), GeoPoint(-8.5, 15)]]))
        source.labels = [MapLabel(kind: .country, level: 0, position: GeoPoint(0, 20), name: "Somewhere"), MapLabel(kind: .place, level: 3, position: GeoPoint(-9.5, 12.25), name: "Ville d'Été")]
        source.countries = [MapCountry(name: "Somewhere", code2: "SW", code3: "SWH", geometry: Geometry(kind: .multiPolygon, polygons: [GeoPolygon(rings: source.features[0].rings)]))]
        source.info = "made for a test"
        return source
    }

    @Test func whatIsWrittenIsReadBack() throws {
        var writer = MapFileWriter()
        writer.levels = [0, 2, 4]
        let (data, statistics) = writer.write(TheMapFile.smallSource())
        let map = try WorldMap(data: data)
        #expect(map.levels == [0, 2, 4] && map.extent == 4096 && map.info == "made for a test")
        #expect(statistics.totalBytes == data.count && statistics.tileCount == map.tileCount)
        #expect(map.labels == TheMapFile.smallSource().labels)
        let country = try #require(map.country("sw"))
        #expect(country.name == "Somewhere" && country.code3 == "SWH")
        #expect(country.geometry.bounds == GeoBounds(minX: -20, minY: 10, maxX: 20, maxY: 30))
        #expect(map.country("Elsewhere") == nil)

        // Level 0: two tiles of 180 degrees, the country in both; no lake's shore yet at level 0.
        let west = try #require(map.tile(MapTileID(level: 0, x: 0, y: 0)))
        #expect(west.layers[.land]?.count == 1 && west.layers[.lakes] == nil && west.layers[.admin1] == nil)
        // Clipped to the tile and its margin: nothing further east than the margin's edge
        // (to the grid of the level, a 4096th of 180 degrees).
        let margin = 180.0 * 64 / 4096
        for p in west.layers[.land]![0][0] { #expect(p.x >= -20.05 && p.x <= margin + 0.05 && p.y >= 9.95 && p.y <= 30.05) }
        // Level 4 (11.25°): the tile around the lake has land, the lake, and no river (that one is further west).
        let ids = map.tiles(level: 4, touching: GeoBounds(minX: 1.5, minY: 15.5, maxX: 3.5, maxY: 16.5))
        #expect(ids == [MapTileID(level: 4, x: 16, y: 6)])
        let tile = try #require(map.tile(ids[0]))
        #expect(tile.layers[.lakes]?[0].count == 1 && tile.layers[.rivers] == nil)
        let lake = tile.layers[.lakes]![0][0]
        #expect(lake.count == 4)
        for p in lake { #expect([1.0, 4.0].contains { abs($0 - p.x) < 0.003 } && [15.0, 17.0].contains { abs($0 - p.y) < 0.003 }) }
        // A tile in the middle of the country is all land: the square of the tile and its margin.
        let inland = try #require(map.tile(MapTileID(level: 4, x: 15, y: 5)))
        #expect(inland.layers[.land]?[0][0].count == 4)
        // Open sea has no tile.
        #expect(map.tile(MapTileID(level: 4, x: 0, y: 0)) == nil)
        #expect(map.tiles(level: 4, touching: GeoBounds(minX: -180, minY: -90, maxX: -100, maxY: -10)).isEmpty)
    }

    @Test func theLevelFollowsTheZoomAndNamesTheirDepth() throws {
        var writer = MapFileWriter()
        writer.levels = [1, 3, 5, 7]
        let map = try WorldMap(data: writer.write(TheMapFile.smallSource()).data)
        #expect(map.level(pointsPerDegree: 2) == 1)        // the world in a window
        #expect(map.level(pointsPerDegree: 40) == 3)       // tiles of 22.5° are 900 points
        #expect(map.level(pointsPerDegree: 200) == 5)
        #expect(map.level(pointsPerDegree: 1_000_000) == 7)   // deeper than the file: its finest
        #expect(WorldMap.depth(pointsPerDegree: 2) == 0)
        #expect(WorldMap.depth(pointsPerDegree: 3.6) == 1)
        #expect(WorldMap.depth(pointsPerDegree: 450) == 7)
    }

    @Test func clippingCutsWhereTheBoxIs() {
        let box = GeoBounds(minX: 0, minY: 0, maxX: 10, maxY: 10)
        let ring = Clipper.polygon([GeoPoint(-5, 2), GeoPoint(5, 2), GeoPoint(5, 8), GeoPoint(-5, 8)], to: box)
        #expect(ring.count == 4 && ring.allSatisfy { box.contains($0) } && ring.contains(GeoPoint(0, 2)) && ring.contains(GeoPoint(0, 8)))
        #expect(Clipper.polygon([GeoPoint(20, 20), GeoPoint(30, 20), GeoPoint(30, 30)], to: box).isEmpty)
        // A line that leaves and comes back is two pieces.
        let pieces = Clipper.line([GeoPoint(1, 5), GeoPoint(5, 15), GeoPoint(9, 5)], to: box)
        #expect(pieces.count == 2 && pieces[0].first == GeoPoint(1, 5) && pieces[0].last == GeoPoint(3, 10) && pieces[1].first == GeoPoint(7, 10) && pieces[1].last == GeoPoint(9, 5))
        #expect(Clipper.line([GeoPoint(-5, -5), GeoPoint(-1, 20)], to: box).isEmpty)
        #expect(Clipper.line([GeoPoint(-5, 5), GeoPoint(15, 5)], to: box) == [[GeoPoint(0, 5), GeoPoint(10, 5)]])
    }

    @Test func aDamagedFileIsRefusedOrReadsLessAndNeverTraps() throws {
        let data = MapFileWriter().write(TheMapFile.smallSource()).data
        #expect(throws: MapFileError.notAMap) { try WorldMap(data: Data("not a map at all, just text".utf8)) }
        #expect(throws: MapFileError.self) { try WorldMap(data: data.prefix(40)) }
        var state: UInt64 = 42
        func next() -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % 1_000_000)
        }
        for _ in 0..<400 {
            var broken = data
            for _ in 0..<(1 + next() % 6) { broken[8 + next() % (broken.count - 8)] = UInt8(next() % 256) }
            if next() % 4 == 0 { broken = broken.prefix(24 + next() % (broken.count - 24)) }
            guard let map = try? WorldMap(data: broken) else { continue }
            for level in map.levels {
                for id in map.tiles(level: level, touching: GeoBounds(minX: -180, minY: -90, maxX: 180, maxY: 90)) { _ = map.tile(id) }
            }
            _ = map.countries
        }
    }
}

let appsMapURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("build/map/world.duxmap")

/// The map file the app ships, when scripts/build-map-data.sh has made it (it is built from
/// downloaded data and so is not in the repository).
@Suite(.enabled(if: FileManager.default.fileExists(atPath: appsMapURL.path), "build/map/world.duxmap is not built"))
struct TheAppsMap {
    static let url = appsMapURL

    @Test func itOpensAndHasTheWorld() throws {
        let map = try WorldMap(contentsOf: TheAppsMap.url)
        #expect(map.levels == [1, 3, 5, 7])
        #expect(map.byteCount < 9_000_000, "the map is meant to stay a few megabytes")
        #expect(map.info.contains("Natural Earth"))
        #expect(map.countries.count == 258)
        let netherlands = try #require(map.country("NL"))
        #expect(netherlands.name == "Netherlands")
        #expect(netherlands.geometry.bounds!.contains(GeoPoint(4.9, 52.37)))
        #expect(map.labels.contains { $0.kind == .place && $0.name == "Amsterdam" && abs($0.position.x - 4.9) < 0.1 })
        #expect(map.labels.contains { $0.kind == .state && $0.name == "Noord-Holland" })
        #expect(map.labels.contains { $0.kind == .county && $0.name == "Travis" })
        #expect(map.labels.contains { $0.kind == .country && $0.name == "Fiji" })
    }

    @Test func everyTileDecodesAndStaysInsideItsSquare() throws {
        let map = try WorldMap(contentsOf: TheAppsMap.url)
        var tiles = 0, points = 0
        for level in map.levels {
            let margin = MapTileID.size(level: level) * Double(map.buffer + 1) / Double(map.extent)
            for id in map.tiles(level: level, touching: GeoBounds(minX: -180, minY: -90, maxX: 180, maxY: 90)) {
                let tile = try #require(map.tile(id))
                tiles += 1
                points += tile.pointCount
                let b = id.bounds
                var inside = true
                for features in tile.layers.values {
                    for rings in features {
                        for ring in rings {
                            for p in ring where p.x < b.minX - margin || p.x > b.maxX + margin || p.y < b.minY - margin || p.y > b.maxY + margin { inside = false }
                        }
                    }
                }
                #expect(inside, "tile \(id)")
            }
        }
        #expect(tiles == map.tileCount && points > 2_000_000)
        // Around Amsterdam, deep: land, a state border, and at county depth in Texas the counties.
        let amsterdam = try #require(map.tiles(level: 7, touching: GeoBounds(GeoPoint(4.9, 52.37))).first.flatMap { map.tile($0) })
        #expect(amsterdam.layers[.land] != nil && amsterdam.layers[.admin1] != nil)
        let austin = try #require(map.tiles(level: 7, touching: GeoBounds(GeoPoint(-97.75, 30.3))).first.flatMap { map.tile($0) })
        #expect(austin.layers[.admin2] != nil)
    }
}
