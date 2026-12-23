// The geometry values of one result, as a grid needs them: which columns hold geometries,
// the sketch and the label of the cells that are shown, and which rows have their map open.
//
// Pages of a result carry text. The bytes of a geometry are asked for here, for the cells
// that are on screen and only for them (`ResultHandle.cellBytes`): a batch for the rows in
// sight with the values that are short, and the long ones one at a time. What is kept of a
// value is its sketch and its label, a few hundred bytes, by the row of the result
// (`ResultPage.rowID`), so that the same result in another order has them at once. The bytes
// themselves are let go as soon as the sketch is made.
import DuckDBEngine
import Foundation
import Geometry

@MainActor public final class GeometryCells {
    /// The size of the sketch in a cell, in points.
    public nonisolated static let sketchWidth = 40.0, sketchHeight = 18.0
    /// The most bytes of a value that a batch for the rows in sight carries.
    public nonisolated static let batchLimit = 256 << 10
    /// A value beyond this many bytes is said in words and not read.
    public nonisolated static let largestValue = 512 << 20
    /// The most rows one batch asks for.
    public nonisolated static let batchRows = 400
    /// Sketches kept before the store starts again.
    public nonisolated static let capacity = 20_000
    /// A map is this high when it opens, and between these when its edge is dragged.
    public nonisolated static let mapHeight = 240.0, mapHeightRange = 120.0...900.0

    private struct Key: Hashable {
        var rowID: Int
        var column: Int
    }

    private var handle: ResultHandle
    /// The columns that hold geometries, by their index.
    public private(set) var columns: [Int: GeometryColumn] = [:]
    /// BLOB and VARCHAR columns that have not been looked at.
    private var undecided: Set<Int> = []
    private var contents: [Key: GeometryCellContent] = [:]
    /// Wanted and not yet asked for: where each is in the handle.
    private var pending: [Key: Int] = [:]
    private var latestRow = 0
    private var inFlight = 0
    private var scheduled = false
    private var generation = 0
    /// The rows whose map is open, by the row of the result: of which column, and how high.
    private var maps: [Int: (column: Int, height: Double)] = [:]

    /// Called when cells have their sketches (the rows, as they lie in the handle), or with
    /// `nil` when any row may have changed (a column turned out to hold geometries, the
    /// order changed meanwhile).
    public var onChange: ((Range<Int>?) -> Void)?
    /// Which row of the result the row at a place of the handle is; `nil` while that is not
    /// known. A handle in the result's own order needs none.
    public var rowID: (Int) -> Int? = { $0 }

    // For the tests and the measurements.
    public private(set) var batchCount = 0
    public private(set) var bytesRead = 0

    public init(handle: ResultHandle) {
        self.handle = handle
        for (index, column) in handle.columns.enumerated() {
            let type = column.typeName.uppercased()
            if type == "GEOMETRY" {
                columns[index] = GeometryColumn(encoding: .wkb, crs: column.coordinateSystem)
            } else if type == "BLOB" || type == "VARCHAR" {
                undecided.insert(index)
            }
        }
    }

    /// The same result through another handle (sorted, filtered): sketches and open maps stay with their rows.
    public func show(_ handle: ResultHandle) {
        self.handle = handle
        generation += 1
        pending = [:]
        inFlight = 0
    }

    public func isGeometry(column: Int) -> Bool { columns[column] != nil }
    /// False for a result that has no geometry column and none that could turn out to be one.
    public var mayHaveGeometries: Bool { !columns.isEmpty || !undecided.isEmpty }

    // MARK: which columns

