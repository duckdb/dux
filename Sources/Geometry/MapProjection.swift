// Where a coordinate lands in a map view, and back: the projection, the part of the plane a
// view shows, the lines of the graticule, the scale bar and the words of the read-out.
// Numbers only; the view that draws with them is in GeometryViews.
//
// The projection of the world map is Web Mercator. Plain equirectangular (x = longitude,
// y = latitude) is simpler and shows the poles, but it is only true to shape at the equator:
// at Amsterdam's latitude everything is 1.6 times too wide, at Oslo's twice. The map is there
// to be zoomed into (a city, a county), where that is plainly wrong. Mercator keeps shapes
// right at every latitude and zoom and is what people know from every other map on a screen;
// its price is sizes that grow towards the poles and no poles at all (cut at ±85.05°).
// `MapProjection.equirectangular` stays available: it is the same code with another formula.
import Foundation

public enum MapProjection: Sendable, Equatable {
    /// Web Mercator on the unit square: longitude −180…180 is u 0…1, latitude 85.05…−85.05 is v 0…1.
    case mercator
    /// Plate carrée on the same u, with v 0…0.5 for latitude 90…−90.
    case equirectangular
    /// No projection: x is u, y is −v. For coordinates that are not longitude and latitude.
    case plane

    /// Mercator's limit: where the world is a square.
    public static let mercatorLimit = 85.0511287798066

    /// From a coordinate (longitude and latitude, or x and y) to the plane.
    @inline(__always)
    public func forward(_ p: GeoPoint) -> GeoPoint {
        switch self {
        case .mercator:
            let lat = max(-MapProjection.mercatorLimit, min(MapProjection.mercatorLimit, p.y)) * .pi / 180
            return GeoPoint(p.x / 360 + 0.5, 0.5 - log(tan(.pi / 4 + lat / 2)) / (2 * .pi))
        case .equirectangular:
            return GeoPoint(p.x / 360 + 0.5, (90 - p.y) / 360)
        case .plane:
            return GeoPoint(p.x, -p.y)
        }
    }

    /// From the plane back to a coordinate.
    public func inverse(_ q: GeoPoint) -> GeoPoint {
        switch self {
        case .mercator:
            return GeoPoint((q.x - 0.5) * 360, (2 * atan(exp((0.5 - q.y) * 2 * .pi)) - .pi / 2) * 180 / .pi)
        case .equirectangular:
            return GeoPoint((q.x - 0.5) * 360, 90 - q.y * 360)
        case .plane:
            return GeoPoint(q.x, -q.y)
        }
    }

    /// The height of the world in the plane (its width is 1); `nil` for a plane without end.
    public var worldHeight: Double? {
        switch self {
        case .mercator: return 1
        case .equirectangular: return 0.5
        case .plane: return nil
        }
    }

    /// The box in the plane of a box of coordinates.
    public func forward(_ b: GeoBounds) -> GeoBounds {
        let a = forward(GeoPoint(b.minX, b.maxY)), c = forward(GeoPoint(b.maxX, b.minY))
        return GeoBounds(minX: a.x, minY: a.y, maxX: c.x, maxY: c.y)
    }
}

/// The part of the plane that a view of some size shows. A value: every gesture makes a new
/// one from the old one.
public struct MapViewport: Equatable, Sendable {
    public var projection: MapProjection
    /// The view's size in points.
    public var width: Double
    public var height: Double
    /// The point of the plane at the middle of the view.
    public var centerU: Double
    public var centerV: Double
    /// Points per unit of the plane: for a world map, how wide the whole world is in points.
    public var scale: Double

    public init(projection: MapProjection, width: Double, height: Double, centerU: Double = 0.5, centerV: Double = 0.5, scale: Double = 512) {
        self.projection = projection
        self.width = max(1, width)
        self.height = max(1, height)
        self.centerU = centerU
        self.centerV = centerV
        self.scale = scale
        normalize()
    }

    /// The closest a world map zooms in: about half a metre to a point.
    public static let maxWorldScale = 8.0e7

    /// The scale at which the whole world just fits the view.
    public var minScale: Double {
        guard let worldHeight = projection.worldHeight else { return 1e-12 }
        return min(width, height / worldHeight)
    }
    public var maxScale: Double { projection.worldHeight == nil ? 1e15 : MapViewport.maxWorldScale }

    /// Keeps the scale within its limits and the world in the view: vertically the map does
    /// not leave the view, horizontally it goes round.
    public mutating func normalize() {
        if !scale.isFinite || scale <= 0 { scale = minScale }
        guard let worldHeight = projection.worldHeight else {
            scale = max(1e-12, min(maxScale, scale))
            return
        }
        scale = max(minScale, min(maxScale, scale))
        let half = height / 2 / scale
        if worldHeight <= 2 * half { centerV = worldHeight / 2 } else { centerV = max(half, min(worldHeight - half, centerV)) }
        // Round the world: the middle stays within one world, plus the one to the east that an
        // extent across the antimeridian uses.
        while centerU < 0 { centerU += 1 }
        while centerU >= 2 { centerU -= 1 }
    }

