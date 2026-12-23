// Maps of a conversation's results: a result's rows on the map of the world, in an answer. What is kept of
// it with the conversation, which columns say where a row is (a GEOMETRY column, or longitude and latitude as
// plain numbers), whether the values can be drawn, and the shapes a map panel draws. No drawing here: the
// Mac's panel (GeometryViews) and any other platform's draw the same `AskMapScene`.
//
// The rows are read from the result as it is kept, up to `AskMaps.maxRows`. Unlike a chart, a result that was
// cut at its row limit is still drawn, with a line that says so: the first thousand places say where things
// are, the first thousand rows of a chart say nothing about a sum.
import DuckDBEngine
import Foundation
import Geometry

/// What is kept of a result's map: the columns it is drawn from, and whether the map is shown.
public struct AskMap: Codable, Equatable, Sendable {
    /// The column that holds geometries; `nil` for a map of points from two numbers.
    public var geometry: String?
    /// The columns of longitude and latitude, when the points are plain numbers.
    public var longitude: String?
    public var latitude: String?
    /// The column whose text names each row's shape on the map.
    public var label: String?
    /// The column of numbers that sizes the points.
    public var size: String?
    public var isShown: Bool

    public init(geometry: String? = nil, longitude: String? = nil, latitude: String? = nil, label: String? = nil, size: String? = nil, isShown: Bool = true) {
        self.geometry = geometry
        self.longitude = longitude
        self.latitude = latitude
        self.label = label
        self.size = size
        self.isShown = isShown
    }
}

/// One row on the map.
public struct AskMapShape: Equatable, Sendable {
    public var geometry: Geometry
    /// Where its row is in the result.
    public var row: Int
    /// The text of the label column, when there is one and it is not NULL.
    public var label: String?
    /// For a point that is sized by a number: the radius of its dot, in points.
    public var radius: Double?
    /// Which of the chart palette's colours it has; `nil`: the one of its place in the list.
    public var colorIndex: Int?

    public init(geometry: Geometry, row: Int, label: String? = nil, radius: Double? = nil, colorIndex: Int? = nil) {
        self.geometry = geometry
        self.row = row
        self.label = label
        self.radius = radius
        self.colorIndex = colorIndex
    }
}

/// What a map panel is given: the shapes, the coordinate system of their column, and the lines that say what
/// is not on it.
public struct AskMapScene: Equatable, Sendable {
    public var shapes: [AskMapShape]
    /// The coordinate system of the geometry column's type as DuckDB gives it; `nil` when it has none, and for points from numbers.
    public var crs: String?
    /// On the world, or (coordinates that are not longitude and latitude) on a plane with a line that says why.
    public var placement: GeometryPlacement
    /// What the map is drawn from, in a few words: "5 polygons of geom", "12 points at lon, lat".
    public var summary: String
    /// What a person has to know about what is not drawn: rows beyond the limit, rows without a position.
    public var notes: [String]
    /// What a window of this map is called.
    public var title: String { "Map: " + summary }
}

public enum AskMaps {
    /// The most rows a map is drawn from.
    public static let maxRows = 5000
    /// The radius of a point that is sized by a number: from the smallest to the largest value.
    public static let radii = 3.0...12.0

    // MARK: what was asked for

    /// The columns a call of the `map` tool names. All optional: what is left out is looked for.
    public struct Request: Equatable, Sendable {
        public var geometry: String?
        public var longitude: String?
        public var latitude: String?
        public var label: String?
        public var size: String?

        public init(geometry: String? = nil, longitude: String? = nil, latitude: String? = nil, label: String? = nil, size: String? = nil) {
            self.geometry = geometry
            self.longitude = longitude
            self.latitude = latitude
            self.label = label
            self.size = size
        }

        /// From a tool call's arguments. (A model also writes the long words, and "auto" or nothing for "you choose".)
        public init(arguments: [String: String]) {
            func value(_ names: String...) -> String? {
                for name in names {
                    guard let text = arguments[name]?.trimmingCharacters(in: CharacterSet(charactersIn: " \n\t\"'")), !text.isEmpty,
                          !["auto", "null", "none"].contains(text.lowercased()) else { continue }
                    return text
                }
                return nil
            }
            self.init(geometry: value("geometry", "geom"), longitude: value("lon", "longitude", "lng", "x"), latitude: value("lat", "latitude", "y"),
                      label: value("label", "name"), size: value("size"))
        }

