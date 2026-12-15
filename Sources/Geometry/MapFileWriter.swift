// Makes a map file (`MapFile.swift` has the format) from outlines: simplifies them for each
// level of the pyramid, cuts them into tiles, and writes the numbers small.
//
// Used when the map is built from its sources (`dux-map-build`, Sources/MapBuild), and by the tests,
// which write a small map and read it back. Nothing of the app calls it.
import Foundation

/// An outline to put on the map.
public struct MapSourceFeature: Sendable {
    public var layer: MapLayer
    /// The coarsest level of the pyramid that has it (small lakes and rivers come later).
    public var minLevel: Int
    /// For an area: its rings, outer rings clockwise and holes counter-clockwise as seen with
    /// north up (the order shapefiles have), each closed. For a line layer: its lines.
    public var rings: [[GeoPoint]]

    public init(layer: MapLayer, minLevel: Int = 0, rings: [[GeoPoint]]) {
        self.layer = layer
        self.minLevel = minLevel
        self.rings = rings
    }
}

public struct MapSource: Sendable {
    public var features: [MapSourceFeature] = []
    public var labels: [MapLabel] = []
    public var countries: [MapCountry] = []
    public var info = ""
    public init() {}
}

/// What a written map consists of, for judging its size.
public struct MapFileStatistics: Sendable {
    public struct Cell: Sendable {
        public var bytes = 0
        public var points = 0
    }
    /// Bytes and points of the tiles, by level and layer.
    public var tiles: [Int: [MapLayer: Cell]] = [:]
    public var tileCount = 0
    public var indexBytes = 0
    public var labelBytes = 0
    public var countryBytes = 0
    public var totalBytes = 0

    public func bytes(layer: MapLayer) -> Int { tiles.values.reduce(0) { $0 + ($1[layer]?.bytes ?? 0) } }
    public func bytes(level: Int) -> Int { (tiles[level] ?? [:]).values.reduce(0) { $0 + $1.bytes } }
}

struct ByteWriter {
    var bytes: [UInt8] = []
    mutating func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func u64(_ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { bytes.append(contentsOf: $0) } }
    mutating func varint(_ value: Int) {
        var v = UInt64(value)
        while v >= 0x80 {
            bytes.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        bytes.append(UInt8(v))
    }
    mutating func signed(_ value: Int) { varint((value << 1) ^ (value >> 63)) }
    mutating func text(_ s: String) {
        let utf8 = Array(s.utf8)
        varint(utf8.count)
        bytes.append(contentsOf: utf8)
    }
    /// Rings of whole numbers: the first point as it is, the others as differences.
    mutating func rings(_ rings: [[(Int, Int)]]) {
        varint(rings.count)
        for ring in rings {
            varint(ring.count)
            var x = 0, y = 0
            for p in ring {
                signed(p.0 - x)
                signed(p.1 - y)
                x = p.0
                y = p.1
            }
        }
    }
}

public struct MapFileWriter: Sendable {
    /// The levels of the pyramid that are written.
    public var levels = [1, 3, 5, 7]
    public var extent = 4096
    public var buffer = 64
    /// How far an outline of a level may be from its source, in steps of the level's grid.
    public var tolerance = 2.0
    /// An area smaller than this many steps is left out of a level.
    public var smallest = 2.0
    /// How true the countries' own shapes are, in degrees.
    public var countryTolerance = 0.02

    public init() {}

