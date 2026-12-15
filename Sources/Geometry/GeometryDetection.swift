// Which values are geometries, and what their coordinates mean.
//
// Three kinds of column can be drawn:
//
// 1. A GEOMETRY column. In DuckDB 2.0.1 the type is part of the core (no extension is loaded
//    for it), its values reach a client as WKB, and the type may carry a coordinate system:
//    `GEOMETRY('OGC:CRS84')`. The C API gives it per column (`duckdb_geometry_type_get_crs`),
//    SQL per value (`ST_CRS`), and the type's name has it in quotes. Without the spatial
//    extension DuckDB knows two systems by name, OGC:CRS84 and OGC:CRS83; any other
//    identifier ('EPSG:28992') is refused unless spatial is loaded (which knows 7,246) or the
//    definition is given in full as PROJJSON or WKT2, which is then the type's parameter.
// 2. A BLOB column whose values are WKB.
// 3. A text column whose values are WKT (or WKB written in hex, as other databases print it).
//
// For 2 and 3 nothing says so, and a wrong guess turns somebody's file hashes into "cannot
// draw". So the test is strict and is made on a sample of the column, not on one cell: every
// value of the sample that is not NULL has to look right from its first bytes AND read to
// its end, and there must be at least one.
import Foundation

/// How the values of a column are to be read.
public enum GeometryEncoding: String, Sendable, Equatable {
    case wkb
    case wkt
    /// WKB as hexadecimal text.
    case hexWKB
}

public enum GeometrySniffer {
    /// Whether these bytes begin like WKB and are long enough to be what they say. Cheap
    /// (looks at nine bytes or so); `WKBReader` has the last word.
    public static func looksLikeWKB(_ data: Data) -> Bool {
        data.withUnsafeBytes { looksLikeWKB($0) }
    }

    public static func looksLikeWKB(_ buffer: UnsafeRawBufferPointer) -> Bool {
        var cursor = WKBReader.Cursor(buffer: buffer)
        var srid: Int?
        guard let header = try? cursor.header(&srid), (1...7).contains(header.base) else { return false }
        switch header.base {
        case 1:
            // A point is exactly its header and its numbers.
            return cursor.remaining == header.stride
        default:
            guard let count = try? cursor.uint32() else { return false }
            let least = header.base == 2 ? header.stride : (header.base == 3 ? 4 : 9)
            // An empty value is its header and a zero, nothing else.
            if count == 0 { return cursor.remaining == 0 }
            return Int(count) <= cursor.remaining / least
        }
    }

    /// Whether a text begins like WKT: one of the seven words (after an optional SRID), then
    /// a parenthesis, EMPTY or a dimension. `WKTReader` has the last word.
    public static func looksLikeWKT(_ text: String) -> Bool {
        var rest = Substring(text.prefix(64)).drop { $0 == " " || $0 == "\n" || $0 == "\t" }
        if rest.count >= 5, rest.prefix(5).uppercased() == "SRID=" {
            guard let semicolon = rest.firstIndex(of: ";") else { return false }
            rest = rest[rest.index(after: semicolon)...].drop { $0 == " " }
        }
        let word = rest.prefix { $0.isLetter && $0.isASCII }.uppercased()
        var name = word
        for suffix in ["ZM", "Z", "M"] where name.count > suffix.count && name.hasSuffix(suffix) && GeometryKind(rawValue: String(name.dropLast(suffix.count))) != nil {
            name = String(name.dropLast(suffix.count))
            break
        }
        guard GeometryKind(rawValue: name) != nil else { return false }
        let after = rest.dropFirst(word.count).drop { $0 == " " }
        if after.first == "(" { return true }
        let next = after.prefix { $0.isLetter && $0.isASCII }.uppercased()
        return ["EMPTY", "Z", "M", "ZM"].contains(next)
    }

    /// The bytes of WKB written as hexadecimal digits, when the text is that; else `nil`.
    public static func bytes(ofHex text: String) -> [UInt8]? {
        let utf8 = Array(text.utf8)
        // The first byte is the byte order, 00 or 01; the shortest value has nine bytes.
        guard utf8.count >= 18, utf8.count % 2 == 0, utf8[0] == 0x30, utf8[1] == 0x30 || utf8[1] == 0x31 else { return nil }
        func nibble(_ c: UInt8) -> UInt8? {
            switch c {
            case 0x30...0x39: return c - 0x30
            case 0x41...0x46: return c - 0x41 + 10
            case 0x61...0x66: return c - 0x61 + 10
            default: return nil
            }
        }
        var out = [UInt8]()
        out.reserveCapacity(utf8.count / 2)
        var i = 0
        while i < utf8.count {
            guard let high = nibble(utf8[i]), let low = nibble(utf8[i + 1]) else { return nil }
            out.append(high << 4 | low)
            i += 2
        }
        return out
    }
}