        /// As a tool call's arguments beside `sql`, for the step that is kept and replayed.
        public var arguments: [String: String] {
            var out: [String: String] = [:]
            if let geometry { out["geometry"] = geometry }
            if let longitude { out["lon"] = longitude }
            if let latitude { out["lat"] = latitude }
            if let label { out["label"] = label }
            if let size { out["size"] = size }
            return out
        }
        public var isEmpty: Bool { arguments.isEmpty }
    }

    // MARK: what can go wrong

    /// Why a result is not on a map. Each is one sentence for a person (`sentence`) and, for the model, what to
    /// do about it (`advice`).
    public enum Failure: Error, Equatable {
        case noRows
        /// Neither a geometry column nor a pair of longitude and latitude columns.
        case nothingToPlace
        /// A column the call names is not in the result.
        case noSuchColumn(String)
        /// The column that was named as the geometry holds something else.
        case notAGeometry(String)
        /// The column that was named as a longitude, a latitude or a size holds no numbers.
        case notNumbers(String)
        /// One of the pair is there and the other is not: the one that was found, and what is missing.
        case half(found: String, missing: String)
        /// The numbers are not degrees; `exchanged`: they would be with the two columns the other way round.
        case outOfRange(longitude: String, latitude: String, exchanged: Bool)
        /// Every value is NULL, empty or unreadable.
        case nothingDrawn(rows: Int)
        /// Values of one column that say they are in different coordinate systems.
        case mixedSystems([Int])

        public var sentence: String {
            switch self {
            case .noRows: return "No map was drawn: the statement returned no rows."
            case .nothingToPlace: return "No map was drawn: the result has no GEOMETRY column and no longitude and latitude columns."
            case .noSuchColumn(let name): return "No map was drawn: the result has no column called \(name)."
            case .notAGeometry(let name): return "No map was drawn: the column \(name) does not hold geometries."
            case .notNumbers(let name): return "No map was drawn: the column \(name) does not hold numbers."
            case .half(let found, let missing): return "No map was drawn: the result has \(found) and no \(missing) column to go with it."
            case .outOfRange(let longitude, let latitude, let exchanged):
                return exchanged ? "No map was drawn: \(longitude) and \(latitude) look exchanged (a latitude is between -90 and 90)."
                    : "No map was drawn: the values of \(longitude) and \(latitude) are not longitude and latitude (between -180 and 180, and between -90 and 90)."
            case .nothingDrawn(let rows): return "No map was drawn: none of the \(Words.count(rows)) \(rows == 1 ? "row has" : "rows have") a position that can be drawn."
            case .mixedSystems(let ids): return "No map was drawn: the geometries are in different coordinate systems (SRID \(ids.map(String.init).joined(separator: ", ")))."
            }
        }

        /// What the model can do about it.
        public var advice: String {
            switch self {
            case .noRows: return "Look at the data with run_query first, then call map with a statement that returns rows."
            case .nothingToPlace:
                return "A map needs a GEOMETRY column, or two number columns with the longitude and the latitude (name them with lon and lat). "
                    + "If the data has neither, say so in one sentence and show the rows."
            case .noSuchColumn, .notAGeometry, .notNumbers: return "Call map again with the same sql and a column of the result."
            case .half: return "Select both the longitude and the latitude, and call map again."
            case .outOfRange(let longitude, let latitude, let exchanged):
                return exchanged ? "Call map again with lon \(latitude) and lat \(longitude)."
                    : "If the numbers are in another unit or coordinate system, say so in one sentence and show the rows instead."
            case .nothingDrawn: return "Filter the rows that have a position (IS NOT NULL) and call map again, or say that the positions are missing."
            case .mixedSystems: return "Select the rows of one coordinate system and call map again."
            }
        }

