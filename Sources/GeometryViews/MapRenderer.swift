// Draws the map panel's picture with Core Graphics: the world's outlines from the app's map
// file, a graticule, the geometries on top, names, the scale. Or, for coordinates that are
// not longitude and latitude, the geometries alone on a plain grid with a line that says why.
//
// Nothing here asks anybody for anything: no map service, no tiles from a server, no web
// view. The outlines are in the app (`WorldMap`), and only what is in view is drawn: the
// tiles of the one level that suits the zoom, each decoded and made a path when it is first
// seen and kept. A geometry is simplified for the zoom it is shown at (in steps of a factor
// of two) and kept as a path too, so that panning draws paths and computes nothing.
//
// The context is expected with y pointing down and one unit a point, and to be the current
// NSGraphicsContext (text is drawn through AppKit).
import AppKit
import Geometry

/// A geometry to show on the map.
public struct MapPanelItem {
    public var geometry: Geometry
    /// What it is, for VoiceOver: a row's key, a name.
    public var title: String?
    /// A name written beside it on the map, where there is room, and read out under the pointer.
    public var label: String?
    /// For points: the radius of their dots; `nil`: the usual one.
    public var radius: Double?
    /// Which of the theme's colours it has; `nil`: the one of its place in the list.
    public var colorIndex: Int?
    public init(geometry: Geometry, title: String? = nil, label: String? = nil, radius: Double? = nil, colorIndex: Int? = nil) {
        self.geometry = geometry
        self.title = title
        self.label = label
        self.radius = radius
        self.colorIndex = colorIndex
    }
}

public final class MapRenderer {
    public var map: WorldMap?
    public var theme: GeometryTheme
    public var showsLabels = true
    public var showsGraticule = true
    public var showsScale = true

    public private(set) var items: [MapPanelItem] = []
    public private(set) var placement: GeometryPlacement = .world
    /// The extent of all items, in their own coordinates (the antimeridian taken into account).
    public private(set) var extent: GeoExtent?
    /// The projection that suits the items: Mercator on the world, none on a plane.
    public var projection: MapProjection { placement.isWorld ? .mercator : .plane }
    /// The line that says why there is no map, when there is none.
    public var note: String? {
        if case .plane(let note) = placement { return note }
        // (A build without the map file: the graticule alone still says where the shape is.)
        if map == nil, !items.isEmpty { return MapRenderer.noMapNote }
        return nil
    }
    /// The height a note takes at the top of the panel.
    static let noteRoom = 34.0
    public static let noMapNote = "This build has no world map: shown on a grid of longitude and latitude."

    /// The world's outlines as they were drawn last, to be shown moved and scaled while the
    /// view is panned or zoomed (`draw(in:viewport:moving:)`).
    private var worldPicture: (image: CGImage, viewport: MapViewport, theme: GeometryTheme)?

    /// How often the world's outlines were drawn from the map file (and not from their picture), for tests and measuring.
    public private(set) var worldDrawings = 0
    /// What the last drawing consisted of, for measuring.
    public private(set) var drawnTiles = 0
    public private(set) var drawnTilePoints = 0
    public private(set) var drawnLevel = 0

    /// A tile ready to draw: for each layer its features, each a path in the units of the
    /// projection with its box, so that a view draws only the features it can see (a tile of
    /// the coarsest level is a quarter of a hemisphere).
    private struct TilePaths {
        var paths: [MapLayer: [(box: CGRect, path: CGPath, points: Int)]]
    }
    private struct TileKey: Hashable {
        var id: MapTileID
        var coarse: Int
    }
    private var tileCache: [TileKey: TilePaths] = [:]
    private struct Prepared {
        var bucket: Int
        var originU: Double
        var originV: Double
        var areas: CGPath?
        var lines: CGPath?
        var dots: [GeoPoint]
        var points: Int
    }
    private var prepared: [Int: Prepared] = [:]
    private var labelSizes: [String: CGSize] = [:]

    public init(map: WorldMap?, theme: GeometryTheme) {
        self.map = map
        self.theme = theme
    }

    /// Sets what is shown. `crs` is the coordinate system of the column the geometries are
    /// from, as DuckDB gives it for the type (`nil` when the type has none).
    public func setItems(_ items: [MapPanelItem], crs: String? = nil) {
        self.items = items
        prepared = [:]
        var box: GeoBounds?
        for item in items {
            if let b = item.geometry.bounds { box = box?.union(b) ?? b }
        }
        placement = GeometryPlacement.decide(crs: crs, srid: items.first?.geometry.srid, bounds: box)
        extent = GeoExtent.of(items.map(\.geometry), geographic: placement.isWorld)
    }

