// A geometry value as plain numbers: what a GEOMETRY cell, a WKB blob or a WKT text holds,
// reduced to what can be drawn. Foundation only; nothing here knows DuckDB or a screen.
//
// The model is flat on purpose. A sketch in a grid cell and a shape on a map need three
// things: dots, open lines and filled areas with holes. So a MULTIPOLYGON inside a
// GEOMETRYCOLLECTION is not a tree here but polygons in one list; what the value was called,
// how many members it had and how many coordinates is kept beside them for the label.
import Foundation

/// A coordinate pair as the value has it: x then y (longitude then latitude where the
/// coordinates are geographic). Z and M are read past and not kept.
public struct GeoPoint: Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public init(_ x: Double, _ y: Double) {
        self.x = x
        self.y = y
    }
}

/// An axis-aligned box. A box of one point has no width and no height and is still a box.
public struct GeoBounds: Equatable, Sendable {
    public var minX: Double
    public var minY: Double
    public var maxX: Double
    public var maxY: Double

    public init(minX: Double, minY: Double, maxX: Double, maxY: Double) {
        self.minX = minX
        self.minY = minY
        self.maxX = maxX
        self.maxY = maxY
    }
    public init(_ p: GeoPoint) { self.init(minX: p.x, minY: p.y, maxX: p.x, maxY: p.y) }

    public var width: Double { maxX - minX }
    public var height: Double { maxY - minY }
    public var center: GeoPoint { GeoPoint((minX + maxX) / 2, (minY + maxY) / 2) }

    public mutating func add(_ p: GeoPoint) {
        if p.x < minX { minX = p.x }
        if p.x > maxX { maxX = p.x }
        if p.y < minY { minY = p.y }
        if p.y > maxY { maxY = p.y }
    }
    public mutating func add(_ other: GeoBounds) {
        if other.minX < minX { minX = other.minX }
        if other.maxX > maxX { maxX = other.maxX }
        if other.minY < minY { minY = other.minY }
        if other.maxY > maxY { maxY = other.maxY }
    }
    public func union(_ other: GeoBounds) -> GeoBounds {
        var b = self
        b.add(other)
        return b
    }
    public func intersects(_ other: GeoBounds) -> Bool {
        minX <= other.maxX && maxX >= other.minX && minY <= other.maxY && maxY >= other.minY
    }
    public func contains(_ p: GeoPoint) -> Bool {
        p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
    }
}

/// What a value says it is. The raw value is the word WKT uses.
public enum GeometryKind: String, Sendable, CaseIterable {
    case point = "POINT"
    case lineString = "LINESTRING"
    case polygon = "POLYGON"
    case multiPoint = "MULTIPOINT"
    case multiLineString = "MULTILINESTRING"
    case multiPolygon = "MULTIPOLYGON"
    case geometryCollection = "GEOMETRYCOLLECTION"

    /// Whether a value of this kind holds members rather than coordinates.
    public var isMulti: Bool {
        switch self {
        case .point, .lineString, .polygon: return false
        default: return true
        }
    }
}

/// An area: its outer ring first, then its holes. Rings are as the value has them, closed
/// (the first point again at the end) when the value closed them.
public struct GeoPolygon: Equatable, Sendable {
    public var rings: [[GeoPoint]]
    public init(rings: [[GeoPoint]]) { self.rings = rings }
    public var holeCount: Int { max(0, rings.count - 1) }
}

/// A geometry value, flattened.
public struct Geometry: Equatable, Sendable {
    /// What the value called itself, outermost.
    public var kind: GeometryKind
    /// Single positions: a POINT, the members of a MULTIPOINT, and those inside a collection.
    public var points: [GeoPoint]
    /// Open lines.
    public var lines: [[GeoPoint]]
    /// Areas with their holes.
    public var polygons: [GeoPolygon]
    /// How many members the outermost value has: 1 for a POINT, LINESTRING or POLYGON, the
    /// number of members of a MULTI value or a collection (an empty member counts).
    public var partCount: Int
    /// Every coordinate pair of the value, as written (the closing point of a ring counts).
    public var pointCount: Int
    /// The box around every finite coordinate; `nil` for an empty value.
    public var bounds: GeoBounds?
    /// Whether the coordinates carried a third (Z) or a measure (M) value, which were skipped.
    public var hasZ: Bool
    public var hasM: Bool
    /// The SRID an EWKB value or an "SRID=n;" text carried, if any.
    public var srid: Int?

