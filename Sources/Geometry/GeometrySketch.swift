// A geometry as a small picture: the outline that fits a grid cell or a thumbnail, in the
// picture's own coordinates, with no more points than the picture can show.
//
// The reduction is two steps. First every coordinate is moved to the picture and snapped to a
// quarter of a point; a coordinate that lands where the one before it landed is dropped. That
// is one pass with no memory beyond the output, and a ring of a million points leaves it with
// at most a few thousand. Then Douglas-Peucker with a tolerance of a third of a point takes
// out what lies on a line between its neighbours. An area smaller than a point becomes a dot,
// so that a country of a thousand islands still shows its islands.
//
// Measured on an Apple M-series laptop, release build, median of 9 (`geometry-check measure`
// prints these), for a picture of 40 by 18 points: a polygon of 214 points 2 µs; of 10,000
// points 32 µs; of 1,000,000 points 0.9 ms for the sketch, after 1.9 ms to read its 16 MB
// of WKB. At 200 by 120 points the million take 2.1 ms.
import Foundation

/// The extent of geometries, with the antimeridian taken into account.
public struct GeoExtent: Equatable, Sendable {
    public var bounds: GeoBounds
    /// Whether western longitudes are to be shown 360 degrees further east: the geometries
    /// lie on both sides of the antimeridian (Fiji, the Aleutians, a route across the
    /// Pacific) and are one shape there, not two at the edges of a world-wide box.
    public var shiftsWest: Bool

    public init(bounds: GeoBounds, shiftsWest: Bool = false) {
        self.bounds = bounds
        self.shiftsWest = shiftsWest
    }

    /// A coordinate in the frame of this extent.
    @inline(__always)
    public func place(_ p: GeoPoint) -> GeoPoint {
        shiftsWest && p.x < 0 ? GeoPoint(p.x + 360, p.y) : p
    }

    /// The extent of some geometries together; `nil` when all are empty.
    ///
    /// For geographic coordinates that span more than half the world, the longitudes are
    /// looked at once more: when nothing lies within a band of more than 180 degrees around
    /// the prime meridian, the short way round is across the antimeridian.
    public static func of(_ geometries: [Geometry], geographic: Bool) -> GeoExtent? {
        var box: GeoBounds?
        for g in geometries {
            guard let b = g.bounds else { continue }
            box = box?.union(b) ?? b
        }
        guard let bounds = box else { return nil }
        guard geographic, bounds.width > 180, bounds.minX >= -180.000001, bounds.maxX <= 180.000001 else { return GeoExtent(bounds: bounds) }
        var leastEast = Double.infinity, mostWest = -Double.infinity
        for g in geometries {
            g.forEachPoint { p in
                if p.x >= 0 { if p.x < leastEast { leastEast = p.x } } else if p.x > mostWest { mostWest = p.x }
            }
        }
        guard leastEast.isFinite, mostWest.isFinite, leastEast - mostWest > 180 else { return GeoExtent(bounds: bounds) }
        return GeoExtent(bounds: GeoBounds(minX: leastEast, minY: bounds.minY, maxX: mostWest + 360, maxY: bounds.maxY), shiftsWest: true)
    }
}

extension Geometry {
    public func extent(geographic: Bool) -> GeoExtent? { GeoExtent.of([self], geographic: geographic) }
}

public struct SketchOptions: Sendable {
    /// Room left free at each edge, for the stroke and a dot's radius.
    public var inset: Double = 2.5
    /// Whether the coordinates are longitude and latitude. Then a shape is drawn as wide as it
    /// is on the ground at its latitude (a degree of longitude is shorter than one of latitude
    /// away from the equator), and the antimeridian is handled.
    public var geographic = false
    /// How far, in points, the outline may be from the true one.
    public var tolerance = 0.35
    /// The most dots that are kept (a MULTIPOINT of a million members is a cloud, not a list).
    public var maxDots = 400

    public init(geographic: Bool = false) { self.geographic = geographic }
}

/// What to draw, in points, with y pointing down and the origin at the top left corner.
public struct GeometrySketch: Equatable, Sendable {
    public var width: Double
    public var height: Double
    public var dots: [GeoPoint] = []
    public var lines: [[GeoPoint]] = []
    /// Each area as its rings, the outer one first; to be filled with the even-odd rule.
    public var polygons: [[[GeoPoint]]] = []
    /// How many points are left to draw.
    public var pointCount: Int {
        dots.count + lines.reduce(0) { $0 + $1.count } + polygons.reduce(0) { $0 + $1.reduce(0) { $0 + $1.count } }
    }
    public var isEmpty: Bool { dots.isEmpty && lines.isEmpty && polygons.isEmpty }

    public init(width: Double, height: Double) {
        self.width = width
        self.height = height
    }

