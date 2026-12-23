// The map panel's picture as a list of drawing operations: everything that is decided about
// it, so that a drawer on any toolkit only fills, strokes and writes what the list says, in
// the order it says it. Coordinates are the view's: points, the origin at the top left, y
// pointing down. The list is for one size, one part of the map and one palette.
//
// What is in it, in order: the ground; the world's outlines from the app's map file (land
// filled, counties, states, rivers, lakes, coasts and borders, each tile inside its own
// rectangle so that neighbours leave no seam); the graticule with its labels; the geometries;
// the names; the scale bar; the note that says why there is no map. The rules are the ones
// the Mac's panel draws by (`MapRenderer` in GeometryViews): the level of the map file that
// suits the zoom, outlines reduced when the view is further out than the coarsest level was
// made for, only what is in sight, a geometry simplified for the zoom in steps of a factor
// of two, names by rank without overlap and not under the panel's corners.
//
// The only thing a drawer is asked for is how large a text is in its fonts (`measure`).
import Foundation

public struct MapRect: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }

    public func insetBy(dx: Double, dy: Double) -> MapRect { MapRect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy) }

    public func intersects(_ other: MapRect) -> Bool {
        minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
    }

    public func union(_ other: MapRect) -> MapRect {
        let x0 = min(minX, other.minX), y0 = min(minY, other.minY)
        return MapRect(x: x0, y: y0, width: max(maxX, other.maxX) - x0, height: max(maxY, other.maxY) - y0)
    }
}

public struct MapSize: Equatable, Hashable, Sendable {
    public var width: Double
    public var height: Double
    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }
}

/// The system's font for text on the map: a size in points and one of two weights.
public struct MapFont: Equatable, Hashable, Sendable {
    public enum Weight: Sendable { case regular, medium }
    public var size: Double
    public var weight: Weight
    public init(size: Double, weight: Weight = .regular) {
        self.size = size
        self.weight = weight
    }
}

public struct MapStroke: Equatable, Sendable {
    public var color: MapColor
    public var width: Double
    /// Round joins and ends (the geometries); else bevelled joins and flat ends (the world's many short pieces).
    public var round: Bool
    public init(color: MapColor, width: Double, round: Bool = false) {
        self.color = color
        self.width = width
        self.round = round
    }
}

/// Lines between points: one or more figures, each open or closed.
public struct MapPath: Equatable, Sendable {
    public struct Figure: Equatable, Sendable {
        /// Where in `points` the figure begins, and how many points it has.
        public var start: Int
        public var count: Int
        public var closed: Bool
    }
    public var points: [GeoPoint] = []
    public var figures: [Figure] = []

    public init() {}
    public var isEmpty: Bool { figures.isEmpty }

    public mutating func add(_ figure: [GeoPoint], closed: Bool) {
        guard !figure.isEmpty else { return }
        figures.append(Figure(start: points.count, count: figure.count, closed: closed))
        points.append(contentsOf: figure)
    }