    /// Whether a text could be the beginning of a geometry: cheap, and only to decide whether
    /// a column is worth reading a sample of.
    nonisolated static func mayBeGeometry(text: String, isBlob: Bool) -> Bool {
        // (A BLOB's text is as DuckDB writes one: \x01\x01\x00… for little-endian WKB.)
        if isBlob { return text.hasPrefix("\\x00") || text.hasPrefix("\\x01") }
        let start = text.utf8.prefix(48)
        guard let first = start.first(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x09 }) else { return false }
        if first == UInt8(ascii: "0") { return text.utf8.count >= 18 && start.allSatisfy { ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x46) || ($0 >= 0x61 && $0 <= 0x66) } }
        let word = String(decoding: start, as: UTF8.self).trimmingCharacters(in: .whitespaces).uppercased()
        return ["POINT", "LINESTRING", "POLYGON", "MULTI", "GEOMETRYCOLLECTION", "SRID="].contains { word.hasPrefix($0) }
    }

    /// Looks at the BLOB and text columns once, when the first rows of the result are there:
    /// `text` gives the text of a cell of the first rows as the page has it (`.some(nil)` for
    /// NULL, `nil` when the row is not loaded). A column whose first value begins like a
    /// geometry has a sample of its values read and is one when every value of the sample is.
    public func examine(rowCount: Int, text: (_ row: Int, _ column: Int) -> String??) {
        guard !undecided.isEmpty else { return }
        let rows = min(rowCount, GeometryColumn.sampleSize)
        guard rows > 0, text(0, 0) != nil else { return }
        let candidates = undecided
        undecided = []
        for column in candidates.sorted() {
            let isBlob = handle.columns[column].typeName.uppercased() == "BLOB"
            var first: String?
            for row in 0..<rows {
                if case .some(.some(let value)) = text(row, column) { first = value; break }
            }
            guard let first, GeometryCells.mayBeGeometry(text: first, isBlob: isBlob) else { continue }
            let handle = self.handle, generation = self.generation
            Task { [weak self] in
                guard let cells = try? await handle.cellBytes(rows: 0..<rows, column: column, limit: 1 << 20) else { return }
                let detected: GeometryColumn? = await Task.detached {
                    var samples: [GeometrySample] = []
                    for cell in cells {
                        switch cell {
                        case .null: samples.append(.null)
                        case .bytes(let data): samples.append(isBlob ? .bytes(data) : .text(String(decoding: data, as: UTF8.self)))
                        // (Too long to read for a decision: the others decide.)
                        case .tooLarge: continue
                        }
                    }
                    return GeometryColumn.detect(typeName: isBlob ? "BLOB" : "VARCHAR", samples: samples)
                }.value
                guard let self, let detected, generation == self.generation || self.handle.columns.indices.contains(column) else { return }
                self.columns[column] = detected
                self.onChange?(nil)
            }
        }
    }

    // MARK: the cells

    /// What the cell shows, when it is known; `nil` while it is not (it is then asked for,
    /// and `onChange` says when it is there) and for a column that holds no geometries.
    /// Not for NULL cells: the page says those.
    public func content(row: Int, column: Int) -> GeometryCellContent? {
        guard columns[column] != nil, let id = rowID(row) else { return nil }
        let key = Key(rowID: id, column: column)
        if let known = contents[key] { return known }
        pending[key] = row
        latestRow = row
        schedule()
        return nil
    }

    /// The content of a cell if it is known, without asking for it.
    public func knownContent(row: Int, column: Int) -> GeometryCellContent? {
        guard let id = rowID(row) else { return nil }
        return contents[Key(rowID: id, column: column)]
    }

    private func schedule() {
        guard !scheduled else { return }
        scheduled = true
        // (After the cells of this pass over the rows have all asked: one batch for them.)
        Task { [weak self] in
            await Task.yield()
            self?.flush()
        }
    }

    private func flush() {
        scheduled = false
        guard inFlight < 2, !pending.isEmpty else { return }
        // The rows near the one asked for last: what was wanted far from it has scrolled away,
        // and is asked for again when it comes back.
        let near = pending.filter { abs($0.value - latestRow) <= GeometryCells.batchRows / 2 }
        pending = [:]
        for (column, keys) in Dictionary(grouping: near, by: { $0.key.column }) {
            guard let geometryColumn = columns[column], let low = keys.map(\.value).min(), let high = keys.map(\.value).max() else { continue }
            let rows = low..<(high + 1)
            inFlight += 1
            batchCount += 1
            let handle = self.handle, generation = self.generation
            Task { [weak self] in
                let read = try? await handle.cellBytes(rows: rows, column: column, limit: GeometryCells.batchLimit)
                // (A read that failed says so in its cells, once: they are not asked for again and again.)
                var made: [GeometryCellContent?] = read == nil ? Array(repeating: .failure("Cannot draw: the value could not be read"), count: rows.count) : []
                var count = 0
                if let read {
                    count = read.reduce(0) { if case .bytes(let data) = $1 { return $0 + data.count } else { return $0 } }
                    made = await Task.detached { read.map { GeometryCells.content(of: $0, column: geometryColumn) } }.value
                    // The long ones, one at a time, each let go before the next is read.
                    for (index, cell) in read.enumerated() {
                        guard case .tooLarge(let length) = cell, length <= GeometryCells.largestValue else { continue }
                        guard let self, generation == self.generation else { return }
                        guard let whole = try? await handle.cellBytes(rows: (rows.lowerBound + index)..<(rows.lowerBound + index + 1), column: column, limit: GeometryCells.largestValue).first else { continue }
                        count += length
                        made[index] = await Task.detached { GeometryCells.content(of: whole, column: geometryColumn) }.value
                    }
                }
                self?.arrived(made, rows: rows, column: column, bytes: count, generation: generation)
            }
        }
    }

    /// The sketch and the label of the bytes of a cell; `nil` for NULL.
    nonisolated static func content(of cell: CellBytes, column: GeometryColumn) -> GeometryCellContent? {
        switch cell {
        case .null: return nil
        case .tooLarge(let length):
            return .failure("Cannot draw: \(ByteCountFormatter.string(fromByteCount: Int64(length), countStyle: .file)) is more than is read for a cell")
        case .bytes(let data):
            let sample: GeometrySample = column.encoding == .wkb ? .bytes(data) : .text(String(decoding: data, as: UTF8.self))
            return GeometryCellContent.make(sample, column: column, width: sketchWidth, height: sketchHeight, keepsGeometry: false)
        }
    }

    private func arrived(_ made: [GeometryCellContent?], rows: Range<Int>, column: Int, bytes: Int, generation: Int) {
        guard generation == self.generation else { return }
        inFlight = max(0, inFlight - 1)
        bytesRead += bytes
        if contents.count > GeometryCells.capacity { contents = [:] }
        for (index, content) in made.enumerated() {
            guard let content, let id = rowID(rows.lowerBound + index) else { continue }
            contents[Key(rowID: id, column: column)] = content
        }
        if !made.isEmpty { onChange?(rows) }
        if !pending.isEmpty { schedule() }
    }

    // MARK: the whole value, for a map

    public enum ReadError: Error, Equatable {
        case tooLarge(byteCount: Int)
        case notAGeometry
    }

    /// The whole geometry of one cell; `nil` for NULL. Throws `GeometryError` for a value
    /// that cannot be read and `ReadError.tooLarge` for one beyond `largestValue`.
    public func geometry(row: Int, column: Int) async throws -> Geometry? {
        guard let geometryColumn = columns[column] else { throw ReadError.notAGeometry }
        guard let cell = try await handle.cellBytes(rows: row..<(row + 1), column: column, limit: GeometryCells.largestValue).first else { return nil }
        switch cell {
        case .null: return nil
        case .tooLarge(let length): throw ReadError.tooLarge(byteCount: length)
        case .bytes(let data):
            return try await Task.detached {
                try geometryColumn.read(geometryColumn.encoding == .wkb ? .bytes(data) : .text(String(decoding: data, as: UTF8.self)))
            }.value
        }
    }

    /// The geometries of a run of rows of one column, for a map of several: those that are
    /// there and can be read, each with where its row is in the handle. `skipped` counts the
    /// values that could not be read or are longer than `limit` bytes; NULLs and empty
    /// values are left out without counting.
    public func geometries(rows: Range<Int>, column: Int, limit: Int = 64 << 20) async throws -> (found: [(row: Int, geometry: Geometry)], skipped: Int) {
        guard let geometryColumn = columns[column] else { throw ReadError.notAGeometry }
        return try await GeometryCells.geometries(of: handle, rows: rows, column: column, as: geometryColumn, limit: limit)
    }

    /// The same of any result, for a map that is not a grid's (a map in an answer): the geometries of a run of
    /// rows of a column that is known to hold them.
    public nonisolated static func geometries(of handle: ResultHandle, rows: Range<Int>, column: Int, as geometryColumn: GeometryColumn,
                                              limit: Int = 64 << 20) async throws -> (found: [(row: Int, geometry: Geometry)], skipped: Int) {
        var found: [(row: Int, geometry: Geometry)] = []
        var skipped = 0
        var start = rows.lowerBound
        while start < rows.upperBound {
            let part = start..<min(rows.upperBound, start + GeometryCells.batchRows)
            // Short values together; a long one by itself, so that never more than one of them is held as bytes.
            let read = try await handle.cellBytes(rows: part, column: column, limit: GeometryCells.batchLimit)
            for (index, cell) in read.enumerated() {
                var bytes: Data?
                switch cell {
                case .null: continue
                case .bytes(let data): bytes = data
                case .tooLarge(let length):
                    guard length <= limit else { skipped += 1; continue }
                    if case .bytes(let data)? = try await handle.cellBytes(rows: (part.lowerBound + index)..<(part.lowerBound + index + 1), column: column, limit: limit).first { bytes = data }
                }
                guard let bytes else { skipped += 1; continue }
                let geometry = await Task.detached {
                    try? geometryColumn.read(geometryColumn.encoding == .wkb ? .bytes(bytes) : .text(String(decoding: bytes, as: UTF8.self)))
                }.value
                // (An empty value has nothing to draw, as NULL has not.)
                if let geometry { if !geometry.isEmpty { found.append((part.lowerBound + index, geometry)) } } else { skipped += 1 }
            }
            start = part.upperBound
        }
        return (found, skipped)
    }

    // MARK: open maps

    /// The column whose map is open in the row, and how high the map is.
    public func map(row: Int) -> (column: Int, height: Double)? {
        guard !maps.isEmpty, let id = rowID(row) else { return nil }
        return maps[id]
    }
    public func isMapOpen(_ cell: GridCell) -> Bool { map(row: cell.row)?.column == cell.column }
    public var hasOpenMaps: Bool { !maps.isEmpty }
    /// Whether the row of the result with this id has a map open.
    public func isMapOpen(rowID: Int) -> Bool { maps[rowID] != nil }
    /// The points all open maps add to the height of the rows.
    public var extraHeight: Double { maps.values.reduce(0) { $0 + $1.height } }

    /// Opens the map of a cell (closing the one of another cell of its row), or closes it.
    /// False when the row is not known yet.
    @discardableResult
    public func toggleMap(_ cell: GridCell) -> Bool {
        guard columns[cell.column] != nil, let id = rowID(cell.row) else { return false }
        if maps[id]?.column == cell.column { maps[id] = nil } else { maps[id] = (cell.column, maps[id]?.height ?? GeometryCells.mapHeight) }
        return true
    }

    public func setMapHeight(_ height: Double, row: Int) {
        guard let id = rowID(row), let open = maps[id] else { return }
        maps[id] = (open.column, min(max(height, GeometryCells.mapHeightRange.lowerBound), GeometryCells.mapHeightRange.upperBound))
    }
}
