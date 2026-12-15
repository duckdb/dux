// Well-known binary to a `Geometry`.
//
// This is how DuckDB hands a GEOMETRY value to a client: the cell of a vector of type
// DUCKDB_TYPE_GEOMETRY (40 in duckdb.h, "GEOMETRY type, WKB blob") is a string of bytes that
// is ISO WKB, little-endian as DuckDB 2.0.1 writes it: one byte of byte order, a 32-bit type
// (1 to 7, plus 1000 for Z, 2000 for M, 3000 for both), then counts and IEEE doubles.
// `ST_AsWKB(g)` and `g::BLOB` give the same bytes. An empty point is two NaN.
//
// Blobs that people keep in tables come from other writers too, so the reader also takes
// big-endian values and the "extended" form, EWKB (flags in the high bits of the type
// and an SRID after it). Curves and surfaces (types 8 and up) are reported as not drawn.
//
// Every count is held against the bytes that are left before anything is allocated, so a
// blob that claims a billion points costs nothing.
import Foundation

public enum WKBReader {
    /// Reads one value. Bytes after its end are ignored.
    public static func read(_ data: Data) throws -> Geometry {
        try data.withUnsafeBytes { try read($0) }
    }

    public static func read(_ bytes: [UInt8]) throws -> Geometry {
        try bytes.withUnsafeBytes { try read($0) }
    }

    public static func read(_ buffer: UnsafeRawBufferPointer) throws -> Geometry {
        var cursor = Cursor(buffer: buffer)
        var builder = GeometryBuilder()
        var srid: Int?
        let header = try cursor.header(&srid)
        guard let kind = GeometryKind(code: header.base) else { throw GeometryError.unsupported(typeName(header.base)) }
        let parts = try body(header, &cursor, &builder, &srid, depth: 0)
        return builder.finish(kind: kind, partCount: parts, srid: srid)
    }

    static func typeName(_ code: UInt32) -> String {
        switch code {
        case 8: return "CIRCULARSTRING"
        case 9: return "COMPOUNDCURVE"
        case 10: return "CURVEPOLYGON"
        case 11: return "MULTICURVE"
        case 12: return "MULTISURFACE"
        case 15: return "POLYHEDRALSURFACE"
        case 16: return "TIN"
        case 17: return "TRIANGLE"
        default: return "geometry type \(code)"
        }
    }

    struct Header {
        var base: UInt32
        var hasZ: Bool
        var hasM: Bool
        /// Bytes of one coordinate.
        var stride: Int { 16 + (hasZ ? 8 : 0) + (hasM ? 8 : 0) }
    }

    struct Cursor {
        let buffer: UnsafeRawBufferPointer
        var offset = 0
        var littleEndian = true

        var remaining: Int { buffer.count - offset }