    /// A viewport of the given size that shows all items with a margin; the whole world (or a
    /// unit square) when there are none.
    public func fittedViewport(width: Double, height: Double) -> MapViewport {
        var viewport = MapViewport(projection: projection, width: width, height: height)
        if let extent {
            // (Under a note at the top the geometries are fitted into what is below it.)
            let room = note != nil && height > 140 ? MapRenderer.noteRoom : 0
            viewport = MapViewport(projection: projection, width: width, height: height - room).fitted(to: extent)
            if room > 0 { viewport = viewport.resized(width: width, height: height).panned(byX: 0, y: room / 2) }
        } else if projection == .plane {
            viewport = viewport.fitted(to: GeoExtent(bounds: GeoBounds(minX: 0, minY: 0, maxX: 1, maxY: 1)))
        } else {
            viewport.scale = viewport.minScale
            viewport.normalize()
        }
        return viewport
    }

    // MARK: Drawing

    /// Draws the panel. While the view is being panned or zoomed (`moving`), the outlines of
    /// the world are not drawn anew: the picture of the last full drawing is shown where the
    /// view now has it, moved and scaled, and the names are left out. Far out, the outlines
    /// are some fifty thousand line pieces and a tenth of a second; the picture is a
    /// millisecond. The geometries, the graticule and the scale are always drawn as they are.
    /// The drawing after the gesture (`moving` false) is the full one again.
    public func draw(in context: CGContext, viewport: MapViewport, moving: Bool = false) {
        let bounds = CGRect(x: 0, y: 0, width: viewport.width, height: viewport.height)
        context.saveGState()
        context.clip(to: bounds)
        if viewport.projection == .plane || map == nil {
            context.setFillColor(theme.plane.cgColor)
            context.fill(bounds)
        } else {
            context.setFillColor(theme.water.cgColor)
            context.fill(bounds)
            if moving, let picture = worldPicture, picture.theme == theme, picture.viewport.projection == viewport.projection {
                drawMoved(picture.image, from: picture.viewport, in: context, viewport: viewport)
            } else if let picture = worldPicture, picture.viewport == viewport, picture.theme == theme, picture.image.width == pixels(viewport.width, in: context) {
                // (The same view drawn again, because a row scrolled back in or a control over it changed: nothing of the world is new.)
                drawUpright(picture.image, in: bounds, context: context)
            } else if let image = worldImage(viewport: viewport, like: context) {
                worldPicture = (image, viewport, theme)
                worldDrawings += 1
                drawUpright(image, in: bounds, context: context)
            } else {
                drawWorld(in: context, viewport: viewport)
            }
        }
        if showsGraticule { drawGraticule(in: context, viewport: viewport) }
        drawItems(in: context, viewport: viewport)
        // The names of the items come first in the room there is: the names of the world stand where they leave it.
        let names = moving ? [] : itemLabels(in: viewport)
        if viewport.projection != .plane, showsLabels, !moving { drawLabels(in: context, viewport: viewport, around: names.flatMap { [$0.rect, $0.mark] }) }
        if !moving { drawItemLabels(names) }
        if showsScale { drawScale(in: context, viewport: viewport) }
        if let note { drawNote(note, in: context, viewport: viewport) }
        context.restoreGState()
    }

    /// How many pixels of a context a length in points is, as the world's picture is made for it.
    private func pixelScale(of context: CGContext) -> CGFloat {
        let device = context.userSpaceToDeviceSpaceTransform
        return max(1, min(4, (abs(device.a) + abs(device.c)).rounded(.up)))
    }
    private func pixels(_ points: Double, in context: CGContext) -> Int { Int((points * pixelScale(of: context)).rounded(.up)) }

    /// Lets go of the picture of the world (a view that left the screen; it is drawn anew when it is back).
    public func forgetPicture() { worldPicture = nil }

    /// The outlines of the world for a viewport as a picture, in the pixels of `context`.
    private func worldImage(viewport: MapViewport, like context: CGContext) -> CGImage? {
        let scale = pixelScale(of: context)
        let width = Int((viewport.width * scale).rounded(.up)), height = Int((viewport.height * scale).rounded(.up))
        guard width > 0, height > 0, width * height < 64_000_000,
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                     bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        // The same axes as the view's: the origin at the top left.
        bitmap.translateBy(x: 0, y: CGFloat(height))
        bitmap.scaleBy(x: scale, y: -scale)
        bitmap.setFillColor(theme.water.cgColor)
        bitmap.fill(CGRect(x: 0, y: 0, width: viewport.width, height: viewport.height))
        drawWorld(in: bitmap, viewport: viewport)
        return bitmap.makeImage()
    }