    public func write(_ source: MapSource) -> (data: Data, statistics: MapFileStatistics) {
        var stats = MapFileStatistics()
        var index = ByteWriter(), tiles = ByteWriter()
        for level in levels {
            let made = self.tiles(of: source, level: level)
            for key in made.keys.sorted(by: { ($0.y, $0.x) < ($1.y, $1.x) }) {
                let content = made[key]!
                var w = ByteWriter()
                let layers = content.keys.sorted { $0.rawValue < $1.rawValue }
                w.varint(layers.count)
                for layer in layers {
                    let before = w.bytes.count
                    w.bytes.append(layer.rawValue)
                    // One feature for the whole layer: areas are filled by winding, lines are lines.
                    w.varint(1)
                    w.rings(content[layer]!)
                    stats.tiles[level, default: [:]][layer, default: .init()].bytes += w.bytes.count - before
                    stats.tiles[level]![layer]!.points += content[layer]!.reduce(0) { $0 + $1.count }
                }
                index.u32(key.key)
                index.u32(UInt32(tiles.bytes.count))
                index.u32(UInt32(w.bytes.count))
                tiles.bytes.append(contentsOf: w.bytes)
                stats.tileCount += 1
            }
        }
        var labels = ByteWriter()
        labels.varint(source.labels.count)
        for label in source.labels {
            labels.bytes.append(label.kind.rawValue)
            labels.bytes.append(UInt8(max(0, min(255, label.level))))
            labels.signed(Int((label.position.x * 1e4).rounded()))
            labels.signed(Int((label.position.y * 1e4).rounded()))
            labels.text(label.name)
        }
        var countries = ByteWriter()
        countries.varint(source.countries.count)
        for country in source.countries {
            countries.text(country.name)
            countries.text(country.code2)
            countries.text(country.code3)
            var polygons: [[[(Int, Int)]]] = []
            for polygon in country.geometry.polygons {
                var rings: [[(Int, Int)]] = []
                for (i, ring) in polygon.rings.enumerated() {
                    let simple = Simplifier.douglasPeucker(ring, tolerance: countryTolerance)
                    var q: [(Int, Int)] = []
                    for p in simple {
                        let v = (Int((p.x * 1e4).rounded()), Int((p.y * 1e4).rounded()))
                        if q.last.map({ $0 != v }) ?? true { q.append(v) }
                    }
                    if q.count >= 4 { rings.append(q) } else if i == 0 { break }
                }
                if !rings.isEmpty { polygons.append(rings) }
            }
            countries.varint(polygons.count)
            for rings in polygons { countries.rings(rings) }
        }
        let info = Array(source.info.utf8)

        let sections: [(UInt32, [UInt8])] = [(1, index.bytes), (2, tiles.bytes), (3, labels.bytes), (4, countries.bytes), (5, info)]
        var out = ByteWriter()
        out.bytes.append(contentsOf: WorldMap.magic)
        out.u32(levels.reduce(UInt32(0)) { $0 | 1 << UInt32($1) })
        out.u32(UInt32(extent))
        out.u32(UInt32(buffer))
        out.u32(UInt32(sections.count))
        var offset = out.bytes.count + sections.count * 20
        for (kind, bytes) in sections {
            out.u32(kind)
            out.u64(UInt64(offset))
            out.u64(UInt64(bytes.count))
            offset += bytes.count
        }
        for (_, bytes) in sections { out.bytes.append(contentsOf: bytes) }
        stats.indexBytes = index.bytes.count
        stats.labelBytes = labels.bytes.count
        stats.countryBytes = countries.bytes.count
        stats.totalBytes = out.bytes.count
        return (Data(out.bytes), stats)
    }

