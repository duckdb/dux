// The words that stand beside a sketch: "POLYGON · 214 points", "MULTIPOLYGON · 3 parts",
// "POINT 4.90, 52.37", and the longer sentence for VoiceOver.
import Foundation

public enum GeometryLabel {
    /// The short label of a value.
    ///
    /// - A point: its coordinates, x then y.
    /// - A value with members: how many ("3 parts"), since that is what tells two apart.
    /// - A line or a polygon: how many points.
    /// - An empty value: "POLYGON EMPTY".
    public static func short(_ g: Geometry) -> String {
        let name = g.kind.rawValue
        if g.isEmpty { return "\(name) EMPTY" }
        switch g.kind {
        case .point:
            guard let p = g.points.first else { return "\(name) EMPTY" }
            return "\(name) \(coordinate(p.x)), \(coordinate(p.y))"
        case .lineString, .polygon:
            return "\(name) · \(counted(g.pointCount, "point"))"
        case .multiPoint, .multiLineString, .multiPolygon, .geometryCollection:
            return "\(name) · \(counted(g.partCount, "part"))"
        }
    }

    /// What a value could not be drawn for.
    public static func failure(_ error: Error) -> String {
        if let e = error as? GeometryError { return "Cannot draw: \(e.description)" }
        return "Cannot draw"
    }

    /// One sentence for VoiceOver: what it is, how large, where.
    public static func spoken(_ g: Geometry, placement: GeometryPlacement = .world) -> String {
        guard let b = g.bounds else { return "Empty \(words(g.kind))" }
        var parts: [String] = []
        switch g.kind {
        case .point:
            parts.append("Point at \(position(GeoPoint(b.minX, b.minY), placement))")
            return parts[0]
        case .lineString: parts.append("Line with \(counted(g.pointCount, "point"))")
        case .polygon: parts.append("Polygon with \(counted(g.pointCount, "point"))")
        default: parts.append("\(words(g.kind).prefix(1).uppercased() + words(g.kind).dropFirst()) with \(counted(g.partCount, "part")) and \(counted(g.pointCount, "point"))")
        }
        if g.holeCount > 0 { parts.append(counted(g.holeCount, "hole")) }
        parts.append("from \(position(GeoPoint(b.minX, b.minY), placement)) to \(position(GeoPoint(b.maxX, b.maxY), placement))")
        return parts.joined(separator: ", ")
    }

    public static func words(_ kind: GeometryKind) -> String {
        switch kind {
        case .point: return "point"
        case .lineString: return "line"
        case .polygon: return "polygon"
        case .multiPoint: return "multi-point"
        case .multiLineString: return "multi-line"
        case .multiPolygon: return "multi-polygon"
        case .geometryCollection: return "geometry collection"
        }
    }

    public static func position(_ p: GeoPoint, _ placement: GeometryPlacement) -> String {
        placement.isWorld ? MapReadout.geographic(longitude: p.x, latitude: p.y, decimals: 2) : "\(coordinate(p.x)), \(coordinate(p.y))"
    }

    /// "1 point", "214 points", "1,000,000 points".
    public static func counted(_ n: Int, _ noun: String) -> String {
        "\(grouped(n)) \(noun)\(n == 1 ? "" : "s")"
    }

    /// Digits in groups of three, the same in every locale (the label is data, not prose).
    public static func grouped(_ n: Int) -> String {
        let digits = Array(String(abs(n)))
        var out = ""
        for (i, d) in digits.enumerated() {
            if i > 0, (digits.count - i) % 3 == 0 { out.append(",") }
            out.append(d)
        }
        return n < 0 ? "-" + out : out
    }

    /// A coordinate for a label: two decimals for what could be degrees, one for hundreds
    /// and thousands, none for the large numbers of a projected system.
    public static func coordinate(_ v: Double) -> String {
        let magnitude = abs(v)
        let decimals = magnitude < 1000 ? 2 : (magnitude < 100_000 ? 1 : 0)
        var text = String(format: "%.\(decimals)f", v)
        if text.hasPrefix("-"), Double(text) == 0 { text.removeFirst() }
        return text
    }
}
