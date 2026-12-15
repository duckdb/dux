// Well-known text to a `Geometry`: "POLYGON ((0 0, 4 0, 4 4, 0 0), (1 1, 2 1, 1 2, 1 1))".
//
// For columns of text that hold geometries, and for a GEOMETRY cell that reached the reader
// as DuckDB's text of it. Takes what DuckDB, other databases and the usual libraries write: any case,
// "Z", "M" and "ZM" after the word, EMPTY, an "SRID=4326;" in front, and both spellings of a
// MULTIPOINT. A text that was cut (a page of a result carries the first 1,000 characters of a
// cell) does not parse and is reported as such: half a polygon is not drawn.
import Foundation

public enum WKTReader {
    public static func read(_ text: String) throws -> Geometry {
        var bytes = Array(text.utf8)
        bytes.append(0)   // strtod stops here
        return try bytes.withUnsafeBufferPointer { buffer in
            var parser = Parser(buffer: buffer, end: buffer.count - 1)
            return try parser.value()
        }
    }

    struct Parser {
        let buffer: UnsafeBufferPointer<UInt8>
        let end: Int
        var offset = 0
        var builder = GeometryBuilder()

        mutating func skipSpace() {
            while offset < end, buffer[offset] == 0x20 || (buffer[offset] >= 0x09 && buffer[offset] <= 0x0D) { offset += 1 }
        }

        /// A word of letters, in upper case; empty when there is none here.
        mutating func word() -> String {
            skipSpace()
            let start = offset
            while offset < end, isLetter(buffer[offset]) { offset += 1 }
            return String(decoding: UnsafeBufferPointer(rebasing: buffer[start..<offset]), as: UTF8.self).uppercased()
        }
        func isLetter(_ c: UInt8) -> Bool { (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A) }

        mutating func eat(_ c: UInt8) -> Bool {
            skipSpace()
            guard offset < end, buffer[offset] == c else { return false }
            offset += 1
            return true
        }
        mutating func expect(_ c: UInt8) throws {
            guard eat(c) else { throw offset >= end ? GeometryError.truncated : GeometryError.malformed(at: offset) }
        }

        mutating func number() throws -> Double {
            skipSpace()
            guard offset < end else { throw GeometryError.truncated }
            let c = buffer[offset]
            // What a coordinate begins with: a digit, a sign, a point, or the n and i of nan and inf.
            guard (c >= 0x30 && c <= 0x39) || c == 0x2D || c == 0x2B || c == 0x2E || c == 0x6E || c == 0x4E || c == 0x69 || c == 0x49 else {
                throw GeometryError.malformed(at: offset)
            }
            let start = buffer.baseAddress! + offset
            var stop: UnsafeMutablePointer<CChar>?
            let value = start.withMemoryRebound(to: CChar.self, capacity: end - offset + 1) { strtod($0, &stop) }
            let used = stop.map { UnsafeRawPointer($0) - UnsafeRawPointer(start) } ?? 0
            guard used > 0 else { throw GeometryError.malformed(at: offset) }
            offset += used
            return value
        }

        /// "x y", with the further numbers of Z and M read past. Appends when both are numbers.
        mutating func coordinate(into out: inout [GeoPoint], dimensions: Int) throws {
            let x = try number()
            let y = try number()
            var extra = 0
            while true {
                skipSpace()
                guard offset < end else { break }
                let c = buffer[offset]
                if c == 0x2C || c == 0x29 { break }   // , )
                _ = try number()
                extra += 1
                guard extra <= 2 else { throw GeometryError.malformed(at: offset) }
            }
            if extra > 0, dimensions == 2 { builder.hasZ = true }
            if try builder.see(x, y) { out.append(GeoPoint(x, y)) }
        }

        /// "(x y, x y, ...)" or EMPTY.
        mutating func sequence(dimensions: Int) throws -> [GeoPoint] {
            if try empty() { return [] }
            try expect(0x28)
            var out: [GeoPoint] = []
            repeat { try coordinate(into: &out, dimensions: dimensions) } while eat(0x2C)
            try expect(0x29)
            return out
        }

        /// Whether EMPTY stands here (and reads it).
        mutating func empty() throws -> Bool {
            skipSpace()
            let mark = offset
            if word() == "EMPTY" { return true }
            offset = mark
            return false
        }