        mutating func byte() throws -> UInt8 {
            guard remaining >= 1 else { throw GeometryError.truncated }
            defer { offset += 1 }
            return buffer[offset]
        }
        mutating func uint32() throws -> UInt32 {
            guard remaining >= 4 else { throw GeometryError.truncated }
            let raw = buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self)
            offset += 4
            return littleEndian ? UInt32(littleEndian: raw) : UInt32(bigEndian: raw)
        }
        @inline(__always)
        mutating func double() -> Double {
            let raw = buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self)
            offset += 8
            return Double(bitPattern: littleEndian ? UInt64(littleEndian: raw) : UInt64(bigEndian: raw))
        }
        /// A count of things that each need at least `least` bytes.
        mutating func count(least: Int) throws -> Int {
            let n = Int(try uint32())
            guard n <= remaining / max(1, least) else { throw GeometryError.truncated }
            return n
        }

        mutating func header(_ srid: inout Int?) throws -> Header {
            let start = offset
            let order = try byte()
            guard order <= 1 else { throw GeometryError.malformed(at: start) }
            littleEndian = order == 1
            var code = try uint32()
            var z = false, m = false
            // The extended form: flags in the three highest bits.
            if code & 0xE000_0000 != 0 {
                z = code & 0x8000_0000 != 0
                m = code & 0x4000_0000 != 0
                let hasSRID = code & 0x2000_0000 != 0
                code &= 0x1FFF_FFFF
                if hasSRID {
                    let value = try uint32()
                    if srid == nil, value != 0 { srid = Int(Int32(bitPattern: value)) }
                }
            }
            // The ISO form: thousands.
            if code >= 1000 {
                let dims = code / 1000
                guard dims <= 3 else { throw GeometryError.malformed(at: start) }
                if dims == 1 || dims == 3 { z = true }
                if dims == 2 || dims == 3 { m = true }
                code %= 1000
            }
            guard code >= 1 else { throw GeometryError.malformed(at: start) }
            return Header(base: code, hasZ: z, hasM: m)
        }
    }

    /// Reads `count` coordinates; those that are not numbers are left out.
    private static func coordinates(_ count: Int, _ header: Header, _ cursor: inout Cursor, _ builder: inout GeometryBuilder) throws -> [GeoPoint] {
        let stride = header.stride
        guard count <= cursor.remaining / stride else { throw GeometryError.truncated }
        var out: [GeoPoint] = []
        out.reserveCapacity(count)
        let skip = stride - 16
        for _ in 0..<count {
            let x = cursor.double()
            let y = cursor.double()
            cursor.offset += skip
            if try builder.see(x, y) { out.append(GeoPoint(x, y)) }
        }
        return out
    }

    /// Reads what follows a header and returns the number of members of that value.
    private static func body(_ header: Header, _ cursor: inout Cursor, _ builder: inout GeometryBuilder, _ srid: inout Int?, depth: Int) throws -> Int {
        guard depth <= GeometryLimits.maxDepth else { throw GeometryError.tooDeep }
        if header.hasZ { builder.hasZ = true }
        if header.hasM { builder.hasM = true }
        switch header.base {
        case 1:
            builder.points.append(contentsOf: try coordinates(1, header, &cursor, &builder))
            return 1
        case 2:
            let n = try cursor.count(least: header.stride)
            let line = try coordinates(n, header, &cursor, &builder)
            if !line.isEmpty { builder.lines.append(line) }
            return 1
        case 3:
            let ringCount = try cursor.count(least: 4)
            var rings: [[GeoPoint]] = []
            rings.reserveCapacity(ringCount)
            for _ in 0..<ringCount {
                let n = try cursor.count(least: header.stride)
                let ring = try coordinates(n, header, &cursor, &builder)
                // A hole without points is dropped; an outer ring without points keeps its
                // place only when nothing follows, which draws nothing.
                if !ring.isEmpty || rings.isEmpty { rings.append(ring) }
            }
            if let first = rings.first, !first.isEmpty { builder.polygons.append(GeoPolygon(rings: rings)) }
            return 1
        case 4, 5, 6, 7:
            // Each member is a value with a header of its own (nine bytes at the least).
            let members = try cursor.count(least: 9)
            for _ in 0..<members {
                let start = cursor.offset
                let outerOrder = cursor.littleEndian
                let member = try cursor.header(&srid)
                switch header.base {
                case 4: guard member.base == 1 else { throw GeometryError.malformed(at: start) }
                case 5: guard member.base == 2 else { throw GeometryError.malformed(at: start) }
                case 6: guard member.base == 3 else { throw GeometryError.malformed(at: start) }
                default: guard GeometryKind(code: member.base) != nil else { throw GeometryError.unsupported(typeName(member.base)) }
                }
                _ = try body(member, &cursor, &builder, &srid, depth: depth + 1)
                cursor.littleEndian = outerOrder
            }
            return members
        default:
            throw GeometryError.unsupported(typeName(header.base))
        }
    }
}

extension GeometryKind {
    /// The kind for a WKB type code without its dimension part.
    init?(code: UInt32) {
        switch code {
        case 1: self = .point
        case 2: self = .lineString
        case 3: self = .polygon
        case 4: self = .multiPoint
        case 5: self = .multiLineString
        case 6: self = .multiPolygon
        case 7: self = .geometryCollection
        default: return nil
        }
    }
}