    /// A picture whose top is its first row, in a context whose y grows downwards.
    private func drawUpright(_ image: CGImage, in rect: CGRect, context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(x: 0, y: 0, width: rect.width, height: rect.height))
        context.restoreGState()
    }

    /// The picture of an earlier viewport where the current one has that part of the world.
    private func drawMoved(_ image: CGImage, from old: MapViewport, in context: CGContext, viewport: MapViewport) {
        let a = viewport.toView(old.toPlane(GeoPoint(0, 0))), b = viewport.toView(old.toPlane(GeoPoint(old.width, old.height)))
        var rect = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        guard rect.width > 1, rect.height > 1, rect.width < 60_000 else { return }
        // (The world goes round: the copy of the picture nearest to the middle of the view.)
        let turn = viewport.scale
        if turn > 0 { rect.origin.x -= ((rect.midX - viewport.width / 2) / turn).rounded() * turn }
        context.interpolationQuality = .low
        for copy in [-1.0, 0, 1] {
            let moved = rect.offsetBy(dx: copy * turn, dy: 0)
            if moved.intersects(CGRect(x: 0, y: 0, width: viewport.width, height: viewport.height)) { drawUpright(image, in: moved, context: context) }
        }
    }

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

    /// The paths of a tile. `coarse` is above zero when the view is further out than the
    /// file's coarsest level was made for (the whole world in a small panel): the outlines
    /// are then reduced to what `2^coarse` times fewer points per degree can show, which
    /// keeps a drawing of the world at some ten thousand points instead of a hundred thousand.
    private func paths(for id: MapTileID, coarse: Int, projection: MapProjection) -> TilePaths? {
        let key = TileKey(id: id, coarse: coarse)
        if let cached = tileCache[key] { return cached }
        guard let tile = map?.tile(id) else { return nil }
        // The points across the world this tile is drawn at, at most.
        let nominal = 360 / MapTileID.size(level: id.level) * 1280 / pow(2, Double(coarse))
        var paths: [MapLayer: [(box: CGRect, path: CGPath, points: Int)]] = [:]
        for (layer, features) in tile.layers {
            var made: [(box: CGRect, path: CGPath, points: Int)] = []
            for rings in features {
                let path = CGMutablePath()
                var count = 0
                for ring in rings where ring.count >= 2 {
                    if coarse > 0 {
                        let reduced = Simplifier.reduce(ring, tolerance: 0.3) { p in
                            let q = projection.forward(p)
                            return GeoPoint(q.x * nominal, q.y * nominal)
                        }
                        guard reduced.count >= (layer.isArea ? 3 : 2) else { continue }
                        path.move(to: CGPoint(x: reduced[0].x / nominal, y: reduced[0].y / nominal))
                        for q in reduced.dropFirst() { path.addLine(to: CGPoint(x: q.x / nominal, y: q.y / nominal)) }
                        count += reduced.count
                    } else {
                        let first = projection.forward(ring[0])
                        path.move(to: CGPoint(x: first.x, y: first.y))
                        for p in ring.dropFirst() {
                            let q = projection.forward(p)
                            path.addLine(to: CGPoint(x: q.x, y: q.y))
                        }
                        count += ring.count
                    }
                    if layer.isArea { path.closeSubpath() }
                }
                if count > 0 { made.append((path.boundingBoxOfPath, path, count)) }
            }
            paths[layer] = made
        }
        // Tiles are small; a few hundred are a few megabytes. When a long session has seen
        // more, start again rather than keep a list of what was used when.
        if tileCache.count > 600 { tileCache.removeAll() }
        let made = TilePaths(paths: paths)
        tileCache[key] = made
        return made
    }

    private func drawWorld(in context: CGContext, viewport: MapViewport) {
        drawnTiles = 0
        drawnTilePoints = 0
        guard let map else { return }
        let level = map.level(pointsPerDegree: viewport.scale / 360)
        drawnLevel = level
        // How many times the tiles of this level are smaller in the view than they were made for.
        let tilePoints = MapTileID.size(level: level) * viewport.scale / 360
        let coarse = tilePoints < 640 ? min(4, Int(log2(1280 / tilePoints).rounded(.down))) : 0
        var shown: [(transform: CGAffineTransform, clip: CGRect, paths: TilePaths)] = []
        let sight = CGRect(x: -2, y: -2, width: viewport.width + 4, height: viewport.height + 4)
        for (copy, box) in worlds(in: viewport) {
            let transform = CGAffineTransform(a: viewport.scale, b: 0, c: 0, d: viewport.scale,
                                              tx: (Double(copy) - viewport.centerU) * viewport.scale + viewport.width / 2,
                                              ty: -viewport.centerV * viewport.scale + viewport.height / 2)
            for id in map.tiles(level: level, touching: box) {
                guard let paths = paths(for: id, coarse: coarse, projection: viewport.projection) else { continue }
                let plane = viewport.projection.forward(id.bounds)
                // Half a point more than the tile: neighbours overlap instead of leaving a seam.
                let clip = CGRect(x: plane.minX, y: plane.minY, width: plane.width, height: plane.height).applying(transform).insetBy(dx: -0.5, dy: -0.5)
                shown.append((transform, clip, paths))
                drawnTiles += 1
            }
        }
        enum Pass { case landFill, counties, states, rivers, lakes, landStroke }
        for pass in [Pass.landFill, .counties, .states, .rivers, .lakes, .landStroke] {
            let layer: MapLayer
            switch pass {
            case .landFill, .landStroke: layer = .land
            case .counties: layer = .admin2
            case .states: layer = .admin1
            case .rivers: layer = .rivers
            case .lakes: layer = .lakes
            }
            // Thin lines of many short pieces: round joins would cost several times the
            // drawing and show nothing at this width.
            context.setLineJoin(.bevel)
            context.setLineCap(.butt)
            for tile in shown {
                guard let features = tile.paths.paths[layer] else { continue }
                let path = CGMutablePath()
                for feature in features where feature.box.applying(tile.transform).intersects(sight) {
                    path.addPath(feature.path, transform: tile.transform)
                    if pass != .landStroke { drawnTilePoints += feature.points }
                }
                guard !path.isEmpty else { continue }
                context.saveGState()
                context.clip(to: tile.clip)
                context.addPath(path)
                switch pass {
                case .landFill:
                    context.setFillColor(theme.land.cgColor)
                    context.fillPath(using: .winding)
                case .landStroke:
                    context.setStrokeColor(theme.border.cgColor)
                    context.setLineWidth(0.75)
                    context.strokePath()
                case .counties:
                    context.setStrokeColor(theme.countyBorder.cgColor)
                    context.setLineWidth(0.5)
                    context.strokePath()
                case .states:
                    context.setStrokeColor(theme.stateBorder.cgColor)
                    context.setLineWidth(0.75)
                    context.strokePath()
                case .rivers:
                    context.setStrokeColor(theme.river.cgColor)
                    context.setLineWidth(1)
                    context.strokePath()
                case .lakes:
                    context.setFillColor(theme.water.cgColor)
                    context.setStrokeColor(theme.river.cgColor)
                    context.setLineWidth(0.5)
                    context.drawPath(using: .fillStroke)
                }
                context.restoreGState()
            }
        }
    }

    private func drawGraticule(in context: CGContext, viewport: MapViewport) {
        let graticule = Graticule(viewport: viewport, spacing: 150)
        let degrees = viewport.projection != .plane
        context.setStrokeColor(theme.grid.cgColor)
        context.setLineWidth(1)
        let font = NSFont.systemFont(ofSize: 9)
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: theme.secondaryText]
        // The lines first, then the words: drawing text changes the context's colours.
        var labels: [(String, CGPoint)] = []
        for x in graticule.xs {
            let vx = viewport.view(of: GeoPoint(x, 0)).x.rounded() + 0.5
            guard vx >= 0, vx <= viewport.width else { continue }
            context.move(to: CGPoint(x: vx, y: 0))
            context.addLine(to: CGPoint(x: vx, y: viewport.height))
            // The top right corner belongs to the panel's buttons.
            if vx < viewport.width - 112 { labels.append((Graticule.label(x, step: graticule.step, axis: .x, degrees: degrees), CGPoint(x: vx + 3, y: 3))) }
        }
        for y in graticule.ys where viewport.projection != .mercator || abs(y) <= 85 {
            let vy = viewport.view(of: GeoPoint(0, y)).y.rounded() + 0.5
            guard vy >= 0, vy <= viewport.height else { continue }
            context.move(to: CGPoint(x: 0, y: vy))
            context.addLine(to: CGPoint(x: viewport.width, y: vy))
            if vy > 18, vy < viewport.height - 56 { labels.append((Graticule.label(y, step: graticule.step, axis: .y, degrees: degrees), CGPoint(x: 4, y: vy + 2))) }
        }
        context.strokePath()
        for (text, point) in labels { NSAttributedString(string: text, attributes: attributes).draw(at: point) }
    }

    // MARK: The geometries

    private func prepare(_ index: Int, viewport: MapViewport) -> Prepared? {
        // Paths are made for the next power of two at or above the scale and drawn smaller.
        let bucket = Int(log2(viewport.scale).rounded(.up))
        if let p = prepared[index], p.bucket == bucket { return p }
        let geometry = items[index].geometry
        guard geometry.bounds != nil, let itemExtent = extent else { return nil }
        let size = pow(2, Double(bucket))
        let projection = viewport.projection
        let shifts = itemExtent.shiftsWest
        let origin = projection.forward(GeoPoint(geometry.bounds!.minX, geometry.bounds!.maxY))
        func place(_ p: GeoPoint) -> GeoPoint {
            let q = projection.forward(shifts && p.x < 0 ? GeoPoint(p.x + 360, p.y) : p)
            return GeoPoint((q.x - origin.x) * size, (q.y - origin.y) * size)
        }
        var made = Prepared(bucket: bucket, originU: origin.x, originV: origin.y, areas: nil, lines: nil, dots: [], points: 0)
        if !geometry.polygons.isEmpty {
            let path = CGMutablePath()
            for polygon in geometry.polygons {
                for (i, ring) in polygon.rings.enumerated() {
                    let reduced = Simplifier.reduce(ring, tolerance: 0.3, place: place)
                    if reduced.count < 3 {
                        // Smaller than a point at this zoom: a speck, so that it is not lost.
                        if i == 0, let p = reduced.first {
                            path.addRect(CGRect(x: p.x - 0.5, y: p.y - 0.5, width: 1, height: 1))
                        }
                        if i == 0 { break } else { continue }
                    }
                    path.addLines(between: reduced.map { CGPoint(x: $0.x, y: $0.y) })
                    path.closeSubpath()
                    made.points += reduced.count
                }
            }
            made.areas = path
        }
        if !geometry.lines.isEmpty {
            let path = CGMutablePath()
            for line in geometry.lines {
                let reduced = Simplifier.reduce(line, tolerance: 0.3, place: place)
                guard reduced.count >= 2 else { continue }
                path.addLines(between: reduced.map { CGPoint(x: $0.x, y: $0.y) })
                made.points += reduced.count
            }
            made.lines = path
        }
        if !geometry.points.isEmpty {
            var seen = Set<Int64>()
            for p in geometry.points {
                let q = place(p)
                let key = Int64(q.x.rounded()) << 32 | Int64(q.y.rounded()) & 0xFFFF_FFFF
                if seen.insert(key).inserted { made.dots.append(q) }
                if made.dots.count >= 20_000 { break }
            }
        }
        prepared[index] = made
        return made
    }

    private func drawItems(in context: CGContext, viewport: MapViewport) {
        guard !items.isEmpty else { return }
        let copies: [Int]
        if viewport.projection == .plane {
            copies = [0]
        } else {
            let visible = viewport.visiblePlane
            copies = Array((Int(visible.minX.rounded(.down)) - 1)...Int(visible.maxX.rounded(.down)))
        }
        context.setLineJoin(.round)
        context.setLineCap(.round)
        for index in items.indices {
            guard let p = prepare(index, viewport: viewport) else { continue }
            let color = theme.shape(items[index].colorIndex ?? index)
            let ratio = viewport.scale / pow(2, Double(p.bucket))
            for copy in copies {
                var transform = CGAffineTransform(a: ratio, b: 0, c: 0, d: ratio,
                                                  tx: (p.originU + Double(copy) - viewport.centerU) * viewport.scale + viewport.width / 2,
                                                  ty: (p.originV - viewport.centerV) * viewport.scale + viewport.height / 2)
                var drawnBox = CGRect.null
                if let areas = p.areas, let path = areas.copy(using: &transform) {
                    let box = path.boundingBoxOfPath
                    guard box.intersects(CGRect(x: -8, y: -8, width: viewport.width + 16, height: viewport.height + 16)) else { continue }
                    drawnBox = drawnBox.union(box)
                    context.addPath(path)
                    context.setFillColor(color.withAlphaComponent(theme.isDark ? 0.30 : 0.24).cgColor)
                    context.fillPath(using: .evenOdd)
                    context.addPath(path)
                    context.setStrokeColor(color.cgColor)
                    context.setLineWidth(1.75)
                    context.strokePath()
                }
                if let lines = p.lines, let path = lines.copy(using: &transform) {
                    drawnBox = drawnBox.union(path.boundingBoxOfPath)
                    context.addPath(path)
                    context.setStrokeColor(color.cgColor)
                    context.setLineWidth(2.5)
                    context.strokePath()
                }
                let radius: CGFloat = items[index].radius.map { CGFloat($0) } ?? (p.dots.count > 200 || items.count > 200 ? 2.5 : 4.5)
                for dot in p.dots {
                    let q = CGPoint(x: dot.x, y: dot.y).applying(transform)
                    guard q.x > -10, q.y > -10, q.x < viewport.width + 10, q.y < viewport.height + 10 else { continue }
                    marker(at: q, radius: radius, color: color, in: context)
                }
                // A shape that is only a few points across at this zoom gets a ring around
                // it: it is there, and this is where.
                if !drawnBox.isNull, max(drawnBox.width, drawnBox.height) < 7 {
                    let centre = CGPoint(x: drawnBox.midX, y: drawnBox.midY)
                    context.setStrokeColor(color.cgColor)
                    context.setLineWidth(1.5)
                    context.strokeEllipse(in: CGRect(x: centre.x - 9, y: centre.y - 9, width: 18, height: 18))
                }
            }
        }
    }

    private func marker(at point: CGPoint, radius: CGFloat, color: NSColor, in context: CGContext) {
        let rect = CGRect(x: point.x - radius, y: point.y - radius, width: 2 * radius, height: 2 * radius)
        context.setFillColor(color.cgColor)
        context.fillEllipse(in: rect)
        context.setStrokeColor((theme.isDark ? NSColor.black : NSColor.white).cgColor)
        context.setLineWidth(radius > 3 ? 1.5 : 0.75)
        context.strokeEllipse(in: rect)
    }

    // MARK: The items' own names

    /// The most names of items that are written at once.
    static let itemLabelLimit = 60

    /// Where an item's name belongs, in the view: at its point, or in the middle of its box. `nil` when it has no
    /// name or is not in the view. (The copy of the world nearest to the middle of the view.)
    private func anchor(of index: Int, in viewport: MapViewport) -> CGPoint? {
        guard items[index].label?.isEmpty == false, let bounds = items[index].geometry.bounds else { return nil }
        var position = items[index].geometry.points.first ?? bounds.center
        if extent?.shiftsWest == true, position.x < 0 { position.x += 360 }
        var q = viewport.view(of: position)
        if viewport.projection != .plane, viewport.scale > 0 { q.x -= ((q.x - viewport.width / 2) / viewport.scale).rounded() * viewport.scale }
        guard q.x >= 0, q.y >= 0, q.x <= viewport.width, q.y <= viewport.height else { return nil }
        return CGPoint(x: q.x, y: q.y)
    }

    /// The names of the items, each beside its point (or on its area) where no other name stands.
    private struct ItemLabel {
        var text: String
        var origin: CGPoint
        /// The room the name takes, and the room of the point it is beside (of the name once more for an area).
        var rect: CGRect
        var mark: CGRect
    }

    private static let itemLabelFont = NSFont.systemFont(ofSize: 11, weight: .medium)

    private func itemLabels(in viewport: MapViewport) -> [ItemLabel] {
        guard items.contains(where: { $0.label?.isEmpty == false }) else { return [] }
        let font = MapRenderer.itemLabelFont
        var found: [ItemLabel] = []
        var taken = [CGRect(x: viewport.width - 112, y: 0, width: 112, height: 38), CGRect(x: 0, y: viewport.height - 40, width: 150, height: 40)]
        var written = 0
        for index in items.indices {
            guard written < MapRenderer.itemLabelLimit, let anchor = anchor(of: index, in: viewport), let label = items[index].label else { continue }
            let text = label.count > 28 ? String(label.prefix(27)) + "…" : label
            let size = NSAttributedString(string: text, attributes: [.font: font]).size()
            let isPoint = items[index].geometry.polygons.isEmpty && items[index].geometry.lines.isEmpty
            let gap = CGFloat(items[index].radius ?? 4.5) + 4
            // Beside a point: to its right, else to its left; an area has its name in its middle.
            let places = isPoint
                ? [CGPoint(x: anchor.x + gap, y: anchor.y - size.height / 2), CGPoint(x: anchor.x - gap - size.width, y: anchor.y - size.height / 2)]
                : [CGPoint(x: anchor.x - size.width / 2, y: anchor.y - size.height / 2)]
            for origin in places {
                let rect = CGRect(origin: origin, size: size).insetBy(dx: -3, dy: -1)
                guard rect.minX >= 0, rect.maxX <= viewport.width, rect.minY >= 0, rect.maxY <= viewport.height, !taken.contains(where: { $0.intersects(rect) }) else { continue }
                taken.append(rect)
                written += 1
                let reach = gap - 2
                found.append(ItemLabel(text: text, origin: origin, rect: rect, mark: isPoint ? CGRect(x: anchor.x - reach, y: anchor.y - reach, width: 2 * reach, height: 2 * reach) : rect))
                break
            }
        }
        return found
    }

    private func drawItemLabels(_ labels: [ItemLabel]) {
        let font = MapRenderer.itemLabelFont
        for label in labels {
            NSAttributedString(string: label.text, attributes: [.font: font, .strokeColor: theme.halo, .strokeWidth: 28, .foregroundColor: theme.halo]).draw(at: label.origin)
            NSAttributedString(string: label.text, attributes: [.font: font, .foregroundColor: theme.text]).draw(at: label.origin)
        }
        drawnItemLabels = labels.count
    }
    /// How many names of items the last drawing wrote, for tests.
    public private(set) var drawnItemLabels = 0

    /// The name of the item whose point (or the middle of whose box) is nearest to a point of the view, within a
    /// few points of it; `nil` when there is none.
    public func label(near point: GeoPoint, in viewport: MapViewport, within reach: Double = 10) -> String? {
        var best: (distance: Double, label: String)?
        for index in items.indices {
            guard let anchor = anchor(of: index, in: viewport), let label = items[index].label else { continue }
            let distance = hypot(Double(anchor.x) - point.x, Double(anchor.y) - point.y)
            if distance <= max(reach, items[index].radius ?? 0), distance < (best?.distance ?? .infinity) { best = (distance, label) }
        }
        return best?.label
    }

    // MARK: Names

    private func drawLabels(in context: CGContext, viewport: MapViewport, around items: [CGRect] = []) {
        guard let map else { return }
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
        struct Candidate {
            var label: MapLabel
            var point: CGPoint
        }
        var candidates: [Candidate] = []
        for (copy, box) in worlds(in: viewport) {
            for label in map.labels where wanted(label) && box.contains(label.position) {
                let q = viewport.toView(GeoPoint(viewport.projection.forward(label.position).x + Double(copy), viewport.projection.forward(label.position).y))
                candidates.append(Candidate(label: label, point: CGPoint(x: q.x, y: q.y)))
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
        let corners = [CGRect(x: viewport.width - 112, y: 0, width: 112, height: 38),
                       CGRect(x: 0, y: viewport.height - 40, width: 150, height: 40),
                       CGRect(x: viewport.width - 150, y: viewport.height - 34, width: 150, height: 34)]
        var taken = corners + items
        let limit = 70 + taken.count
        for candidate in candidates {
            guard taken.count < limit else { break }
            let label = candidate.label
            let font: NSFont, color: NSColor
            var text = label.name
            switch label.kind {
            case .country:
                font = .systemFont(ofSize: 11, weight: .medium)
                color = theme.text
            case .state:
                font = .systemFont(ofSize: 10, weight: .regular)
                color = theme.secondaryText
                text = text.uppercased()
            case .place:
                font = .systemFont(ofSize: 10.5, weight: .regular)
                color = theme.text
            case .county:
                font = .systemFont(ofSize: 9, weight: .regular)
                color = theme.secondaryText
            }
            let key = "\(label.kind.rawValue)\(text)"
            let size: CGSize
            if let known = labelSizes[key] {
                size = known
            } else {
                size = NSAttributedString(string: text, attributes: [.font: font]).size()
                if labelSizes.count > 20_000 { labelSizes.removeAll() }
                labelSizes[key] = size
            }
            var rect: CGRect
            if label.kind == .place {
                rect = CGRect(x: candidate.point.x + 5, y: candidate.point.y - size.height / 2, width: size.width, height: size.height)
            } else {
                rect = CGRect(x: candidate.point.x - size.width / 2, y: candidate.point.y - size.height / 2, width: size.width, height: size.height)
            }
            let padded = rect.insetBy(dx: -4, dy: -1)
            guard padded.minX >= 0, padded.maxX <= viewport.width, padded.minY >= 0, padded.maxY <= viewport.height,
                  !taken.contains(where: { $0.intersects(padded) }) else { continue }
            if label.kind == .place {
                let dot = CGRect(x: candidate.point.x - 2, y: candidate.point.y - 2, width: 4, height: 4)
                context.setFillColor(theme.land.cgColor)
                context.fillEllipse(in: dot)
                context.setStrokeColor(theme.secondaryText.cgColor)
                context.setLineWidth(1)
                context.strokeEllipse(in: dot)
                rect.origin.x += 1
                taken.append(padded.union(dot.insetBy(dx: -2, dy: -2)))
            } else {
                taken.append(padded)
            }
            // The outline first, in the land's colour, so that the name reads across borders.
            NSAttributedString(string: text, attributes: [.font: font, .strokeColor: theme.halo, .strokeWidth: 28, .foregroundColor: theme.halo]).draw(at: rect.origin)
            NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color]).draw(at: rect.origin)
        }
    }

    // MARK: Scale and note

    private func box(_ rect: CGRect, in context: CGContext) {
        let path = CGPath(roundedRect: rect, cornerWidth: 5, cornerHeight: 5, transform: nil)
        context.addPath(path)
        context.setFillColor((theme.isDark ? NSColor(white: 0.12, alpha: 0.82) : NSColor(white: 1, alpha: 0.85)).cgColor)
        context.fillPath()
    }

    private func drawScale(in context: CGContext, viewport: MapViewport) {
        guard let scale = MapScale(metresPerPoint: viewport.metresPerPoint) else { return }
        let text = NSAttributedString(string: scale.label, attributes: [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: theme.text])
        let size = text.size()
        let x: CGFloat = 12, y = CGFloat(viewport.height) - 14
        box(CGRect(x: x - 6, y: y - size.height - 7, width: max(CGFloat(scale.points), size.width) + 12, height: size.height + 15), in: context)
        context.setStrokeColor(theme.text.cgColor)
        context.setLineWidth(1)
        let left = x + 0.5, right = (x + CGFloat(scale.points)).rounded() + 0.5
        context.move(to: CGPoint(x: left, y: y - 4))
        context.addLine(to: CGPoint(x: left, y: y + 0.5))
        context.addLine(to: CGPoint(x: right, y: y + 0.5))
        context.addLine(to: CGPoint(x: right, y: y - 4))
        context.strokePath()
        text.draw(at: CGPoint(x: x, y: y - size.height - 4))
    }

    private func drawNote(_ note: String, in context: CGContext, viewport: MapViewport) {
        let text = NSAttributedString(string: note, attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: theme.text])
        let size = text.size()
        let x = max(8, (CGFloat(viewport.width) - size.width) / 2), y: CGFloat = 20
        box(CGRect(x: x - 8, y: y - 4, width: size.width + 16, height: size.height + 8), in: context)
        text.draw(at: CGPoint(x: x, y: y))
    }

    // MARK: Words

    /// What the panel shows, in a sentence or two, for VoiceOver.
    public func spokenDescription() -> String {
        guard !items.isEmpty else { return "Map without a geometry" }
        var parts: [String] = []
        if items.count == 1 {
            parts.append((items[0].title.map { "\($0): " } ?? "") + GeometryLabel.spoken(items[0].geometry, placement: placement))
        } else {
            var kinds: [String: Int] = [:]
            for item in items { kinds[GeometryLabel.words(item.geometry.kind), default: 0] += 1 }
            let list = kinds.sorted { $0.key < $1.key }.map { GeometryLabel.counted($0.value, $0.key) }.joined(separator: ", ")
            parts.append("\(items.count) geometries: \(list)")
            if let b = extent?.bounds {
                parts.append("from \(GeometryLabel.position(GeoPoint(b.minX, b.minY), placement)) to \(GeometryLabel.position(GeoPoint(b.maxX, b.maxY), placement))")
            }
        }
        if let note { parts.append(note) } else { parts.append("shown on a map of the world") }
        return parts.joined(separator: ", ")
    }
}