    /// From the plane to the view (y down).
    @inline(__always)
    public func toView(_ q: GeoPoint) -> GeoPoint {
        GeoPoint((q.x - centerU) * scale + width / 2, (q.y - centerV) * scale + height / 2)
    }
    public func toPlane(_ viewPoint: GeoPoint) -> GeoPoint {
        GeoPoint((viewPoint.x - width / 2) / scale + centerU, (viewPoint.y - height / 2) / scale + centerV)
    }
    /// A coordinate's place in the view.
    @inline(__always)
    public func view(of coordinate: GeoPoint) -> GeoPoint { toView(projection.forward(coordinate)) }
    /// The coordinate under a point of the view; longitudes are brought back to −180…180.
    public func coordinate(at viewPoint: GeoPoint) -> GeoPoint {
        var c = projection.inverse(toPlane(viewPoint))
        if projection != .plane {
            while c.x > 180 { c.x -= 360 }
            while c.x < -180 { c.x += 360 }
        }
        return c
    }

    /// What of the plane is in the view.
    public var visiblePlane: GeoBounds {
        let a = toPlane(GeoPoint(0, 0)), b = toPlane(GeoPoint(width, height))
        return GeoBounds(minX: a.x, minY: a.y, maxX: b.x, maxY: b.y)
    }

    /// Moves the map by a distance in points (what a drag does: the map follows the pointer).
    public func panned(byX dx: Double, y dy: Double) -> MapViewport {
        var v = self
        v.centerU -= dx / scale
        v.centerV -= dy / scale
        v.normalize()
        return v
    }

    /// Zooms by a factor, keeping what is under `anchor` (a point of the view) where it is.
    public func zoomed(by factor: Double, around anchor: GeoPoint? = nil) -> MapViewport {
        var v = self
        let anchor = anchor ?? GeoPoint(width / 2, height / 2)
        let fixed = toPlane(anchor)
        v.scale = max(minScale, min(maxScale, scale * factor))
        v.centerU = fixed.x - (anchor.x - width / 2) / v.scale
        v.centerV = fixed.y - (anchor.y - height / 2) / v.scale
        v.normalize()
        return v
    }

    public func resized(width: Double, height: Double) -> MapViewport {
        var v = self
        v.width = max(1, width)
        v.height = max(1, height)
        v.normalize()
        return v
    }

    /// The view that shows an extent with a margin around it: `margin` is the share of the
    /// view left free at each side. An extent without size (one point) is shown at
    /// `pointSpan` units of the plane's coordinates across (degrees on a world map).
    public func fitted(to extent: GeoExtent, margin: Double = 0.12, pointSpan: Double = 0.5) -> MapViewport {
        var v = self
        var b = extent.bounds
        if b.width == 0, b.height == 0 {
            let half = (projection == .plane ? max(1, abs(b.minX), abs(b.minY)) * 0.01 : pointSpan) / 2
            b = GeoBounds(minX: b.minX - half, minY: b.minY - half, maxX: b.maxX + half, maxY: b.maxY + half)
        }
        let box = projection.forward(b)
        let roomX = width * (1 - 2 * margin), roomY = height * (1 - 2 * margin)
        var s = Double.infinity
        if box.width > 0 { s = min(s, roomX / box.width) }
        if box.height > 0 { s = min(s, roomY / box.height) }
        v.scale = s.isFinite ? s : scale
        v.centerU = (box.minX + box.maxX) / 2
        v.centerV = (box.minY + box.maxY) / 2
        v.normalize()
        return v
    }

    /// Metres on the ground for one point of the view, at the latitude in the middle of the
    /// view; `nil` where the plane has no ground.
    public var metresPerPoint: Double? {
        let latitude = projection.inverse(GeoPoint(centerU, centerV)).y
        switch projection {
        case .mercator: return MapScale.equator * cos(latitude * .pi / 180) / scale
        case .equirectangular: return MapScale.equator / scale
        case .plane: return nil
        }
    }
}

/// The lines of a graticule (or of a plain grid) and their labels.
public struct Graticule: Equatable, Sendable {
    /// Degrees (or units) between two lines.
    public var step: Double
    /// The values that are in sight.
    public var xs: [Double]
    public var ys: [Double]

    /// Steps that are read easily as degrees.
    static let degreeSteps: [Double] = [45, 30, 15, 10, 5, 2, 1, 0.5, 0.25, 0.1, 0.05, 0.02, 0.01, 0.005, 0.002, 0.001]

    /// The step for a view: lines about `spacing` points apart.
    public static func step(unitsPerPoint: Double, spacing: Double = 110, degrees: Bool) -> Double {
        let wanted = unitsPerPoint * spacing
        if degrees {
            return degreeSteps.first { $0 <= wanted } ?? degreeSteps.last!
        }
        guard wanted > 0, wanted.isFinite else { return 1 }
        let power = pow(10, floor(log10(wanted)))
        let digit = wanted / power
        return (digit >= 5 ? 5 : (digit >= 2 ? 2 : 1)) * power
    }