/// One value of a sample of a column.
public enum GeometrySample: Sendable {
    case null
    case bytes(Data)
    case text(String)
}

/// What a column is, for drawing.
public struct GeometryColumn: Equatable, Sendable {
    public var encoding: GeometryEncoding
    /// The coordinate system the type carries (a GEOMETRY column's parameter), as DuckDB gives it.
    public var crs: String?

    public init(encoding: GeometryEncoding, crs: String? = nil) {
        self.encoding = encoding
        self.crs = crs
    }

    /// The most values of a sample that are looked at.
    public static let sampleSize = 32

    /// Decides for a column from the name of its type and, for blobs and text, a sample of
    /// its values (the first rows of the page are fine). `nil`: not a geometry column.
    ///
    /// - A type whose name is GEOMETRY, with or without a parameter: yes, read as `encoding`
    ///   (WKB when the engine hands the bytes, WKT when it hands DuckDB's text).
    /// - BLOB: yes when the sample has a value and every value in it reads as WKB.
    /// - VARCHAR: yes when the sample has a value and every value in it reads as WKT, or
    ///   every one as WKB in hex.
    public static func detect(typeName: String, samples: [GeometrySample] = [], geometryEncoding: GeometryEncoding = .wkb) -> GeometryColumn? {
        let type = typeName.trimmingCharacters(in: .whitespaces)
        let upper = type.uppercased()
        if upper == "GEOMETRY" || upper.hasPrefix("GEOMETRY(") {
            return GeometryColumn(encoding: geometryEncoding, crs: crs(inTypeName: type))
        }
        let values = samples.prefix(sampleSize).filter { if case .null = $0 { return false } else { return true } }
        guard !values.isEmpty else { return nil }
        if upper == "BLOB" || upper == "BYTEA" || upper == "VARBINARY" || upper == "BINARY" {
            for value in values {
                guard case .bytes(let data) = value, GeometrySniffer.looksLikeWKB(data), (try? WKBReader.read(data)) != nil else { return nil }
            }
            return GeometryColumn(encoding: .wkb)
        }
        if upper == "VARCHAR" || upper == "TEXT" || upper == "STRING" || upper.hasPrefix("VARCHAR(") {
            var texts: [String] = []
            for value in values {
                guard case .text(let text) = value else { return nil }
                texts.append(text)
            }
            if texts.allSatisfy({ GeometrySniffer.looksLikeWKT($0) && (try? WKTReader.read($0)) != nil }) {
                return GeometryColumn(encoding: .wkt)
            }
            if texts.allSatisfy({ text in
                guard let bytes = GeometrySniffer.bytes(ofHex: text) else { return false }
                return bytes.withUnsafeBytes { GeometrySniffer.looksLikeWKB($0) } && (try? WKBReader.read(bytes)) != nil
            }) {
                return GeometryColumn(encoding: .hexWKB)
            }
        }
        return nil
    }

    /// The parameter of "GEOMETRY('OGC:CRS84')", with SQL's doubled quotes undone.
    public static func crs(inTypeName typeName: String) -> String? {
        guard let open = typeName.firstIndex(of: "("), let close = typeName.lastIndex(of: ")"), open < close else { return nil }
        var inner = typeName[typeName.index(after: open)..<close].trimmingCharacters(in: .whitespaces)
        guard inner.count >= 2, inner.hasPrefix("'"), inner.hasSuffix("'") else { return inner.isEmpty ? nil : inner }
        inner = String(inner.dropFirst().dropLast()).replacingOccurrences(of: "''", with: "'")
        return inner.isEmpty ? nil : inner
    }

    /// Reads one value of the column. Throws `GeometryError`; never traps.
    public func read(_ sample: GeometrySample) throws -> Geometry? {
        switch (sample, encoding) {
        case (.null, _): return nil
        case (.bytes(let data), _): return try WKBReader.read(data)
        case (.text(let text), .wkt): return try WKTReader.read(text)
        case (.text(let text), .hexWKB), (.text(let text), .wkb):
            guard let bytes = GeometrySniffer.bytes(ofHex: text) else { throw GeometryError.malformed(at: 0) }
            return try WKBReader.read(bytes)
        }
    }
}

/// What a coordinate system is, as far as drawing cares: longitude and latitude, or not.
public enum CoordinateSystemKind: Equatable, Sendable {
    /// Nothing is said.
    case unknown
    /// Longitude and latitude in degrees on some ellipsoid. Which one is not looked at: the
    /// systems differ by metres to a few hundred metres, less than a line of this map.
    case geographic(name: String)
    /// Anything else: projected, engineering, or a definition that could not be read.
    case other(name: String)