        /// Whether the same statement with other arguments could still be drawn (the rows are of no use as they are).
        public var isOfTheCall: Bool {
            switch self {
            case .noSuchColumn, .notAGeometry, .notNumbers, .outOfRange(_, _, true): return true
            default: return false
            }
        }
    }

    // MARK: which columns

    /// The names a longitude and a latitude column go by, the more telling first.
    static let longitudeWords = ["longitude", "lon", "lng", "long"], latitudeWords = ["latitude", "lat"]
    /// A text column of one of these names labels the rows when the call names no label.
    static let labelWords = ["name", "label", "title"]

    /// A column's name as its words: "Pickup_Longitude" is ["pickup", "longitude"].
    static func words(of name: String) -> [String] {
        name.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber) }).map(String.init)
    }

    /// The pair of number columns that are a longitude and a latitude by their names: `longitude` and `latitude`, `lon`
    /// and `lat`, `lng`, `long`, also as a word of a longer name (`pickup_lon` with `pickup_lat`: the two must agree
    /// in their other words), and `x` with `y` when nothing else is. Of several pairs the first. One of the two
    /// alone is returned alone, for the sentence that says what is missing.
    public static func positionColumns(in columns: [ResultColumn]) -> (longitude: Int?, latitude: Int?) {
        func candidates(_ wanted: [String]) -> [(index: Int, rest: [String], rank: Int)] {
            columns.indices.compactMap { index in
                guard columns[index].typeClass == .number else { return nil }
                let words = words(of: columns[index].name)
                // ("PickupLongitude": the word at the end of a name without separators.)
                if let word = words.firstIndex(where: { wanted.contains($0) }) {
                    return (index, Array(words[..<word] + words[(word + 1)...]), wanted.firstIndex(of: words[word]) ?? 0)
                }
                if let last = words.last, let long = wanted.first, last.count > long.count, last.hasSuffix(long) {
                    return (index, Array(words.dropLast()) + [String(last.dropLast(long.count))], 0)
                }
                return nil
            }
        }
        let longitudes = candidates(longitudeWords), latitudes = candidates(latitudeWords)
        for longitude in longitudes {
            if let latitude = latitudes.first(where: { $0.rest == longitude.rest }) { return (longitude.index, latitude.index) }
        }
        if let longitude = longitudes.first, let latitude = latitudes.first { return (longitude.index, latitude.index) }
        func named(_ name: String) -> Int? { columns.firstIndex { $0.name.lowercased() == name && $0.typeClass == .number } }
        if let x = named("x"), let y = named("y") { return (x, y) }
        // ("long" alone is any long thing: not a longitude without its latitude.)
        return (longitudes.first { $0.rank < 3 }?.index, latitudes.first?.index)
    }

    /// The column a call names: as it is written, else without regard to case. (Of two of the same name, the first.)
    static func index(of name: String, in columns: [ResultColumn]) -> Int? {
        let bare = name.trimmingCharacters(in: CharacterSet(charactersIn: " \"`"))
        return columns.firstIndex { $0.name == bare } ?? columns.firstIndex { $0.name.lowercased() == bare.lowercased() }
    }

    static func isGeometryType(_ column: ResultColumn) -> Bool {
        let type = column.typeName.uppercased()
        return type == "GEOMETRY" || type.hasPrefix("GEOMETRY(")
    }

    /// How a column's values are read as geometries: a GEOMETRY column at once; a BLOB or a text column when a
    /// sample of its values is WKB or WKT (`GeometryColumn.detect`). `nil`: it holds something else.
    static func geometryColumn(_ index: Int, of handle: any ResultHandle) async -> GeometryColumn? {
        let column = handle.columns[index]
        if isGeometryType(column) { return GeometryColumn(encoding: .wkb, crs: column.coordinateSystem ?? GeometryColumn.crs(inTypeName: column.typeName)) }
        let type = column.typeName.uppercased()
        let isBlob = type == "BLOB"
        guard isBlob || type == "VARCHAR", handle.rowCount > 0,
              let cells = try? await handle.cellBytes(rows: 0..<min(handle.rowCount, GeometryColumn.sampleSize), column: index, limit: 1 << 20) else { return nil }
        var samples: [GeometrySample] = []
        for cell in cells {
            switch cell {
            case .null: samples.append(.null)
            case .bytes(let data): samples.append(isBlob ? .bytes(data) : .text(String(decoding: data, as: UTF8.self)))
            case .tooLarge: continue
            }
        }
        return GeometryColumn.detect(typeName: isBlob ? "BLOB" : "VARCHAR", samples: samples)
    }

    /// Decides what a result's map is drawn from: the columns the call names, and for what it leaves out, what the
    /// result has: its first GEOMETRY column; else a pair of longitude and latitude columns by their names; else a
    /// BLOB or text column whose values are WKB or WKT. Nothing of the rows is read but a sample of such a column.
    public static func plan(for handle: any ResultHandle, request: Request = Request()) async throws -> AskMap {
        let columns = handle.columns
        func named(_ name: String?) throws -> Int? {
            guard let name else { return nil }
            guard let index = index(of: name, in: columns) else { throw Failure.noSuchColumn(name) }
            return index
        }
        var map = AskMap()
        if let label = try named(request.label) {
            map.label = columns[label].name
        } else if let label = columns.firstIndex(where: { column in
            column.typeClass == .text && (labelWords.contains(column.name.lowercased()) || words(of: column.name).last == "name")
        }) {
            map.label = columns[label].name
        }
        if let size = try named(request.size) {
            guard columns[size].typeClass == .number else { throw Failure.notNumbers(columns[size].name) }
            map.size = columns[size].name
        }
        if let geometry = try named(request.geometry) {
            guard await geometryColumn(geometry, of: handle) != nil else { throw Failure.notAGeometry(columns[geometry].name) }
            map.geometry = columns[geometry].name
            return map
        }
        let found = positionColumns(in: columns)
        let longitude = try named(request.longitude), latitude = try named(request.latitude)
        if longitude != nil || latitude != nil {
            // (One of the two named: the other by its name.)
            guard let x = longitude ?? found.longitude else { throw Failure.half(found: "a latitude (\(columns[latitude!].name))", missing: "longitude") }
            guard let y = latitude ?? found.latitude else { throw Failure.half(found: "a longitude (\(columns[x].name))", missing: "latitude") }
            for index in [x, y] where columns[index].typeClass != .number && columns[index].typeClass != .text { throw Failure.notNumbers(columns[index].name) }
            map.longitude = columns[x].name
            map.latitude = columns[y].name
            return map
        }
        if let geometry = columns.firstIndex(where: isGeometryType) {
            map.geometry = columns[geometry].name
            return map
        }
        if let x = found.longitude, let y = found.latitude {
            map.longitude = columns[x].name
            map.latitude = columns[y].name
            return map
        }
        for index in columns.indices where ["BLOB", "VARCHAR"].contains(columns[index].typeName.uppercased()) && columns[index].name != map.label {
            if await geometryColumn(index, of: handle) != nil {
                map.geometry = columns[index].name
                return map
            }
        }
        if let x = found.longitude { throw Failure.half(found: "a longitude (\(columns[x].name))", missing: "latitude") }
        if let y = found.latitude { throw Failure.half(found: "a latitude (\(columns[y].name))", missing: "longitude") }
        throw Failure.nothingToPlace
    }

    /// Whether a result is worth offering the "Map" switch for, from its columns alone: a GEOMETRY column, or a
    /// longitude and a latitude by their names.
    public static func mayHaveMap(columns: [ResultColumn], rowCount: Int) -> Bool {
        guard rowCount > 0 else { return false }
        if columns.contains(where: isGeometryType) { return true }
        let found = positionColumns(in: columns)
        return found.longitude != nil && found.latitude != nil
    }

    @MainActor
    public static func mayHaveMap(_ slot: ResultSlot) -> Bool { mayHaveMap(columns: slot.base.columns, rowCount: slot.base.rowCount) }

    // MARK: the shapes

    /// A longitude and a latitude, when the two numbers are that.
    static func position(_ longitude: Double, _ latitude: Double) -> GeoPoint? {
        longitude.isFinite && latitude.isFinite && abs(longitude) <= 180 && abs(latitude) <= 90 ? GeoPoint(longitude, latitude) : nil
    }

    /// The radius of each row's dot from its number: the area of a dot grows with the number (from zero when no
    /// number is negative, else from the smallest). `nil` for a row without a number, and for all when the numbers
    /// are all the same.
    static func radii(for values: [Double?]) -> [Double?] {
        let numbers = values.compactMap { $0 }.filter(\.isFinite)
        guard let low = numbers.min(), let high = numbers.max(), high > low else { return values.map { _ in nil } }
        let base = low >= 0 ? 0 : low
        return values.map { value in
            guard let value, value.isFinite else { return nil }
            return radii.lowerBound + (radii.upperBound - radii.lowerBound) * ((value - base) / (high - base)).squareRoot()
        }
    }

    /// The text of some columns for the first `count` rows of a result.
    private static func texts(of handle: any ResultHandle, columns: [Int], count: Int) async throws -> [[String?]] {
        var out: [[String?]] = []
        out.reserveCapacity(count)
        guard !columns.isEmpty else { return Array(repeating: [], count: count) }
        var offset = 0
        while offset < count {
            let page = try await handle.page(offset: offset, count: min(1000, count - offset))
            guard page.rowCount > 0 else { break }
            for row in 0..<page.rowCount { out.append(columns.map { page.text(row: row, column: $0) }) }
            offset += page.rowCount
        }
        return out
    }

    /// What a map panel draws for a result and the columns that were decided on (`plan`): one shape for each row
    /// that has something to draw, of the first `maxRows` rows. `isCut`: the statement has more rows than the
    /// result holds. Throws `Failure` when there is nothing to draw, or what there is cannot be placed.
    public static func scene(of handle: any ResultHandle, map: AskMap, isCut: Bool = false) async throws -> AskMapScene {
        let columns = handle.columns
        guard handle.rowCount > 0 else { throw Failure.noRows }
        let count = min(handle.rowCount, maxRows)
        func column(_ name: String?) throws -> Int? {
            guard let name else { return nil }
            guard let index = index(of: name, in: columns) else { throw Failure.noSuchColumn(name) }
            return index
        }
        let label = try column(map.label), size = try column(map.size)
        let wanted = [label, size].compactMap { $0 }
        let extras = try await texts(of: handle, columns: wanted, count: count)
        func extra(_ row: Int, _ which: Int?) -> String? {
            guard let which, row < extras.count, let place = wanted.firstIndex(of: which) else { return nil }
            return extras[row][place]
        }
        let radii = size == nil ? [] : self.radii(for: (0..<count).map { extra($0, size).flatMap { Double($0) } })
        func shape(_ geometry: Geometry, row: Int) -> AskMapShape {
            // Points have one colour: a row is told from its neighbour by its place and its name. Lines and areas
            // have the palette's colours in turn, as in the grid's map of a selection.
            let isPoints = geometry.lines.isEmpty && geometry.polygons.isEmpty
            return AskMapShape(geometry: geometry, row: row, label: extra(row, label), radius: isPoints && row < radii.count ? radii[row] : nil, colorIndex: isPoints ? 0 : nil)
        }
        var shapes: [AskMapShape] = []
        var crs: String?
        var from = ""
        if let name = map.geometry {
            guard let index = try column(name), let geometryColumn = await geometryColumn(index, of: handle) else { throw Failure.notAGeometry(name) }
            crs = geometryColumn.crs
            let read = try await GeometryCells.geometries(of: handle, rows: 0..<count, column: index, as: geometryColumn)
            shapes = read.found.map { shape($0.geometry, row: $0.row) }
            let systems = Set(shapes.compactMap(\.geometry.srid)).sorted()
            if systems.count > 1 { throw Failure.mixedSystems(systems) }
            from = "of \(columns[index].name)"
        } else {
            guard let x = try column(map.longitude), let y = try column(map.latitude) else { throw Failure.nothingToPlace }
            func number(_ text: String?) -> Double? { text.flatMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
            let pairs = try await texts(of: handle, columns: [x, y], count: count).map { (number($0[0]), number($0[1])) }
            var outside = 0, exchanged = 0
            for (row, pair) in pairs.enumerated() {
                guard let longitude = pair.0, let latitude = pair.1 else { continue }
                if let point = position(longitude, latitude) {
                    shapes.append(shape(Geometry(kind: .point, points: [point]), row: row))
                } else {
                    outside += 1
                    if position(latitude, longitude) != nil { exchanged += 1 }
                }
            }
            // Numbers that are degrees only the other way round (every row is, and some are only then); or not degrees at all.
            let allExchanged = pairs.allSatisfy { pair in
                guard let longitude = pair.0, let latitude = pair.1 else { return true }
                return position(latitude, longitude) != nil
            }
            if outside > 0, exchanged == outside, allExchanged { throw Failure.outOfRange(longitude: columns[x].name, latitude: columns[y].name, exchanged: true) }
            if outside > 0, shapes.isEmpty { throw Failure.outOfRange(longitude: columns[x].name, latitude: columns[y].name, exchanged: false) }
            from = "at \(columns[x].name), \(columns[y].name)"
        }
        guard !shapes.isEmpty else { throw Failure.nothingDrawn(rows: count) }

        var box: GeoBounds?
        for shape in shapes { if let bounds = shape.geometry.bounds { box = box?.union(bounds) ?? bounds } }
        let placement = GeometryPlacement.decide(crs: crs, srid: shapes.first?.geometry.srid, bounds: box)

        var kinds: [(word: String, count: Int)] = []
        for shape in shapes {
            let word = GeometryLabel.words(shape.geometry.kind)
            if let index = kinds.firstIndex(where: { $0.word == word }) { kinds[index].count += 1 } else { kinds.append((word, 1)) }
        }
        var summary = kinds.map { GeometryLabel.counted($0.count, $0.word) }.joined(separator: ", ") + " " + from
        if let label { summary += ", named by \(columns[label].name)" }
        if let size, radii.contains(where: { $0 != nil }) { summary += ", sized by \(columns[size].name)" }

        var notes: [String] = []
        if isCut || handle.rowCount > count {
            notes.append("Only the first \(Words.count(count)) rows are on the map: the statement returns more.")
        }
        if shapes.count < count {
            let missing = count - shapes.count
            notes.append("\(Words.count(missing)) \(missing == 1 ? "row has" : "rows have") no position that can be drawn.")
        }
        return AskMapScene(shapes: shapes, crs: crs, placement: placement, summary: summary, notes: notes)
    }

    // MARK: words

    /// A map in one line, for the model and for a program without a screen: "map r3: 5 polygons of geom".
    public static func line(id: String, scene: AskMapScene) -> String {
        var line = "map \(id): \(scene.summary)"
        if case .plane(let note) = scene.placement { line += ". " + note }
        return line
    }

    /// The columns of a result as the model is told them under a map that was not drawn.
    static func columnWords(_ columns: [ResultColumn]) -> String {
        columns.map { "\($0.name) (\($0.shortTypeName))" }.joined(separator: ", ")
    }

    /// A sentence of an answer that already says that there is no map.
    static func saysThereIsNoMap(_ answer: String) -> Bool {
        answer.components(separatedBy: CharacterSet(charactersIn: ".!?\n")).contains { sentence in
            let low = " " + sentence.lowercased() + " "
            return low.contains(" map") && [" no ", " not ", "n't ", " cannot ", " unable ", " without ", " neither "].contains { low.contains($0) }
        }
    }
}

public extension AskMapScene {
    /// The scene as plain values, for a window that is not the Mac's: what it is called, what it is drawn from,
    /// the lines under it, and how many shapes of each kind it has. (The shapes themselves are `shapes`.)
    var outline: [String: Any] {
        var out: [String: Any] = ["title": title, "summary": summary, "notes": notes, "shapes": shapes.count, "world": placement.isWorld,
                                  "labels": shapes.filter { $0.label != nil }.count]
        if case .plane(let note) = placement { out["placement"] = note }
        if let crs { out["crs"] = crs }
        return out
    }
}
