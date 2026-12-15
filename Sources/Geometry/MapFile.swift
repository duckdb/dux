// The world map as one file: outlines in a pyramid of tiles, names, and the countries as
// shapes. Read here; written by `MapFileWriter` from Natural Earth (ThirdParty/natural-earth).
//
// Why a format of its own: the map has to be in the app (nothing is fetched to show a map),
// small, and cheap to draw at any zoom. So the outlines are cut into tiles, and each level of
// the pyramid is simplified to what its tiles can show. A view draws the tiles it sees at the
// level that suits its zoom and nothing else, whether it shows the world or a county.
//
// The pyramid. Level z cuts the world (longitude −180…180, latitude −90…90) into squares of
// 180/2^z degrees: 2 by 1 at level 0, 256 by 128 at level 7. A file has some of the levels
// (the app's has 1, 3, 5 and 7: every second one, which is two thirds of the size of all
// eight for outlines that are at most twice as fine as the zoom needs). Inside a tile a
// coordinate is a whole number on a grid of `extent` (4096) steps a side. Shapes are clipped
// to the tile plus a margin of `buffer` steps; a view clips each tile to its square, which
// hides the cut edges. Every level is made from the same source outlines, simplified to two
// steps of its grid, so a border never differs between two levels by more than that: under a
// point on screen at the zooms a level is used for.
//
// The bytes. Whole numbers are LEB128 varints, signed ones zigzag. A file is:
//
//   "DUXMAP" 0x01 0x00, then four u32 (little-endian): the levels (bit z set when level z is
//   there), extent, buffer, section count
//   per section: u32 kind, u64 offset, u64 length
//   section 1, the index: per tile u32 key (level << 26 | x << 13 | y), u32 offset in section 2, u32 length
//   section 2, the tiles. A tile: varint layer count; per layer: its id, varint feature count;
//     per feature: varint ring count, per ring: varint point count, then the points: the first
//     as x and y in steps from the tile's west and north edges, the others as differences
//   section 3, the names: varint count; per name: kind, first level, longitude and latitude in
//     1e-4 degrees, the text
//   section 4, the countries: varint count; per country: name, two- and three-letter code,
//     varint polygon count, per polygon rings as in a tile, in 1e-4 degrees
//   section 5, a text: where the data is from
//
// Nothing is compressed: the numbers are small already (about two bytes a point), the file is
// mapped, and a tile is decoded in microseconds when it first comes into view.
import Foundation

/// What a tile holds, in the order it is drawn.
public enum MapLayer: UInt8, Sendable, CaseIterable {
    /// The countries as areas: land, and with their outlines the coasts and the borders.
    case land = 1
    case lakes = 2
    case rivers = 3
    /// The borders of states and provinces, as lines.
    case admin1 = 4
    /// The borders of counties (the source has them for the United States), as lines.
    case admin2 = 5

    public var isArea: Bool { self == .land || self == .lakes }
}

public struct MapTileID: Hashable, Sendable {
    public var level: Int
    public var x: Int
    public var y: Int
    public init(level: Int, x: Int, y: Int) {
        self.level = level
        self.x = x
        self.y = y
    }
    var key: UInt32 { UInt32(level) << 26 | UInt32(x) << 13 | UInt32(y) }

    /// The side of a tile of a level, in degrees.
    public static func size(level: Int) -> Double { 180 / Double(1 << level) }
    /// The tile's square: x counts east from −180, y south from 90.
    public var bounds: GeoBounds {
        let s = MapTileID.size(level: level)
        return GeoBounds(minX: -180 + Double(x) * s, minY: 90 - Double(y + 1) * s, maxX: -180 + Double(x + 1) * s, maxY: 90 - Double(y) * s)
    }
}

/// One decoded tile: per layer its shapes, each a list of rings (areas) or of one line, in
/// longitude and latitude.
public struct MapTile: Sendable {
    public var id: MapTileID
    public var layers: [MapLayer: [[[GeoPoint]]]]
    public var pointCount: Int

    public init(id: MapTileID, layers: [MapLayer: [[[GeoPoint]]]], pointCount: Int) {
        self.id = id
        self.layers = layers
        self.pointCount = pointCount
    }
}