    /// Authority codes of geographic systems that data is commonly in. (EPSG's own axis order
    /// for these is latitude first; data that says EPSG:4326 is, in files and in DuckDB with
    /// `geometry_always_xy`, almost always longitude first, and is drawn so.)
    static let geographicCodes: Set<String> = [
        "OGC:CRS84", "OGC:CRS83", "OGC:CRS27", "CRS84", "CRS:84", "WGS84", "WGS 84",
        "EPSG:4326", "EPSG:4269", "EPSG:4267", "EPSG:4258", "EPSG:4283", "EPSG:7844", "EPSG:4674", "EPSG:4617", "EPSG:4019", "EPSG:4979",
    ]

    /// Classifies what DuckDB gives as a type's coordinate system: an identifier
    /// ("OGC:CRS84", "EPSG:28992"), PROJJSON, or WKT.
    public init(crs: String?) {
        guard let text = crs?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            self = .unknown
            return
        }
        if text.hasPrefix("{") {
            guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] else {
                self = .other(name: "an unreadable definition")
                return
            }
            var name = object["name"] as? String ?? "unnamed"
            if let id = object["id"] as? [String: Any], let authority = id["authority"] as? String, let code = id["code"] {
                name = "\(authority):\(code)"
            }
            let type = object["type"] as? String ?? ""
            self = type == "GeographicCRS" ? .geographic(name: name) : .other(name: name)
            return
        }
        let upper = text.uppercased()
        if upper.hasPrefix("GEOGCRS") || upper.hasPrefix("GEOGCS") || upper.hasPrefix("GEOGRAPHICCRS") || upper.hasPrefix("GEODCRS") {
            self = .geographic(name: CoordinateSystemKind.name(inWKT: text) ?? "a geographic system")
            return
        }
        if upper.hasPrefix("PROJCRS") || upper.hasPrefix("PROJCS") || upper.hasPrefix("PROJECTEDCRS") || upper.hasPrefix("ENGCRS") || upper.hasPrefix("LOCAL_CS")
            || upper.hasPrefix("COMPOUNDCRS") || upper.hasPrefix("COMPD_CS") || upper.hasPrefix("BOUNDCRS") {
            self = .other(name: CoordinateSystemKind.name(inWKT: text) ?? "a projected system")
            return
        }
        self = CoordinateSystemKind.geographicCodes.contains(upper) ? .geographic(name: text) : .other(name: String(text.prefix(40)))
    }

    /// The SRID of an EWKB value or an "SRID=n;" text, read as an EPSG code.
    public init(srid: Int?) {
        guard let srid else {
            self = .unknown
            return
        }
        self.init(crs: "EPSG:\(srid)")
    }

    static func name(inWKT text: String) -> String? {
        guard let open = text.firstIndex(of: "\""), let close = text[text.index(after: open)...].firstIndex(of: "\"") else { return nil }
        return String(text[text.index(after: open)..<close].prefix(40))
    }
}

/// Where a geometry is shown: on the world, or by itself.
public enum GeometryPlacement: Equatable, Sendable {
    /// Longitude and latitude: on the map.
    case world
    /// Not on the map, with one line that says why.
    case plane(note: String)

    public var isWorld: Bool { self == .world }

    /// Longitudes a little beyond the antimeridian are data that was not wrapped, not another
    /// system; with a system that says "degrees" this far is taken.
    static let slack = 1e-6

    /// Decides from the coordinate system, if one is known, and the extent of the values.
    ///
    /// On the world: a geographic system, or none, with every coordinate inside ±180 and ±90.
    /// By itself: a system that is not geographic, or coordinates out of that range (metres of
    /// a projected system look like that). What cannot be told: a projected geometry without a
    /// system whose numbers happen to be small is taken for degrees.
    public static func decide(system: CoordinateSystemKind, bounds: GeoBounds?) -> GeometryPlacement {
        if case .other(let name) = system {
            return .plane(note: "The coordinate system (\(name)) is not longitude and latitude: shown without a map.")
        }
        guard let b = bounds else { return .world }
        var limitX = 180 + slack
        if case .geographic = system { limitX = 360 + slack }
        if b.minX < -limitX || b.maxX > limitX || b.minY < -90 - slack || b.maxY > 90 + slack || b.width > 360 + slack {
            return .plane(note: "The coordinates are not longitude and latitude (outside ±180 and ±90): shown without a map.")
        }
        return .world
    }

    public static func decide(crs: String?, srid: Int? = nil, bounds: GeoBounds?) -> GeometryPlacement {
        var system = CoordinateSystemKind(crs: crs)
        if system == .unknown { system = CoordinateSystemKind(srid: srid) }
        return decide(system: system, bounds: bounds)
    }
}