    /// The box around all points; `nil` for a path without any.
    public var box: MapRect? {
        guard var minX = points.first?.x, var minY = points.first?.y else { return nil }
        var maxX = minX, maxY = minY
        for p in points {
            if p.x < minX { minX = p.x } else if p.x > maxX { maxX = p.x }
            if p.y < minY { minY = p.y } else if p.y > maxY { maxY = p.y }
        }
        return MapRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

/// A line of text, placed by the top left corner of its line.
public struct MapText: Equatable, Sendable {
    public var string: String
    public var origin: GeoPoint
    public var font: MapFont
    public var color: MapColor
    /// When set, the letters are outlined in this colour first, `haloWidth` points wide (half of it outside the letters).
    public var halo: MapColor?
    public var haloWidth: Double

    public init(_ string: String, at origin: GeoPoint, font: MapFont, color: MapColor, halo: MapColor? = nil) {
        self.string = string
        self.origin = origin
        self.font = font
        self.color = color
        self.halo = halo
        haloWidth = halo == nil ? 0 : font.size * 0.28
    }
}

public enum MapSceneOp: Equatable, Sendable {
    case fill(MapRect, MapColor)
    /// What follows is drawn inside this rectangle only, until `unclip`. Never nested.
    case clip(MapRect)
    case unclip
    /// Filled first (non-zero winding, or even-odd), then stroked.
    case path(MapPath, fill: MapColor?, evenOdd: Bool, stroke: MapStroke?)
    case ellipse(MapRect, fill: MapColor?, stroke: MapStroke?)
    case box(MapRect, radius: Double, fill: MapColor)
    case text(MapText)
}

public struct MapScene: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var ops: [MapSceneOp] = []
    /// What the world's outlines consisted of, for measuring: the map file's level, its tiles in view, their points.
    public var level = 0
    public var tiles = 0
    public var tilePoints = 0

    /// The texts, in the order they are drawn.
    public var texts: [MapText] {
        ops.compactMap { if case .text(let text) = $0 { return text } else { return nil } }
    }
}

/// The world's outlines ready to draw, tile by tile: decoded, projected and, for a view far
/// out, reduced once and kept. One of these serves every panel of a window.
public final class MapWorldPaths: @unchecked Sendable {
    public let map: WorldMap

    struct Feature {
        /// In the units of the projection.
        var box: GeoBounds
        var points: [GeoPoint]
        var figures: [(start: Int, count: Int)]
    }
    struct Tile {
        var layers: [MapLayer: [Feature]]
    }
    private struct Key: Hashable {
        var id: MapTileID
        var coarse: Int
        var mercator: Bool
    }
    private var cache: [Key: Tile] = [:]
    private let lock = NSLock()

    public init(map: WorldMap) { self.map = map }

    /// The paths of a tile. `coarse` is above zero when the view is further out than the
    /// file's coarsest level was made for (the whole world in a small panel): the outlines
    /// are then reduced to what `2^coarse` times fewer points per degree can show, which
    /// keeps a drawing of the world at some ten thousand points instead of a hundred thousand.
    func tile(_ id: MapTileID, coarse: Int, projection: MapProjection) -> Tile? {
        let key = Key(id: id, coarse: coarse, mercator: projection == .mercator)
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[key] { return cached }
        guard let tile = map.tile(id) else { return nil }
        // The points across the world this tile is drawn at, at most.
        let nominal = 360 / MapTileID.size(level: id.level) * 1280 / pow(2, Double(coarse))
        var layers: [MapLayer: [Feature]] = [:]
        for (layer, features) in tile.layers {
            var made: [Feature] = []
            for rings in features {
                var feature = Feature(box: GeoBounds(minX: 0, minY: 0, maxX: 0, maxY: 0), points: [], figures: [])
                for ring in rings where ring.count >= 2 {
                    let start = feature.points.count
                    if coarse > 0 {
                        let reduced = Simplifier.reduce(ring, tolerance: 0.3) { p in
                            let q = projection.forward(p)
                            return GeoPoint(q.x * nominal, q.y * nominal)
                        }
                        guard reduced.count >= (layer.isArea ? 3 : 2) else { continue }
                        for q in reduced { feature.points.append(GeoPoint(q.x / nominal, q.y / nominal)) }
                    } else {
                        for p in ring { feature.points.append(projection.forward(p)) }
                    }
                    feature.figures.append((start, feature.points.count - start))
                }
                guard let first = feature.points.first else { continue }
                var box = GeoBounds(first)
                for p in feature.points { box.add(p) }
                feature.box = box
                made.append(feature)
            }
            layers[layer] = made
        }
        // Tiles are small; a few hundred are a few megabytes. When a long session has seen
        // more, start again rather than keep a list of what was used when.
        if cache.count > 600 { cache.removeAll() }
        let made = Tile(layers: layers)
        cache[key] = made
        return made
    }
}

/// Makes the scenes of one panel. It keeps what it worked out for the panel's geometries (their
/// simplified outlines for the zoom) and the sizes of names, so that panning costs no more than
/// placing points. For other geometries: another builder, or `forget()`.
public final class MapSceneBuilder {
    public let world: MapWorldPaths?
    public var showsLabels = true
    public var showsGraticule = true
    public var showsScale = true

