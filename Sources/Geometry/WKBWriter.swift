// A `Geometry` as well-known binary (ISO, little-endian, two dimensions): what `WKBReader`
// reads back as the same shapes. For handing a shape of the app's own (a country of the map)
// to DuckDB as a value, and for tests.
import Foundation

public enum WKBWriter {
    public static func write(_ geometry: Geometry) -> Data {
        var out = [UInt8]()
        func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).littleEndian) { out.append(contentsOf: $0) } }
        func double(_ v: Double) { withUnsafeBytes(of: v.bitPattern.littleEndian) { out.append(contentsOf: $0) } }
        func header(_ code: Int) { out.append(1); u32(code) }
        func point(_ p: GeoPoint?) {
            header(1)
            double(p?.x ?? .nan)
            double(p?.y ?? .nan)
        }
        func line(_ l: [GeoPoint]) {
            header(2)
            u32(l.count)
            for p in l { double(p.x); double(p.y) }
        }
        func polygon(_ polygon: GeoPolygon?) {
            header(3)
            u32(polygon?.rings.count ?? 0)
            for ring in polygon?.rings ?? [] {
                u32(ring.count)
                for p in ring { double(p.x); double(p.y) }
            }
        }
        let kinds = (geometry.points.isEmpty ? 0 : 1) + (geometry.lines.isEmpty ? 0 : 1) + (geometry.polygons.isEmpty ? 0 : 1)
        switch geometry.kind {
        case .point where kinds <= 1 && geometry.points.count <= 1 && geometry.lines.isEmpty && geometry.polygons.isEmpty:
            point(geometry.points.first)
        case .lineString where kinds <= 1 && geometry.lines.count <= 1 && geometry.points.isEmpty && geometry.polygons.isEmpty:
            line(geometry.lines.first ?? [])
        case .polygon where kinds <= 1 && geometry.polygons.count <= 1 && geometry.points.isEmpty && geometry.lines.isEmpty:
            polygon(geometry.polygons.first)
        case .multiPoint where geometry.lines.isEmpty && geometry.polygons.isEmpty:
            header(4)
            u32(geometry.points.count)
            for p in geometry.points { point(p) }
        case .multiLineString where geometry.points.isEmpty && geometry.polygons.isEmpty:
            header(5)
            u32(geometry.lines.count)
            for l in geometry.lines { line(l) }
        case .multiPolygon where geometry.points.isEmpty && geometry.lines.isEmpty:
            header(6)
            u32(geometry.polygons.count)
            for p in geometry.polygons { polygon(p) }
        default:
            header(7)
            u32(geometry.points.count + geometry.lines.count + geometry.polygons.count)
            for p in geometry.points { point(p) }
            for l in geometry.lines { line(l) }
            for p in geometry.polygons { polygon(p) }
        }
        return Data(out)
    }
}
