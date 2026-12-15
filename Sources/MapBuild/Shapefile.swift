// Reads the shapefiles the map is built from: the shapes of a .shp and the table of its .dbf.
// Only what Natural Earth's files use (points, lines and polygons in two dimensions, text and
// numbers in UTF-8); a file that is anything else is refused, not guessed at. The files are
// data from a download: every length is held against the bytes that are there.
import Foundation
import Geometry

public struct ShapeRecord {
    /// The parts of the shape: the rings of a polygon, the lines of a polyline, one point.
    public var parts: [[GeoPoint]]
    public var attributes: [String: String]

    public func text(_ name: String) -> String { attributes[name] ?? attributes[name.lowercased()] ?? attributes[name.uppercased()] ?? "" }
    public func number(_ name: String) -> Double? { Double(text(name)) }
}

public enum ShapefileError: Error, CustomStringConvertible {
    case unreadable(String)
    public var description: String {
        switch self {
        case .unreadable(let what): return what
        }
    }
}

public enum Shapefile {
    /// The records of `<folder>/<name>/<name>.shp` and `.dbf`, as the archives unpack.
    public static func read(_ folder: URL, _ name: String) throws -> [ShapeRecord] {
        let base = folder.appendingPathComponent(name).appendingPathComponent(name)
        let shapes = try self.shapes(Data(contentsOf: base.appendingPathExtension("shp")), name: name)
        let rows = try self.table(Data(contentsOf: base.appendingPathExtension("dbf")), name: name)
        guard shapes.count == rows.count else { throw ShapefileError.unreadable("\(name): \(shapes.count) shapes but \(rows.count) rows") }
        return zip(shapes, rows).map { ShapeRecord(parts: $0, attributes: $1) }
    }

    public static func shapes(_ data: Data, name: String) throws -> [[[GeoPoint]]] {
        try data.withUnsafeBytes { bytes -> [[[GeoPoint]]] in
            func fail(_ what: String) -> ShapefileError { .unreadable("\(name).shp: \(what)") }
            func big(_ at: Int) throws -> Int {
                guard at + 4 <= bytes.count else { throw fail("cut short") }
                return Int(Int32(bigEndian: bytes.loadUnaligned(fromByteOffset: at, as: Int32.self)))
            }
            func little(_ at: Int) throws -> Int {
                guard at + 4 <= bytes.count else { throw fail("cut short") }
                return Int(Int32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: Int32.self)))
            }
            func double(_ at: Int) throws -> Double {
                guard at + 8 <= bytes.count else { throw fail("cut short") }
                return Double(bitPattern: UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self)))
            }
            guard bytes.count >= 100, try big(0) == 9994 else { throw fail("not a shapefile") }
            var out: [[[GeoPoint]]] = []
            var offset = 100
            while offset + 8 <= bytes.count {
                let length = try big(offset + 4) * 2
                let start = offset + 8
                guard length >= 4, start + length <= bytes.count else { throw fail("a record runs past the end") }
                let type = try little(start)
                switch type {
                case 0:
                    out.append([])
                case 1, 11, 21:
                    out.append([[GeoPoint(try double(start + 4), try double(start + 12))]])
                case 3, 5, 13, 15, 23, 25:
                    let partCount = try little(start + 36), pointCount = try little(start + 40)
                    let partsAt = start + 44, pointsAt = partsAt + 4 * partCount
                    guard partCount >= 0, pointCount >= 0, partCount <= length / 4, pointCount <= length / 16, pointsAt + 16 * pointCount <= start + length else {
                        throw fail("a record's counts do not fit it")
                    }
                    var parts: [[GeoPoint]] = []
                    for i in 0..<partCount {
                        let from = try little(partsAt + 4 * i)
                        let to = i + 1 < partCount ? try little(partsAt + 4 * (i + 1)) : pointCount
                        guard from >= 0, to >= from, to <= pointCount else { throw fail("a part is out of range") }
                        var points: [GeoPoint] = []
                        points.reserveCapacity(to - from)
                        for j in from..<to {
                            points.append(GeoPoint(try double(pointsAt + 16 * j), try double(pointsAt + 16 * j + 8)))
                        }
                        parts.append(points)
                    }
                    out.append(parts)
                default:
                    throw fail("shape type \(type) is not read")
                }
                offset = start + length
            }
            return out
        }
    }

    public static func table(_ data: Data, name: String) throws -> [[String: String]] {
        let bytes = [UInt8](data)
        func fail(_ what: String) -> ShapefileError { .unreadable("\(name).dbf: \(what)") }
        guard bytes.count >= 33 else { throw fail("cut short") }
        let rowCount = Int(bytes[4]) | Int(bytes[5]) << 8 | Int(bytes[6]) << 16 | Int(bytes[7]) << 24
        let headerLength = Int(bytes[8]) | Int(bytes[9]) << 8, rowLength = Int(bytes[10]) | Int(bytes[11]) << 8
        var fields: [(name: String, length: Int)] = []
        var at = 32
        while at + 32 <= bytes.count, bytes[at] != 0x0D {
            let raw = bytes[at..<at + 11].prefix { $0 != 0 }
            fields.append((String(decoding: raw, as: UTF8.self), Int(bytes[at + 16])))
            at += 32
        }
        guard rowLength > 0, headerLength >= at, fields.reduce(1, { $0 + $1.length }) <= rowLength,
              headerLength + rowCount * rowLength <= bytes.count + 1 else { throw fail("its header does not fit the file") }
        var rows: [[String: String]] = []
        rows.reserveCapacity(rowCount)
        for r in 0..<rowCount {
            var offset = headerLength + r * rowLength + 1
            var row: [String: String] = [:]
            for field in fields {
                guard offset + field.length <= bytes.count else { throw fail("cut short") }
                let value = String(decoding: bytes[offset..<offset + field.length], as: UTF8.self).trimmingCharacters(in: CharacterSet(charactersIn: " \0"))
                if !value.isEmpty { row[field.name] = value }
                offset += field.length
            }
            rows.append(row)
        }
        return rows
    }
}