public struct MapLabel: Sendable, Equatable {
    public enum Kind: UInt8, Sendable { case country = 0, state = 1, place = 2, county = 3 }
    public var kind: Kind
    /// The first depth of zoom (`WorldMap.depth(pointsPerDegree:)`) at which the name is shown.
    public var level: Int
    public var position: GeoPoint
    public var name: String
    public init(kind: Kind, level: Int, position: GeoPoint, name: String) {
        self.kind = kind
        self.level = level
        self.position = position
        self.name = name
    }
}

public struct MapCountry: Sendable {
    public var name: String
    /// ISO 3166 codes where the source has them ("NL", "NLD"); else empty.
    public var code2: String
    public var code3: String
    /// The country as a geometry: a MULTIPOLYGON, true to about a kilometre.
    public var geometry: Geometry

    public init(name: String, code2: String, code3: String, geometry: Geometry) {
        self.name = name
        self.code2 = code2
        self.code3 = code3
        self.geometry = geometry
    }
}

public enum MapFileError: Error, Equatable {
    case notAMap
    case damaged
}

/// A byte reader that throws instead of trapping.
struct ByteReader {
    let buffer: UnsafeRawBufferPointer
    var offset: Int
    let end: Int

    init(_ buffer: UnsafeRawBufferPointer, from: Int = 0, length: Int? = nil) throws {
        self.buffer = buffer
        offset = from
        end = from + (length ?? buffer.count - from)
        guard from >= 0, end <= buffer.count, end >= from else { throw MapFileError.damaged }
    }
    mutating func byte() throws -> UInt8 {
        guard offset < end else { throw MapFileError.damaged }
        defer { offset += 1 }
        return buffer[offset]
    }
    mutating func u32() throws -> UInt32 {
        guard offset + 4 <= end else { throw MapFileError.damaged }
        defer { offset += 4 }
        return UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }
    mutating func u64() throws -> UInt64 {
        guard offset + 8 <= end else { throw MapFileError.damaged }
        defer { offset += 8 }
        return UInt64(littleEndian: buffer.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
    @inline(__always)
    mutating func varint() throws -> Int {
        var result: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard offset < end, shift < 64 else { throw MapFileError.damaged }
            let b = buffer[offset]
            offset += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { break }
            shift += 7
        }
        guard result <= UInt64(Int32.max) * 4 else { throw MapFileError.damaged }
        return Int(result)
    }
    @inline(__always)
    mutating func signed() throws -> Int {
        let v = try varint()
        return (v >> 1) ^ -(v & 1)
    }
    /// A count of things that take at least one byte each.
    mutating func count() throws -> Int {
        let n = try varint()
        guard n <= end - offset else { throw MapFileError.damaged }
        return n
    }
    mutating func text() throws -> String {
        let n = try count()
        defer { offset += n }
        return String(decoding: UnsafeRawBufferPointer(rebasing: buffer[offset..<offset + n]), as: UTF8.self)
    }
}

public final class WorldMap: @unchecked Sendable {
    static let magic: [UInt8] = [0x44, 0x55, 0x58, 0x4D, 0x41, 0x50, 0x01, 0x00]   // "DUXMAP", version 1

    private let data: Data
    /// The levels of the pyramid the file has, coarsest first.
    public let levels: [Int]
    public let extent: Int
    public let buffer: Int
    /// Where the data is from, as the file says it.
    public let info: String
    public let labels: [MapLabel]
    private let index: [UInt32: (offset: Int, length: Int)]
    private let tilesOffset: Int
    private let countriesRange: (offset: Int, length: Int)?
    private let lock = NSLock()
    private var decodedCountries: [MapCountry]?

    public var tileCount: Int { index.count }
    public var byteCount: Int { data.count }
    public var maxLevel: Int { levels.last ?? 0 }