        mutating func rings(dimensions: Int) throws {
            if try empty() { return }
            try expect(0x28)
            var rings: [[GeoPoint]] = []
            repeat {
                let ring = try sequence(dimensions: dimensions)
                if !ring.isEmpty || rings.isEmpty { rings.append(ring) }
            } while eat(0x2C)
            try expect(0x29)
            if let first = rings.first, !first.isEmpty { builder.polygons.append(GeoPolygon(rings: rings)) }
        }

        /// The whole text: an optional SRID, one value, nothing after it.
        mutating func value() throws -> Geometry {
            var srid: Int?
            skipSpace()
            let mark = offset
            if word() == "SRID", eat(0x3D) {
                let n = try number()
                guard n.isFinite, abs(n) < 1e9 else { throw GeometryError.malformed(at: offset) }
                try expect(0x3B)
                if n != 0 { srid = Int(n) }
            } else {
                offset = mark
            }
            let (kind, parts) = try tagged(depth: 0)
            skipSpace()
            guard offset >= end else { throw GeometryError.malformed(at: offset) }
            return builder.finish(kind: kind, partCount: parts, srid: srid)
        }

        /// A word and what belongs to it. Returns the kind and its number of members.
        mutating func tagged(depth: Int) throws -> (GeometryKind, Int) {
            guard depth <= GeometryLimits.maxDepth else { throw GeometryError.tooDeep }
            skipSpace()
            let start = offset
            var name = word()
            guard !name.isEmpty else { throw offset >= end ? GeometryError.truncated : GeometryError.malformed(at: start) }
            // "POINTZ" as one word, as some writers have it.
            var dimensions = 2
            for suffix in ["ZM", "Z", "M"] where name.count > suffix.count && name.hasSuffix(suffix) && GeometryKind(rawValue: String(name.dropLast(suffix.count))) != nil {
                name = String(name.dropLast(suffix.count))
                dimensions = 2 + suffix.count
                if suffix.contains("Z") { builder.hasZ = true }
                if suffix.contains("M") { builder.hasM = true }
                break
            }
            guard let kind = GeometryKind(rawValue: name) else {
                let known = ["CIRCULARSTRING", "COMPOUNDCURVE", "CURVEPOLYGON", "MULTICURVE", "MULTISURFACE", "POLYHEDRALSURFACE", "TIN", "TRIANGLE"]
                throw known.contains(name) ? GeometryError.unsupported(name) : GeometryError.malformed(at: start)
            }
            let mark = offset
            switch word() {
            case "Z": dimensions = 3; builder.hasZ = true
            case "M": dimensions = 3; builder.hasM = true
            case "ZM": dimensions = 4; builder.hasZ = true; builder.hasM = true
            default: offset = mark
            }
            switch kind {
            case .point:
                builder.points.append(contentsOf: try sequence(dimensions: dimensions))
                return (kind, 1)
            case .lineString:
                let line = try sequence(dimensions: dimensions)
                if !line.isEmpty { builder.lines.append(line) }
                return (kind, 1)
            case .polygon:
                try rings(dimensions: dimensions)
                return (kind, 1)
            case .multiPoint:
                if try empty() { return (kind, 0) }
                try expect(0x28)
                var count = 0
                repeat {
                    // "(1 2)" or "1 2", or EMPTY for a member.
                    if try empty() { count += 1; continue }
                    var one: [GeoPoint] = []
                    if eat(0x28) {
                        try coordinate(into: &one, dimensions: dimensions)
                        try expect(0x29)
                    } else {
                        try coordinate(into: &one, dimensions: dimensions)
                    }
                    builder.points.append(contentsOf: one)
                    count += 1
                } while eat(0x2C)
                try expect(0x29)
                return (kind, count)
            case .multiLineString:
                if try empty() { return (kind, 0) }
                try expect(0x28)
                var count = 0
                repeat {
                    let line = try sequence(dimensions: dimensions)
                    if !line.isEmpty { builder.lines.append(line) }
                    count += 1
                } while eat(0x2C)
                try expect(0x29)
                return (kind, count)
            case .multiPolygon:
                if try empty() { return (kind, 0) }
                try expect(0x28)
                var count = 0
                repeat {
                    try rings(dimensions: dimensions)
                    count += 1
                } while eat(0x2C)
                try expect(0x29)
                return (kind, count)
            case .geometryCollection:
                if try empty() { return (kind, 0) }
                try expect(0x28)
                var count = 0
                repeat {
                    _ = try tagged(depth: depth + 1)
                    count += 1
                } while eat(0x2C)
                try expect(0x29)
                return (kind, count)
            }
        }
    }
}
