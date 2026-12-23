// One map panel without a screen: the geometries it shows, where they are placed (on the
// world, or on a plane with a line that says why), the part of the map in view, and what the
// hands do to it: fit, pan, zoom, resize. Also its words: the read-out under a point and
// the sentence for a screen reader. A value; every step makes a new one.
//
// The Mac's panel keeps the same things in `MapRenderer` and `MapPanelView`; the rules here
// are theirs, so that a panel on another toolkit behaves the same.
import Foundation

/// A geometry to show on the map.
public struct MapItem: Equatable, Sendable {
    public var geometry: Geometry
    /// What it is, for a screen reader: a row's key, a name.
    public var title: String?
    /// A name written beside it on the map, where there is room, and read out under the pointer.
    public var label: String?
    /// For points: the radius of their dots; `nil`: the usual one.
    public var radius: Double?
    /// Which of the palette's colours it has; `nil`: the one of its place in the list.
    public var colorIndex: Int?
    public init(geometry: Geometry, title: String? = nil, label: String? = nil, radius: Double? = nil, colorIndex: Int? = nil) {
        self.geometry = geometry
        self.title = title
        self.label = label
        self.radius = radius
        self.colorIndex = colorIndex
    }
}

public struct MapSession: Equatable, Sendable {
    public private(set) var items: [MapItem]
    public private(set) var placement: GeometryPlacement
    /// The extent of all items, in their own coordinates (the antimeridian taken into account).
    public private(set) var extent: GeoExtent?
    /// Whether the app's map file is there: without it the shapes stand on a graticule, with a note.
    public var hasMap: Bool
    public private(set) var viewport: MapViewport
    /// Whether the view still shows what "zoom to fit" shows: then it keeps doing so when it is resized.
    public private(set) var followsFit = true

    /// The height a note takes at the top of the panel.
    public static let noteRoom = 34.0
    public static let noMapNote = "This build has no world map: shown on a grid of longitude and latitude."

    /// `crs` is the coordinate system of the column the geometries are from, as DuckDB gives it
    /// for the type (`nil` when the type has none).
    public init(items: [MapItem], crs: String? = nil, hasMap: Bool, width: Double = 640, height: Double = 420) {
        self.items = items
        self.hasMap = hasMap
        var box: GeoBounds?
        for item in items {
            if let b = item.geometry.bounds { box = box?.union(b) ?? b }
        }
        placement = GeometryPlacement.decide(crs: crs, srid: items.first?.geometry.srid, bounds: box)
        extent = GeoExtent.of(items.map(\.geometry), geographic: placement.isWorld)
        viewport = MapViewport(projection: placement.isWorld ? .mercator : .plane, width: width, height: height)
        viewport = fittedViewport(width: width, height: height)
    }

    /// The projection that suits the items: Mercator on the world, none on a plane.
    public var projection: MapProjection { placement.isWorld ? .mercator : .plane }

    /// The line that says why there is no map, when there is none.
    public var note: String? {
        if case .plane(let note) = placement { return note }
        // (A build without the map file: the graticule alone still says where the shape is.)
        if !hasMap, !items.isEmpty { return MapSession.noMapNote }
        return nil
    }

    /// A viewport of the given size that shows all items with a margin; the whole world (or a
    /// unit square) when there are none.
    public func fittedViewport(width: Double, height: Double) -> MapViewport {
        var viewport = MapViewport(projection: projection, width: width, height: height)
        if let extent {
            // (Under a note at the top the geometries are fitted into what is below it.)
            let room = note != nil && height > 140 ? MapSession.noteRoom : 0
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

    // MARK: What the hands do

    /// Back to all geometries with a margin.
    public func fitted() -> MapSession {
        var s = self
        s.viewport = fittedViewport(width: viewport.width, height: viewport.height)
        s.followsFit = true
        return s
    }

    /// The panel has another size: a fitted view is fitted again, a moved one keeps its middle and its zoom.
    public func resized(width: Double, height: Double) -> MapSession {
        var s = self
        s.viewport = followsFit ? fittedViewport(width: width, height: height) : viewport.resized(width: width, height: height)
        return s
    }

    /// Another part of the map. A step that changes nothing (zooming out of the whole world) leaves a fitted view fitted.
    public func moved(to new: MapViewport) -> MapSession {
        var v = new.resized(width: viewport.width, height: viewport.height)
        v.normalize()
        guard v != viewport else { return self }
        var s = self
        s.viewport = v
        s.followsFit = false
        return s
    }

    /// The map follows the pointer by a distance in points.
    public func panned(byX dx: Double, y dy: Double) -> MapSession { moved(to: viewport.panned(byX: dx, y: dy)) }

    /// Zooms by a factor, keeping what is under `anchor` (a point of the view; the middle when `nil`) where it is.
    public func zoomed(by factor: Double, around anchor: GeoPoint? = nil) -> MapSession { moved(to: viewport.zoomed(by: factor, around: anchor)) }

    // MARK: Words

    /// The coordinate under a point of the view, as fine as the zoom can tell apart.
    /// Over a shape that has a name: the name, then where it is.
    public func readout(at viewPoint: GeoPoint) -> String {
        let position = MapReadout.text(at: viewPoint, in: viewport)
        return label(near: viewPoint).map { $0 + "  ·  " + position } ?? position
    }

    /// Where an item's name belongs, in the view: at its point, or in the middle of its box. `nil` when it has no
    /// name or is not in the view. (The copy of the world nearest to the middle of the view.)
    public func labelAnchor(of index: Int) -> GeoPoint? {
        guard items[index].label?.isEmpty == false, let bounds = items[index].geometry.bounds else { return nil }
        var position = items[index].geometry.points.first ?? bounds.center
        if extent?.shiftsWest == true, position.x < 0 { position.x += 360 }
        var q = viewport.view(of: position)
        if viewport.projection != .plane, viewport.scale > 0 { q.x -= ((q.x - viewport.width / 2) / viewport.scale).rounded() * viewport.scale }
        guard q.x >= 0, q.y >= 0, q.x <= viewport.width, q.y <= viewport.height else { return nil }
        return q
    }

    /// The name of the item whose point (or the middle of whose box) is nearest to a point of the view, within a
    /// few points of it; `nil` when there is none.
    public func label(near point: GeoPoint, within reach: Double = 10) -> String? {
        var best: (distance: Double, label: String)?
        for index in items.indices {
            guard let label = items[index].label, let anchor = labelAnchor(of: index) else { continue }
            let distance = hypot(anchor.x - point.x, anchor.y - point.y)
            if distance <= max(reach, items[index].radius ?? 0), distance < (best?.distance ?? .infinity) { best = (distance, label) }
        }
        return best?.label
    }

    /// What the panel shows, in a sentence or two, for a screen reader.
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

    /// Where the view is, for a screen reader: its middle and the scale.
    public func spokenPosition() -> String {
        var value = "Centred on \(MapReadout.text(at: GeoPoint(viewport.width / 2, viewport.height / 2), in: viewport))"
        if let scale = MapScale(metresPerPoint: viewport.metresPerPoint) { value += ", \(scale.label) is \(Int(scale.points.rounded())) points" }
        return value
    }
}