    /// The sketch of a geometry for a picture of `width` by `height` points. The aspect ratio
    /// of the shape is kept and the shape is centred. An empty geometry gives an empty sketch.
    public static func make(_ geometry: Geometry, width: Double, height: Double, options: SketchOptions = SketchOptions()) -> GeometrySketch {
        var sketch = GeometrySketch(width: width, height: height)
        guard width > 0, height > 0, let extent = geometry.extent(geographic: options.geographic) else { return sketch }
        let b = extent.bounds
        // A degree of longitude at the middle latitude, in degrees of latitude.
        var squeeze = 1.0
        if options.geographic {
            let middle = max(-89, min(89, (b.minY + b.maxY) / 2))
            squeeze = max(0.2, cos(middle * .pi / 180))
        }
        let roomX = max(1, width - 2 * options.inset), roomY = max(1, height - 2 * options.inset)
        let spanX = b.width * squeeze, spanY = b.height
        var scale = Double.infinity
        if spanX > 0 { scale = min(scale, roomX / spanX) }
        if spanY > 0 { scale = min(scale, roomY / spanY) }
        if !scale.isFinite { scale = 1 }
        let kx = scale * squeeze, ky = scale
        let ox = width / 2 - (b.minX + b.maxX) / 2 * kx
        let oy = height / 2 + (b.minY + b.maxY) / 2 * ky
        let shift = extent.shiftsWest
        @inline(__always) func place(_ p: GeoPoint) -> GeoPoint {
            let x = shift && p.x < 0 ? p.x + 360 : p.x
            return GeoPoint(x * kx + ox, oy - p.y * ky)
        }

        var dotCells = Set<Int64>()
        func dot(_ p: GeoPoint) {
            guard sketch.dots.count < options.maxDots else { return }
            let key = Int64((p.x * 2).rounded()) << 32 | Int64((p.y * 2).rounded()) & 0xFFFF_FFFF
            if dotCells.insert(key).inserted { sketch.dots.append(p) }
        }
        for p in geometry.points { dot(place(p)) }
        for line in geometry.lines {
            let reduced = Simplifier.reduce(line, tolerance: options.tolerance, place: place)
            if reduced.count >= 2 { sketch.lines.append(reduced) } else if let p = reduced.first { dot(p) }
        }
        for polygon in geometry.polygons {
            var rings: [[GeoPoint]] = []
            for (index, ring) in polygon.rings.enumerated() {
                let reduced = Simplifier.reduce(ring, tolerance: options.tolerance, place: place)
                if reduced.count >= 4 || (reduced.count == 3 && reduced.first != reduced.last) {
                    rings.append(reduced)
                } else if index == 0 {
                    // The area is smaller than a point: a dot where it is, and its holes with it.
                    if let p = reduced.first { dot(p) }
                    break
                }
            }
            if !rings.isEmpty { sketch.polygons.append(rings) }
        }
        return sketch
    }
}

/// Fewer points for the same picture.
public enum Simplifier {
    /// The grid coordinates are snapped to, in points.
    static let grid = 0.25

    /// Places every point, drops those that land on the one before, then takes out what is
    /// within `tolerance` of the line between its neighbours (Douglas-Peucker). The first and
    /// the last point stay, so a closed ring stays closed.
    public static func reduce(_ points: [GeoPoint], tolerance: Double, place: (GeoPoint) -> GeoPoint) -> [GeoPoint] {
        guard !points.isEmpty else { return [] }
        var snapped: [GeoPoint] = []
        snapped.reserveCapacity(min(points.count, 4096))
        var lastX = Double.nan, lastY = Double.nan
        let inverse = 1 / grid
        for p in points {
            let q = place(p)
            let x = (q.x * inverse).rounded() * grid, y = (q.y * inverse).rounded() * grid
            if x != lastX || y != lastY {
                snapped.append(GeoPoint(x, y))
                lastX = x
                lastY = y
            }
        }
        // A ring that closes keeps its closing point even when everything between collapsed.
        return douglasPeucker(snapped, tolerance: tolerance)
    }

    /// Douglas-Peucker without recursion (a ring of a million points must not need a stack
    /// of a million frames).
    public static func douglasPeucker(_ points: [GeoPoint], tolerance: Double) -> [GeoPoint] {
        guard points.count > 2, tolerance > 0 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack: [(Int, Int)] = [(0, points.count - 1)]
        let limit = tolerance * tolerance
        while let (first, last) = stack.popLast() {
            guard last > first + 1 else { continue }
            let a = points[first], b = points[last]
            let dx = b.x - a.x, dy = b.y - a.y
            let length = dx * dx + dy * dy
            var worst = -1.0, index = first
            for i in (first + 1)..<last {
                let p = points[i]
                var d: Double
                if length == 0 {
                    d = (p.x - a.x) * (p.x - a.x) + (p.y - a.y) * (p.y - a.y)
                } else {
                    // The distance to the segment, not to the line through it: a ring comes
                    // back to where it began.
                    let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / length))
                    let ex = a.x + t * dx - p.x, ey = a.y + t * dy - p.y
                    d = ex * ex + ey * ey
                }
                if d > worst {
                    worst = d
                    index = i
                }
            }
            if worst > limit {
                keep[index] = true
                stack.append((first, index))
                stack.append((index, last))
            }
        }
        var out: [GeoPoint] = []
        for i in points.indices where keep[i] { out.append(points[i]) }
        return out
    }
}