    /// Opens a map file, mapped rather than read.
    public convenience init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url, options: .mappedIfSafe))
    }

    public init(data: Data) throws {
        self.data = data
        var levelBits: UInt32 = 0
        var extent = 0, buffer = 0
        var index: [UInt32: (offset: Int, length: Int)] = [:]
        var tilesOffset = 0, tilesLength = 0
        var labels: [MapLabel] = []
        var info = ""
        var countries: (offset: Int, length: Int)?
        try data.withUnsafeBytes { bytes in
            guard bytes.count >= 24, bytes.prefix(8).elementsEqual(WorldMap.magic) else { throw MapFileError.notAMap }
            var r = try ByteReader(bytes, from: 8)
            levelBits = try r.u32()
            extent = Int(try r.u32())
            buffer = Int(try r.u32())
            let sectionCount = Int(try r.u32())
            guard levelBits != 0, levelBits < 1 << 13, (256...65536).contains(extent), buffer >= 0, buffer <= extent, sectionCount <= 32 else { throw MapFileError.damaged }
            var sections: [UInt32: (Int, Int)] = [:]
            for _ in 0..<sectionCount {
                let kind = try r.u32()
                let offset = try r.u64(), length = try r.u64()
                guard offset <= UInt64(bytes.count), length <= UInt64(bytes.count) - offset else { throw MapFileError.damaged }
                sections[kind] = (Int(offset), Int(length))
            }
            if let (offset, length) = sections[2] { tilesOffset = offset; tilesLength = length }
            if let (offset, length) = sections[1] {
                guard length % 12 == 0 else { throw MapFileError.damaged }
                var ir = try ByteReader(bytes, from: offset, length: length)
                index.reserveCapacity(length / 12)
                for _ in 0..<(length / 12) {
                    let key = try ir.u32()
                    let o = Int(try ir.u32()), l = Int(try ir.u32())
                    guard o + l <= tilesLength else { throw MapFileError.damaged }
                    index[key] = (o, l)
                }
            }
            if let (offset, length) = sections[3] {
                var lr = try ByteReader(bytes, from: offset, length: length)
                let n = try lr.count()
                labels.reserveCapacity(n)
                for _ in 0..<n {
                    let kind = MapLabel.Kind(rawValue: try lr.byte()) ?? .place
                    let level = Int(try lr.byte())
                    let x = Double(try lr.signed()) / 1e4, y = Double(try lr.signed()) / 1e4
                    labels.append(MapLabel(kind: kind, level: level, position: GeoPoint(x, y), name: try lr.text()))
                }
            }
            countries = sections[4]
            if let (offset, length) = sections[5] {
                info = String(decoding: UnsafeRawBufferPointer(rebasing: bytes[offset..<offset + length]), as: UTF8.self)
            }
        }
        self.levels = (0..<13).filter { levelBits & (1 << UInt32($0)) != 0 }
        self.extent = extent
        self.buffer = buffer
        self.index = index
        self.tilesOffset = tilesOffset
        self.labels = labels
        self.info = info
        self.countriesRange = countries
    }

    /// The level to draw at for a zoom: the coarsest the file has whose tiles are no wider on
    /// screen than `maxTilePoints`, so that its grid and its simplification stay under a point;
    /// the finest when the zoom is deeper than that.
    public func level(pointsPerDegree: Double, maxTilePoints: Double = 1280) -> Int {
        levels.first { MapTileID.size(level: $0) * pointsPerDegree <= maxTilePoints } ?? maxLevel
    }

    /// How deep a zoom is, as a whole number that goes up by one when the zoom doubles: 0 for
    /// the world in a window, about 7 for a county. Names and small features say from which
    /// depth on they show. (It is the level of a pyramid without gaps whose tiles are drawn
    /// up to 640 points wide.)
    public static func depth(pointsPerDegree: Double) -> Int {
        guard pointsPerDegree > 0, pointsPerDegree.isFinite else { return 0 }
        return max(0, min(24, Int(log2(pointsPerDegree * 180 / 640).rounded(.up))))
    }

    public func hasTile(_ id: MapTileID) -> Bool { index[id.key] != nil }

    /// The tiles of a level that exist and touch a box of longitudes and latitudes. Longitudes
    /// beyond ±180 are not wrapped here: a view asks once for each copy of the world it shows.
    public func tiles(level: Int, touching box: GeoBounds) -> [MapTileID] {
        let z = max(0, min(12, level))
        let s = MapTileID.size(level: z)
        let columns = 2 << z, rows = 1 << z
        let x0 = max(0, Int(((box.minX + 180) / s).rounded(.down))), x1 = min(columns - 1, Int(((box.maxX + 180) / s).rounded(.down)))
        let y0 = max(0, Int(((90 - box.maxY) / s).rounded(.down))), y1 = min(rows - 1, Int(((90 - box.minY) / s).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return [] }
        var out: [MapTileID] = []
        for y in y0...y1 {
            for x in x0...x1 {
                let id = MapTileID(level: z, x: x, y: y)
                if index[id.key] != nil { out.append(id) }
            }
        }
        return out
    }

    /// Decodes a tile; `nil` when there is none (open sea) or its bytes are damaged.
    public func tile(_ id: MapTileID) -> MapTile? {
        guard let entry = index[id.key] else { return nil }
        return data.withUnsafeBytes { bytes -> MapTile? in
            guard var r = try? ByteReader(bytes, from: tilesOffset + entry.offset, length: entry.length) else { return nil }
            let b = id.bounds
            let step = MapTileID.size(level: id.level) / Double(extent)
            var tile = MapTile(id: id, layers: [:], pointCount: 0)
            do {
                let layerCount = try r.count()
                for _ in 0..<layerCount {
                    let layer = MapLayer(rawValue: try r.byte())
                    let featureCount = try r.count()
                    var features: [[[GeoPoint]]] = []
                    features.reserveCapacity(featureCount)
                    for _ in 0..<featureCount {
                        features.append(try WorldMap.rings(&r, originX: b.minX, originY: b.maxY, stepX: step, stepY: -step, counting: &tile.pointCount))
                    }
                    if let layer { tile.layers[layer, default: []].append(contentsOf: features) }
                }
            } catch {
                return nil
            }
            return tile
        }
    }

    static func rings(_ r: inout ByteReader, originX: Double, originY: Double, stepX: Double, stepY: Double, counting: inout Int) throws -> [[GeoPoint]] {
        let ringCount = try r.count()
        var rings: [[GeoPoint]] = []
        rings.reserveCapacity(ringCount)
        for _ in 0..<ringCount {
            let n = try r.count()
            var ring: [GeoPoint] = []
            ring.reserveCapacity(n)
            var x = 0, y = 0
            for _ in 0..<n {
                x += try r.signed()
                y += try r.signed()
                ring.append(GeoPoint(originX + Double(x) * stepX, originY + Double(y) * stepY))
            }
            counting += n
            rings.append(ring)
        }
        return rings
    }

    /// The countries, decoded once.
    public var countries: [MapCountry] {
        lock.lock()
        defer { lock.unlock() }
        if let decodedCountries { return decodedCountries }
        var out: [MapCountry] = []
        if let range = countriesRange {
            data.withUnsafeBytes { bytes in
                guard var r = try? ByteReader(bytes, from: range.offset, length: range.length) else { return }
                do {
                    let n = try r.count()
                    for _ in 0..<n {
                        let name = try r.text(), code2 = try r.text(), code3 = try r.text()
                        let polygonCount = try r.count()
                        var polygons: [GeoPolygon] = []
                        var points = 0
                        for _ in 0..<polygonCount {
                            polygons.append(GeoPolygon(rings: try WorldMap.rings(&r, originX: 0, originY: 0, stepX: 1e-4, stepY: 1e-4, counting: &points)))
                        }
                        out.append(MapCountry(name: name, code2: code2, code3: code3,
                                              geometry: Geometry(kind: .multiPolygon, polygons: polygons, partCount: polygons.count)))
                    }
                } catch {
                    out = []
                }
            }
        }
        decodedCountries = out
        return out
    }

    /// A country by its name or one of its codes, without regard to case.
    public func country(_ nameOrCode: String) -> MapCountry? {
        let wanted = nameOrCode.lowercased()
        return countries.first { $0.name.lowercased() == wanted || $0.code2.lowercased() == wanted || $0.code3.lowercased() == wanted }
    }
}