    /// The tiles of one level: per tile and layer, rings on the tile's grid.
    func tiles(of source: MapSource, level: Int) -> [MapTileID: [MapLayer: [[(Int, Int)]]]] {
        let size = MapTileID.size(level: level)
        let step = size / Double(extent)
        let margin = Double(buffer) * step
        var out: [MapTileID: [MapLayer: [[(Int, Int)]]]] = [:]

        func emit(_ rings: [[GeoPoint]], _ layer: MapLayer, _ id: MapTileID) {
            let b = id.bounds
            for ring in rings {
                var q: [(Int, Int)] = []
                q.reserveCapacity(ring.count)
                for p in ring {
                    let v = (Int(((p.x - b.minX) / step).rounded()), Int(((b.maxY - p.y) / step).rounded()))
                    if q.last.map({ $0 != v }) ?? true { q.append(v) }
                }
                if layer.isArea {
                    if q.count > 1, q.first! == q.last! { q.removeLast() }
                    guard q.count >= 3 else { continue }
                } else {
                    guard q.count >= 2 else { continue }
                }
                out[id, default: [:]][layer, default: []].append(q)
            }
        }

        /// Cuts what is inside a tile of level `z` into the four below it, down to `level`.
        func descend(_ rings: [[GeoPoint]], _ layer: MapLayer, _ id: MapTileID) {
            if id.level == level {
                emit(rings, layer, id)
                return
            }
            for dy in 0...1 {
                for dx in 0...1 {
                    let child = MapTileID(level: id.level + 1, x: id.x * 2 + dx, y: id.y * 2 + dy)
                    var box = child.bounds
                    box.minX -= margin; box.minY -= margin; box.maxX += margin; box.maxY += margin
                    var inside: [[GeoPoint]] = []
                    for ring in rings {
                        if layer.isArea {
                            let clipped = Clipper.polygon(ring, to: box)
                            if clipped.count >= 3 { inside.append(clipped) }
                        } else {
                            inside.append(contentsOf: Clipper.line(ring, to: box))
                        }
                    }
                    if !inside.isEmpty { descend(inside, layer, child) }
                }
            }
        }

        for feature in source.features where feature.minLevel <= level {
            var rings: [[GeoPoint]] = []
            for ring in feature.rings {
                let simple = Simplifier.douglasPeucker(ring, tolerance: tolerance * step)
                guard var box = simple.first.map({ GeoBounds($0) }) else { continue }
                for p in simple { box.add(p) }
                if feature.layer.isArea {
                    guard simple.count >= 4, max(box.width, box.height) >= smallest * step else { continue }
                    // The ring as a cycle, without its closing point.
                    rings.append(simple.first == simple.last ? Array(simple.dropLast()) : simple)
                } else {
                    guard simple.count >= 2, max(box.width, box.height) >= step else { continue }
                    rings.append(simple)
                }
            }
            guard !rings.isEmpty else { continue }
            for x in 0...1 {
                let root = MapTileID(level: 0, x: x, y: 0)
                var box = root.bounds
                box.minX -= margin; box.minY -= margin; box.maxX += margin; box.maxY += margin
                var inside: [[GeoPoint]] = []
                for ring in rings {
                    if feature.layer.isArea {
                        let clipped = Clipper.polygon(ring, to: box)
                        if clipped.count >= 3 { inside.append(clipped) }
                    } else {
                        inside.append(contentsOf: Clipper.line(ring, to: box))
                    }
                }
                if !inside.isEmpty { descend(inside, feature.layer, root) }
            }
        }
        return out
    }
}

/// Cutting outlines to a box.
public enum Clipper {
    /// Sutherland-Hodgman: a ring (a cycle of points, not closed) cut to a box. Where a ring
    /// leaves and comes back, the result runs along the box's edge; a filled area is right,
    /// and whoever strokes it has to hide that edge (a tile's margin is for that).
    public static func polygon(_ ring: [GeoPoint], to box: GeoBounds) -> [GeoPoint] {
        guard ring.count >= 3 else { return [] }
        // Wholly inside is the common case deep in the pyramid.
        var allInside = true
        for p in ring where !box.contains(p) { allInside = false; break }
        if allInside { return ring }
        var points = ring
        for edge in 0..<4 {
            guard !points.isEmpty else { return [] }
            var out: [GeoPoint] = []
            out.reserveCapacity(points.count + 4)
            @inline(__always) func inside(_ p: GeoPoint) -> Bool {
                switch edge {
                case 0: return p.x >= box.minX
                case 1: return p.x <= box.maxX
                case 2: return p.y >= box.minY
                default: return p.y <= box.maxY
                }
            }
            @inline(__always) func cross(_ a: GeoPoint, _ b: GeoPoint) -> GeoPoint {
                switch edge {
                case 0: return GeoPoint(box.minX, a.y + (b.y - a.y) * (box.minX - a.x) / (b.x - a.x))
                case 1: return GeoPoint(box.maxX, a.y + (b.y - a.y) * (box.maxX - a.x) / (b.x - a.x))
                case 2: return GeoPoint(a.x + (b.x - a.x) * (box.minY - a.y) / (b.y - a.y), box.minY)
                default: return GeoPoint(a.x + (b.x - a.x) * (box.maxY - a.y) / (b.y - a.y), box.maxY)
                }
            }
            var previous = points[points.count - 1]
            var previousInside = inside(previous)
            for p in points {
                let pInside = inside(p)
                if pInside {
                    if !previousInside { out.append(cross(previous, p)) }
                    out.append(p)
                } else if previousInside {
                    out.append(cross(previous, p))
                }
                previous = p
                previousInside = pInside
            }
            points = out
        }
        return points.count >= 3 ? points : []
    }

    /// A line cut to a box: the pieces that are inside (Liang-Barsky, segment by segment).
    public static func line(_ line: [GeoPoint], to box: GeoBounds) -> [[GeoPoint]] {
        guard line.count >= 2 else { return [] }
        var allInside = true
        for p in line where !box.contains(p) { allInside = false; break }
        if allInside { return [line] }
        var pieces: [[GeoPoint]] = []
        var current: [GeoPoint] = []
        for i in 1..<line.count {
            let a = line[i - 1], b = line[i]
            let dx = b.x - a.x, dy = b.y - a.y
            var t0 = 0.0, t1 = 1.0
            var visible = true
            for (p, q) in [(-dx, a.x - box.minX), (dx, box.maxX - a.x), (-dy, a.y - box.minY), (dy, box.maxY - a.y)] {
                if p == 0 {
                    if q < 0 { visible = false; break }
                } else {
                    let r = q / p
                    if p < 0 {
                        if r > t1 { visible = false; break }
                        if r > t0 { t0 = r }
                    } else {
                        if r < t0 { visible = false; break }
                        if r < t1 { t1 = r }
                    }
                }
            }
            guard visible else {
                if current.count >= 2 { pieces.append(current) }
                current = []
                continue
            }
            let start = t0 > 0 ? GeoPoint(a.x + t0 * dx, a.y + t0 * dy) : a
            let end = t1 < 1 ? GeoPoint(a.x + t1 * dx, a.y + t1 * dy) : b
            if current.isEmpty || t0 > 0 {
                if current.count >= 2 { pieces.append(current) }
                current = [start]
            }
            current.append(end)
            if t1 < 1 {
                pieces.append(current)
                current = []
            }
        }
        if current.count >= 2 { pieces.append(current) }
        return pieces
    }
}