    public init(viewport: MapViewport, spacing: Double = 110) {
        let a = viewport.projection.inverse(viewport.toPlane(GeoPoint(0, 0)))
        let b = viewport.projection.inverse(viewport.toPlane(GeoPoint(viewport.width, viewport.height)))
        let degrees = viewport.projection != .plane
        let unitsPerPoint = abs(b.x - a.x) / viewport.width
        let step = Graticule.step(unitsPerPoint: unitsPerPoint, spacing: spacing, degrees: degrees)
        self.step = step
        func values(_ low: Double, _ high: Double, limit: Double?) -> [Double] {
            var from = (min(low, high) / step).rounded(.down), to = (max(low, high) / step).rounded(.up)
            if to - from > 400 { to = from + 400 }
            var out: [Double] = []
            while from <= to {
                let v = from * step
                if limit == nil || abs(v) <= limit! + 1e-9 { out.append(v) }
                from += 1
            }
            return out
        }
        xs = values(a.x, b.x, limit: nil)
        ys = values(a.y, b.y, limit: degrees ? 90 : nil)
    }

    /// "10°E", "52.5°N", "0°"; for a plane the number.
    public static func label(_ value: Double, step: Double, axis: Axis, degrees: Bool) -> String {
        let decimals = step >= 1 ? 0 : min(4, Int((-log10(step)).rounded(.up)))
        guard degrees else {
            return abs(value) >= 1e6 || (abs(value) < 1e-3 && value != 0) ? String(format: "%g", value) : GeometryLabel.groupedDecimal(value, decimals: max(0, decimals))
        }
        var v = value
        if axis == .x {
            while v > 180 { v -= 360 }
            while v < -180 { v += 360 }
        }
        let number = String(format: "%.\(decimals)f", abs(v))
        if Double(number) == 0 { return "0°" }
        let letter = axis == .x ? (v < 0 ? "W" : "E") : (v < 0 ? "S" : "N")
        return "\(number)°\(letter)"
    }
    public enum Axis: Sendable { case x, y }
}

/// The scale bar: a round length and how long it is in the view.
public struct MapScale: Equatable, Sendable {
    /// The length of the equator in metres (WGS 84).
    public static let equator = 40_075_016.686
    public var metres: Double
    public var points: Double
    public var label: String

    /// The longest round length (1, 2 or 5 times a power of ten) that is no wider than `maxPoints`.
    public init?(metresPerPoint: Double?, maxPoints: Double = 120) {
        guard let m = metresPerPoint, m > 0, m.isFinite else { return nil }
        let wanted = m * maxPoints
        let power = pow(10, floor(log10(wanted)))
        let digit = wanted / power
        metres = (digit >= 5 ? 5 : (digit >= 2 ? 2 : 1)) * power
        points = metres / m
        label = MapScale.text(metres)
    }

    static func text(_ metres: Double) -> String {
        if metres >= 1000 { return "\(GeometryLabel.grouped(Int(metres / 1000))) km" }
        if metres >= 1 { return "\(Int(metres)) m" }
        return String(format: "%g m", metres)
    }
}

/// The words for the coordinate under the pointer.
public enum MapReadout {
    /// "52.3702° N, 4.8952° E": latitude first, as it is said.
    public static func geographic(longitude: Double, latitude: Double, decimals: Int) -> String {
        func part(_ v: Double, _ positive: String, _ negative: String) -> String {
            let number = String(format: "%.\(decimals)f", abs(v))
            return "\(number)° \(v < 0 && Double(number) != 0 ? negative : positive)"
        }
        return "\(part(latitude, "N", "S")), \(part(longitude, "E", "W"))"
    }

    /// How many decimals of a degree a view can tell apart: a point of the view is this fine.
    public static func decimals(degreesPerPoint: Double) -> Int {
        guard degreesPerPoint > 0, degreesPerPoint.isFinite else { return 2 }
        return max(1, min(6, Int((-log10(degreesPerPoint)).rounded(.up))))
    }

    /// The read-out for a point of a view.
    public static func text(at viewPoint: GeoPoint, in viewport: MapViewport) -> String {
        let c = viewport.coordinate(at: viewPoint)
        if viewport.projection == .plane {
            let perPoint = 1 / viewport.scale
            let decimals = perPoint >= 1 ? 0 : min(6, Int((-log10(perPoint)).rounded(.up)))
            return "x \(GeometryLabel.groupedDecimal(c.x, decimals: decimals))   y \(GeometryLabel.groupedDecimal(c.y, decimals: decimals))"
        }
        return geographic(longitude: c.x, latitude: c.y, decimals: decimals(degreesPerPoint: 360 / viewport.scale))
    }
}

extension GeometryLabel {
    /// "121,034.5": digits in groups before the point.
    public static func groupedDecimal(_ value: Double, decimals: Int) -> String {
        guard value.isFinite, abs(value) < 9e15 else { return String(format: "%g", value) }
        let text = String(format: "%.\(decimals)f", abs(value))
        let pieces = text.split(separator: ".", maxSplits: 1)
        var out = grouped(Int(pieces[0]) ?? 0)
        if pieces.count > 1 { out += "." + pieces[1] }
        return value < 0 && Double(text) != 0 ? "-" + out : out
    }
}