    public init(kind: GeometryKind, points: [GeoPoint] = [], lines: [[GeoPoint]] = [], polygons: [GeoPolygon] = [],
                partCount: Int = 1, pointCount: Int? = nil, hasZ: Bool = false, hasM: Bool = false, srid: Int? = nil) {
        self.kind = kind
        self.points = points
        self.lines = lines
        self.polygons = polygons
        self.partCount = partCount
        self.hasZ = hasZ
        self.hasM = hasM
        self.srid = srid
        var count = points.count
        var box: GeoBounds?
        func take(_ ps: [GeoPoint]) {
            for p in ps {
                if box == nil { box = GeoBounds(p) } else { box!.add(p) }
            }
        }
        take(points)
        for line in lines { count += line.count; take(line) }
        for polygon in polygons { for ring in polygon.rings { count += ring.count; take(ring) } }
        self.pointCount = pointCount ?? count
        self.bounds = box
    }

    /// Nothing to draw: `POINT EMPTY`, a collection without members, or only coordinates
    /// that are not numbers.
    public var isEmpty: Bool { bounds == nil }

    /// How many holes all polygons have together.
    public var holeCount: Int { polygons.reduce(0) { $0 + $1.holeCount } }

    /// Visits every coordinate that is kept.
    public func forEachPoint(_ body: (GeoPoint) -> Void) {
        for p in points { body(p) }
        for line in lines { for p in line { body(p) } }
        for polygon in polygons { for ring in polygon.rings { for p in ring { body(p) } } }
    }

    /// The same geometry with every coordinate changed.
    public func mapPoints(_ transform: (GeoPoint) -> GeoPoint) -> Geometry {
        Geometry(kind: kind, points: points.map(transform), lines: lines.map { $0.map(transform) },
                 polygons: polygons.map { GeoPolygon(rings: $0.rings.map { $0.map(transform) }) },
                 partCount: partCount, pointCount: pointCount, hasZ: hasZ, hasM: hasM, srid: srid)
    }
}

/// Why a value could not be read. A reader throws one of these and never traps: the bytes
/// and the text are somebody else's.
public enum GeometryError: Error, Equatable, CustomStringConvertible {
    /// The bytes end before the value does.
    case truncated
    /// A geometry type this reader does not draw (a curve, a surface of triangles), by its code or word.
    case unsupported(String)
    /// Not WKB, or not WKT, at this offset.
    case malformed(at: Int)
    /// Nested deeper than any real value is.
    case tooDeep
    /// More coordinates than `GeometryLimits.maxPoints`.
    case tooLarge

    public var description: String {
        switch self {
        case .truncated: return "the value ends too early"
        case .unsupported(let what): return "\(what) is not drawn"
        case .malformed(let offset): return "not a geometry (at \(offset))"
        case .tooDeep: return "nested too deeply"
        case .tooLarge: return "too many points"
        }
    }
}

/// The bounds a reader keeps to, whatever the input says about itself.
public enum GeometryLimits {
    /// Collections inside collections: real data has one or two levels.
    public static let maxDepth = 32
    /// 50 million coordinate pairs are 800 MB as numbers; beyond that the value is not read.
    public static let maxPoints = 50_000_000
}

/// Builds a `Geometry` while a reader walks a value.
struct GeometryBuilder {
    var points: [GeoPoint] = []
    var lines: [[GeoPoint]] = []
    var polygons: [GeoPolygon] = []
    var pointCount = 0
    var bounds: GeoBounds?
    var hasZ = false
    var hasM = false

    /// Counts a coordinate and says whether it is a number to keep.
    @inline(__always)
    mutating func see(_ x: Double, _ y: Double) throws -> Bool {
        pointCount += 1
        if pointCount > GeometryLimits.maxPoints { throw GeometryError.tooLarge }
        guard x.isFinite, y.isFinite else { return false }
        if bounds == nil {
            bounds = GeoBounds(minX: x, minY: y, maxX: x, maxY: y)
        } else {
            if x < bounds!.minX { bounds!.minX = x }
            if x > bounds!.maxX { bounds!.maxX = x }
            if y < bounds!.minY { bounds!.minY = y }
            if y > bounds!.maxY { bounds!.maxY = y }
        }
        return true
    }

    func finish(kind: GeometryKind, partCount: Int, srid: Int?) -> Geometry {
        var g = Geometry(kind: kind, partCount: partCount, pointCount: pointCount, hasZ: hasZ, hasM: hasM, srid: srid)
        g.points = points
        g.lines = lines
        g.polygons = polygons
        g.bounds = bounds
        return g
    }
}