    private struct Prepared {
        var bucket: Int
        var originU: Double
        var originV: Double
        var areas: MapPath?
        var lines: MapPath?
        var dots: [GeoPoint]
    }
    private var prepared: [Int: Prepared] = [:]
    private var labelSizes: [String: MapSize] = [:]

    public init(world: MapWorldPaths?) { self.world = world }
    public convenience init(map: WorldMap?) { self.init(world: map.map { MapWorldPaths(map: $0) }) }

    /// Lets go of what was kept for the geometries (they are others now).
    public func forget() { prepared = [:] }

    /// The picture of a session as it is now. `measure` says how large a text is in the drawer's fonts.
    public func scene(_ session: MapSession, palette: MapPalette, measure: (String, MapFont) -> MapSize) -> MapScene {
        let viewport = session.viewport
        var scene = MapScene(width: viewport.width, height: viewport.height)
        let bounds = MapRect(x: 0, y: 0, width: viewport.width, height: viewport.height)
        if viewport.projection == .plane || world == nil {
            scene.ops.append(.fill(bounds, palette.plane))
        } else {
            scene.ops.append(.fill(bounds, palette.water))
            addWorld(to: &scene, viewport: viewport, palette: palette)
        }
        if showsGraticule { addGraticule(to: &scene, viewport: viewport, palette: palette) }
        addItems(of: session, to: &scene, viewport: viewport, palette: palette)
        // The names of the items come first in the room there is: the names of the world stand where they leave it.
        let names = itemNames(of: session, measure: measure)
        if viewport.projection != .plane, showsLabels { addNames(to: &scene, viewport: viewport, palette: palette, around: names.flatMap { [$0.rect, $0.mark] }, measure: measure) }
        for name in names { scene.ops.append(.text(MapText(name.text, at: name.origin, font: MapSceneBuilder.itemNameFont, color: palette.text, halo: palette.halo))) }
        if showsScale { addScale(to: &scene, viewport: viewport, palette: palette, round: !session.items.isEmpty, measure: measure) }
        if let note = session.note { addNote(note, to: &scene, viewport: viewport, palette: palette, measure: measure) }
        return scene
    }

    // MARK: The world

    /// The copies of the world a view shows (the map goes round), each with the box of
    /// longitudes and latitudes that is in sight of it.
    private func worlds(in viewport: MapViewport) -> [(copy: Int, box: GeoBounds)] {
        let visible = viewport.visiblePlane
        var out: [(Int, GeoBounds)] = []
        for copy in Int(visible.minX.rounded(.down))...Int(visible.maxX.rounded(.down)) {
            let u0 = max(visible.minX, Double(copy)) - Double(copy), u1 = min(visible.maxX, Double(copy + 1)) - Double(copy)
            guard u1 > u0 else { continue }
            let height = viewport.projection.worldHeight ?? 1
            let a = viewport.projection.inverse(GeoPoint(u0, max(0, visible.minY))), b = viewport.projection.inverse(GeoPoint(u1, min(height, visible.maxY)))
            out.append((copy, GeoBounds(minX: a.x, minY: b.y, maxX: b.x, maxY: a.y)))
        }
        return out
    }

    private enum Pass: CaseIterable { case landFill, counties, states, rivers, lakes, landStroke }

    private func addWorld(to scene: inout MapScene, viewport: MapViewport, palette: MapPalette) {
        guard let world else { return }
        let map = world.map
        let level = map.level(pointsPerDegree: viewport.scale / 360)
        scene.level = level
        // How many times the tiles of this level are smaller in the view than they were made for.
        let tilePoints = MapTileID.size(level: level) * viewport.scale / 360
        let coarse = tilePoints < 640 ? min(4, Int(log2(1280 / tilePoints).rounded(.down))) : 0
        struct Shown {
            var tx: Double
            var ty: Double
            var clip: MapRect
            var tile: MapWorldPaths.Tile
        }
        var shown: [Shown] = []
        let scale = viewport.scale
        let sight = MapRect(x: -2, y: -2, width: viewport.width + 4, height: viewport.height + 4)
        for (copy, box) in worlds(in: viewport) {
            let tx = (Double(copy) - viewport.centerU) * scale + viewport.width / 2, ty = -viewport.centerV * scale + viewport.height / 2
            for id in map.tiles(level: level, touching: box) {
                guard let tile = world.tile(id, coarse: coarse, projection: viewport.projection) else { continue }
                let plane = viewport.projection.forward(id.bounds)
                // Half a point more than the tile: neighbours overlap instead of leaving a seam.
                let clip = MapRect(x: plane.minX * scale + tx, y: plane.minY * scale + ty, width: plane.width * scale, height: plane.height * scale).insetBy(dx: -0.5, dy: -0.5)
                shown.append(Shown(tx: tx, ty: ty, clip: clip, tile: tile))
                scene.tiles += 1
            }
        }
        // (The land is drawn twice, filled and outlined: its path is made once.)
        var land: [Int: MapPath] = [:]
        for pass in Pass.allCases {
            let layer: MapLayer
            switch pass {
            case .landFill, .landStroke: layer = .land
            case .counties: layer = .admin2
            case .states: layer = .admin1
            case .rivers: layer = .rivers
            case .lakes: layer = .lakes
            }
            for (index, tile) in shown.enumerated() {
                guard let features = tile.tile.layers[layer] else { continue }
                var path: MapPath
                if pass == .landStroke, let made = land[index] {
                    path = made
                } else {
                    path = MapPath()
                    for feature in features {
                        let box = MapRect(x: feature.box.minX * scale + tile.tx, y: feature.box.minY * scale + tile.ty, width: feature.box.width * scale, height: feature.box.height * scale)
                        guard box.intersects(sight) || ((box.width == 0 || box.height == 0) && box.insetBy(dx: -0.01, dy: -0.01).intersects(sight)) else { continue }
                        let base = path.points.count
                        path.points.reserveCapacity(base + feature.points.count)
                        for p in feature.points { path.points.append(GeoPoint(p.x * scale + tile.tx, p.y * scale + tile.ty)) }
                        for figure in feature.figures { path.figures.append(MapPath.Figure(start: base + figure.start, count: figure.count, closed: layer.isArea)) }
                        scene.tilePoints += feature.points.count
                    }
                    if pass == .landFill { land[index] = path }
                }
                guard !path.isEmpty else { continue }
                scene.ops.append(.clip(tile.clip))
                // Thin lines of many short pieces: round joins would cost several times the
                // drawing and show nothing at this width.
                switch pass {
                case .landFill: scene.ops.append(.path(path, fill: palette.land, evenOdd: false, stroke: nil))
                case .landStroke: scene.ops.append(.path(path, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.border, width: 0.75)))
                case .counties: scene.ops.append(.path(path, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.countyBorder, width: 0.5)))
                case .states: scene.ops.append(.path(path, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.stateBorder, width: 0.75)))
                case .rivers: scene.ops.append(.path(path, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.river, width: 1)))
                case .lakes: scene.ops.append(.path(path, fill: palette.water, evenOdd: false, stroke: MapStroke(color: palette.river, width: 0.5)))
                }
                scene.ops.append(.unclip)
            }
        }
    }

    // MARK: The graticule

    private func addGraticule(to scene: inout MapScene, viewport: MapViewport, palette: MapPalette) {
        let graticule = Graticule(viewport: viewport, spacing: 150)
        let degrees = viewport.projection != .plane
        let font = MapFont(size: 9)
        var lines = MapPath()
        // The lines first, then the words.
        var labels: [MapText] = []
        for x in graticule.xs {
            let vx = viewport.view(of: GeoPoint(x, 0)).x.rounded() + 0.5
            guard vx >= 0, vx <= viewport.width else { continue }
            lines.add([GeoPoint(vx, 0), GeoPoint(vx, viewport.height)], closed: false)
            // The top right corner belongs to the panel's buttons.
            if vx < viewport.width - 112 {
                labels.append(MapText(Graticule.label(x, step: graticule.step, axis: .x, degrees: degrees), at: GeoPoint(vx + 3, 3), font: font, color: palette.secondaryText))
            }
        }
        for y in graticule.ys where viewport.projection != .mercator || abs(y) <= 85 {
            let vy = viewport.view(of: GeoPoint(0, y)).y.rounded() + 0.5
            guard vy >= 0, vy <= viewport.height else { continue }
            lines.add([GeoPoint(0, vy), GeoPoint(viewport.width, vy)], closed: false)
            if vy > 18, vy < viewport.height - 56 {
                labels.append(MapText(Graticule.label(y, step: graticule.step, axis: .y, degrees: degrees), at: GeoPoint(4, vy + 2), font: font, color: palette.secondaryText))
            }
        }
        if !lines.isEmpty { scene.ops.append(.path(lines, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.grid, width: 1))) }
        for label in labels { scene.ops.append(.text(label)) }
    }

    // MARK: The geometries

    private func prepare(_ index: Int, of session: MapSession, viewport: MapViewport) -> Prepared? {
        // Paths are made for the next power of two at or above the scale and drawn smaller.
        let bucket = Int(log2(viewport.scale).rounded(.up))
        if let p = prepared[index], p.bucket == bucket { return p }
        let geometry = session.items[index].geometry
        guard let box = geometry.bounds, let itemExtent = session.extent else { return nil }
        let size = pow(2, Double(bucket))
        let projection = viewport.projection
        let shifts = itemExtent.shiftsWest
        let origin = projection.forward(GeoPoint(box.minX, box.maxY))
        func place(_ p: GeoPoint) -> GeoPoint {
            let q = projection.forward(shifts && p.x < 0 ? GeoPoint(p.x + 360, p.y) : p)
            return GeoPoint((q.x - origin.x) * size, (q.y - origin.y) * size)
        }
        var made = Prepared(bucket: bucket, originU: origin.x, originV: origin.y, areas: nil, lines: nil, dots: [])
        if !geometry.polygons.isEmpty {
            var path = MapPath()
            for polygon in geometry.polygons {
                for (i, ring) in polygon.rings.enumerated() {
                    let reduced = Simplifier.reduce(ring, tolerance: 0.3, place: place)
                    if reduced.count < 3 {
                        // Smaller than a point at this zoom: a speck, so that it is not lost.
                        if i == 0, let p = reduced.first {
                            path.add([GeoPoint(p.x - 0.5, p.y - 0.5), GeoPoint(p.x + 0.5, p.y - 0.5), GeoPoint(p.x + 0.5, p.y + 0.5), GeoPoint(p.x - 0.5, p.y + 0.5)], closed: true)
                        }
                        if i == 0 { break } else { continue }
                    }
                    path.add(reduced, closed: true)
                }
            }
            made.areas = path
        }
        if !geometry.lines.isEmpty {
            var path = MapPath()
            for line in geometry.lines {
                let reduced = Simplifier.reduce(line, tolerance: 0.3, place: place)
                guard reduced.count >= 2 else { continue }
                path.add(reduced, closed: false)
            }
            made.lines = path
        }
        if !geometry.points.isEmpty {
            var seen = Set<Int64>()
            for p in geometry.points {
                let q = place(p)
                guard q.x.isFinite, q.y.isFinite, abs(q.x) < 1e15, abs(q.y) < 1e15 else { continue }
                let key = Int64(q.x.rounded()) << 32 | Int64(q.y.rounded()) & 0xFFFF_FFFF
                if seen.insert(key).inserted { made.dots.append(q) }
                if made.dots.count >= 20_000 { break }
            }
        }
        prepared[index] = made
        return made
    }

    private func addItems(of session: MapSession, to scene: inout MapScene, viewport: MapViewport, palette: MapPalette) {
        guard !session.items.isEmpty else { return }
        let copies: [Int]
        if viewport.projection == .plane {
            copies = [0]
        } else {
            let visible = viewport.visiblePlane
            copies = Array((Int(visible.minX.rounded(.down)) - 1)...Int(visible.maxX.rounded(.down)))
        }
        let sight = MapRect(x: -8, y: -8, width: viewport.width + 16, height: viewport.height + 16)
        for index in session.items.indices {
            guard let p = prepare(index, of: session, viewport: viewport) else { continue }
            let color = palette.shape(session.items[index].colorIndex ?? index)
            let ratio = viewport.scale / pow(2, Double(p.bucket))
            for copy in copies {
                let tx = (p.originU + Double(copy) - viewport.centerU) * viewport.scale + viewport.width / 2
                let ty = (p.originV - viewport.centerV) * viewport.scale + viewport.height / 2
                func placed(_ path: MapPath) -> MapPath {
                    var moved = path
                    for i in moved.points.indices { moved.points[i] = GeoPoint(moved.points[i].x * ratio + tx, moved.points[i].y * ratio + ty) }
                    return moved
                }
                var drawn: MapRect?
                if let areas = p.areas {
                    let path = placed(areas)
                    guard let box = path.box, box.intersects(sight) || ((box.width == 0 || box.height == 0) && box.insetBy(dx: -0.01, dy: -0.01).intersects(sight)) else { continue }
                    drawn = box
                    scene.ops.append(.path(path, fill: color.withAlpha(palette.isDark ? 0.30 : 0.24), evenOdd: true, stroke: MapStroke(color: color, width: 1.75, round: true)))
                }
                if let lines = p.lines {
                    let path = placed(lines)
                    if let box = path.box {
                        drawn = drawn?.union(box) ?? box
                        scene.ops.append(.path(path, fill: nil, evenOdd: false, stroke: MapStroke(color: color, width: 2.5, round: true)))
                    }
                }
                let radius = session.items[index].radius ?? (p.dots.count > 200 || session.items.count > 200 ? 2.5 : 4.5)
                for dot in p.dots {
                    let x = dot.x * ratio + tx, y = dot.y * ratio + ty
                    guard x > -10, y > -10, x < viewport.width + 10, y < viewport.height + 10 else { continue }
                    scene.ops.append(.ellipse(MapRect(x: x - radius, y: y - radius, width: 2 * radius, height: 2 * radius), fill: color,
                                              stroke: MapStroke(color: palette.markerEdge, width: radius > 3 ? 1.5 : 0.75, round: true)))
                }
                // A shape that is only a few points across at this zoom gets a ring around
                // it: it is there, and this is where.
                if let drawn, max(drawn.width, drawn.height) < 7 {
                    scene.ops.append(.ellipse(MapRect(x: drawn.midX - 9, y: drawn.midY - 9, width: 18, height: 18), fill: nil, stroke: MapStroke(color: color, width: 1.5, round: true)))
                }
            }
        }
    }

    // MARK: The items' own names

    /// The most names of items that are written at once.
    public static let itemNameLimit = 60
    static let itemNameFont = MapFont(size: 11, weight: .medium)

    /// A name of an item, beside its point or on its area: where it is written, the room it takes, and the room
    /// of the point it is beside (of the name once more for an area).
    struct ItemName {
        var text: String
        var origin: GeoPoint
        var rect: MapRect
        var mark: MapRect
    }

    /// The names of the items, each beside its point (to its right, else to its left) or in the middle of its
    /// area, where no other name stands and the panel's corners are free.
    func itemNames(of session: MapSession, measure: (String, MapFont) -> MapSize) -> [ItemName] {
        guard session.items.contains(where: { $0.label?.isEmpty == false }) else { return [] }
        let viewport = session.viewport
        var found: [ItemName] = []
        var taken = [MapRect(x: viewport.width - 150, y: 0, width: 150, height: 38), MapRect(x: 0, y: viewport.height - 40, width: 150, height: 40)]
        for index in session.items.indices {
            guard found.count < MapSceneBuilder.itemNameLimit, let anchor = session.labelAnchor(of: index), let label = session.items[index].label else { continue }
            let item = session.items[index]
            let text = label.count > 28 ? String(label.prefix(27)) + "…" : label
            let size = measure(text, MapSceneBuilder.itemNameFont)
            let isPoint = item.geometry.polygons.isEmpty && item.geometry.lines.isEmpty
            let gap = (item.radius ?? 4.5) + 4
            let places = isPoint
                ? [GeoPoint(anchor.x + gap, anchor.y - size.height / 2), GeoPoint(anchor.x - gap - size.width, anchor.y - size.height / 2)]
                : [GeoPoint(anchor.x - size.width / 2, anchor.y - size.height / 2)]
            for origin in places {
                let rect = MapRect(x: origin.x, y: origin.y, width: size.width, height: size.height).insetBy(dx: -3, dy: -1)
                guard rect.minX >= 0, rect.maxX <= viewport.width, rect.minY >= 0, rect.maxY <= viewport.height, !taken.contains(where: { $0.intersects(rect) }) else { continue }
                taken.append(rect)
                let reach = gap - 2
                found.append(ItemName(text: text, origin: origin, rect: rect, mark: isPoint ? MapRect(x: anchor.x - reach, y: anchor.y - reach, width: 2 * reach, height: 2 * reach) : rect))
                break
            }
        }
        return found
    }

    // MARK: Names

    private func addNames(to scene: inout MapScene, viewport: MapViewport, palette: MapPalette, around items: [MapRect] = [], measure: (String, MapFont) -> MapSize) {
        guard let map = world?.map else { return }
        let level = WorldMap.depth(pointsPerDegree: viewport.scale / 360)
        // Names of large things go when the view is deep inside them.
        func wanted(_ label: MapLabel) -> Bool {
            guard label.level <= level else { return false }
            switch label.kind {
            case .country: return level <= label.level + 4
            case .state: return level <= label.level + 4
            case .place, .county: return true
            }
        }
        var candidates: [(label: MapLabel, point: GeoPoint)] = []
        for (copy, box) in worlds(in: viewport) {
            for label in map.labels where wanted(label) && box.contains(label.position) {
                let q = viewport.projection.forward(label.position)
                candidates.append((label, viewport.toView(GeoPoint(q.x + Double(copy), q.y))))
            }
        }
        func order(_ kind: MapLabel.Kind) -> Int {
            switch kind {
            case .country: return 0
            case .place: return 1
            case .state: return 2
            case .county: return 3
            }
        }
        candidates.sort { ($0.label.level, order($0.label.kind), $0.label.name) < ($1.label.level, order($1.label.kind), $1.label.name) }
        // The corners of the panel's buttons, of the scale and of the read-out take no names.
        let corners = [MapRect(x: viewport.width - 112, y: 0, width: 112, height: 38),
                       MapRect(x: 0, y: viewport.height - 40, width: 150, height: 40),
                       MapRect(x: viewport.width - 150, y: viewport.height - 34, width: 150, height: 34)]
        var taken = corners + items
        let limit = 70 + taken.count
        for candidate in candidates {
            guard taken.count < limit else { break }
            let label = candidate.label
            let font: MapFont, color: MapColor
            var text = label.name
            switch label.kind {
            case .country:
                font = MapFont(size: 11, weight: .medium)
                color = palette.text
            case .state:
                font = MapFont(size: 10)
                color = palette.secondaryText
                text = text.uppercased()
            case .place:
                font = MapFont(size: 10.5)
                color = palette.text
            case .county:
                font = MapFont(size: 9)
                color = palette.secondaryText
            }
            let key = "\(label.kind.rawValue)\(text)"
            let size: MapSize
            if let known = labelSizes[key] {
                size = known
            } else {
                size = measure(text, font)
                if labelSizes.count > 20_000 { labelSizes.removeAll() }
                labelSizes[key] = size
            }
            var rect: MapRect
            if label.kind == .place {
                rect = MapRect(x: candidate.point.x + 5, y: candidate.point.y - size.height / 2, width: size.width, height: size.height)
            } else {
                rect = MapRect(x: candidate.point.x - size.width / 2, y: candidate.point.y - size.height / 2, width: size.width, height: size.height)
            }
            let padded = rect.insetBy(dx: -4, dy: -1)
            guard padded.minX >= 0, padded.maxX <= viewport.width, padded.minY >= 0, padded.maxY <= viewport.height,
                  !taken.contains(where: { $0.intersects(padded) }) else { continue }
            if label.kind == .place {
                let dot = MapRect(x: candidate.point.x - 2, y: candidate.point.y - 2, width: 4, height: 4)
                scene.ops.append(.ellipse(dot, fill: palette.land, stroke: MapStroke(color: palette.secondaryText, width: 1)))
                rect.x += 1
                taken.append(padded.union(dot.insetBy(dx: -2, dy: -2)))
            } else {
                taken.append(padded)
            }
            // Outlined in the land's colour first, so that the name reads across borders.
            scene.ops.append(.text(MapText(text, at: GeoPoint(rect.x, rect.y), font: font, color: color, halo: palette.halo)))
        }
    }

    // MARK: Scale and note

    private func addScale(to scene: inout MapScene, viewport: MapViewport, palette: MapPalette, round: Bool, measure: (String, MapFont) -> MapSize) {
        guard let scale = MapScale(metresPerPoint: viewport.metresPerPoint) else { return }
        let font = MapFont(size: 10)
        let size = measure(scale.label, font)
        let x = 12.0, y = viewport.height - 14
        scene.ops.append(.box(MapRect(x: x - 6, y: y - size.height - 7, width: max(scale.points, size.width) + 12, height: size.height + 15), radius: 5, fill: palette.box))
        let left = x + 0.5, right = (x + scale.points).rounded() + 0.5
        var bar = MapPath()
        bar.add([GeoPoint(left, y - 4), GeoPoint(left, y + 0.5), GeoPoint(right, y + 0.5), GeoPoint(right, y - 4)], closed: false)
        scene.ops.append(.path(bar, fill: nil, evenOdd: false, stroke: MapStroke(color: palette.text, width: 1, round: round)))
        scene.ops.append(.text(MapText(scale.label, at: GeoPoint(x, y - size.height - 4), font: font, color: palette.text)))
    }

    private func addNote(_ note: String, to scene: inout MapScene, viewport: MapViewport, palette: MapPalette, measure: (String, MapFont) -> MapSize) {
        let font = MapFont(size: 11)
        let size = measure(note, font)
        let x = max(8, (viewport.width - size.width) / 2), y = 20.0
        scene.ops.append(.box(MapRect(x: x - 8, y: y - 4, width: size.width + 16, height: size.height + 8), radius: 5, fill: palette.box))
        scene.ops.append(.text(MapText(note, at: GeoPoint(x, y), font: font, color: palette.text)))
    }
}
