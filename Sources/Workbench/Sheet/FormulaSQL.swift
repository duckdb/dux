// What a formula is in SQL. A cell's formula becomes the UPDATE that writes its result:
//
//     =B2*C2         UPDATE sales SET total = price * quantity WHERE rowid = 1
//     =SUM(B:B)      … SET total = (SELECT coalesce(sum(x.price), 0) FROM sales AS x)
//     =D1+B2, filled … FROM (SELECT …, lag(total) OVER (ORDER BY rowid) …)
//
// One statement writes a whole column of formulas, however many rows it has. Three rules differ from
// Excel's on purpose, because the cells are a database's: an empty cell is NULL and makes a
// calculation with it empty (SUM and its kin skip it), what cannot be calculated is empty (a
// division by zero, text that is no number), and a result has the type of its column.
import DuckDBEngine
import Foundation

/// Which row of the table is which row of the sheet.
public enum SheetRows: Equatable, Sendable {
    /// Row 0 of the sheet has the rowid `first`, and every further one the next.
    case dense(first: Int)
    /// A temporary table (`p`: the row of the sheet, `r`: its rowid) says it: rows were deleted or moved.
    case listed(String)
}

/// The table of a sheet as statements name it.
public struct SheetSource: Sendable {
    /// As SQL takes it: `sales`, `memory.main."my table"`.
    public var table: String
    /// The table's bare name, for what formulas and people call it.
    public var name: String
    public var columns: [SheetColumn] { didSet { requote() } }
    public var rows: SheetRows
    public var rowCount: Int
    let syntax: SQLSyntax?
    private var quotedNames: [String] = []
    /// Names for what statements add to the table's columns, which no column has.
    private(set) var rowName = "sheet_row", idName = "sheet_id"

    public init(table: String, name: String, columns: [SheetColumn], rows: SheetRows, rowCount: Int, syntax: SQLSyntax?) {
        self.table = table
        self.name = name
        self.columns = columns
        self.rows = rows
        self.rowCount = rowCount
        self.syntax = syntax
        requote()
    }

    private mutating func requote() {
        quotedNames = columns.map { SQLText.quoted($0.name, syntax: syntax) }
        rowName = unused("sheet_row")
        idName = unused("sheet_id")
    }

    func unused(_ base: String) -> String {
        let taken = Set(columns.map { $0.name.lowercased() })
        var name = base
        while taken.contains(name) { name = "_" + name }
        return name
    }

    /// A column's name as SQL takes it.
    public func quoted(_ column: Int) -> String { quotedNames[column] }

    /// What a row of the sheet is called where rows are counted in statements: its rowid, or its place in the list.
    func literal(_ row: Int) -> Int {
        if case .dense(let first) = rows { return first + row }
        return row
    }

    /// The table with the row's place beside its columns, under an alias: `sales AS x`, where `x.rowid` is the place.
    func from(_ alias: String) -> String {
        switch rows {
        case .dense: return "\(table) AS \(alias)"
        case .listed(let list): return "(SELECT m.p AS \(rowName), m.r AS \(idName), s.* FROM \(list) AS m JOIN \(table) AS s ON s.rowid = m.r) AS \(alias)"
        }
    }

    /// The place of a row of `from(alias)`.
    func place(_ alias: String) -> String {
        if case .dense = rows { return "\(alias).rowid" }
        return "\(alias).\(rowName)"
    }

    /// The condition that picks rows of the sheet by their place: `rowid = 4`, `rowid BETWEEN 0 AND 9`.
    /// `nil` when all rows are meant.
    func condition(_ picked: SheetPick, place: String) -> String? { condition(picked, place: place, from: literal(0)) }

    /// The same where the first row is called `start`.
    func condition(_ picked: SheetPick, place: String, from start: Int) -> String? {
        if let staged = picked.staged { return "\(place) IN (SELECT p\(start == 0 ? "" : " + \(start)") FROM \(staged))" }
        // (First: no rows are never all rows, whatever the table has.)
        guard !picked.rows.isEmpty else { return "false" }
        guard picked.rows.count < rowCount else { return nil }
        var single: [String] = [], parts: [String] = []
        for range in picked.rows.rangeView {
            let first = start + range.lowerBound, last = start + range.upperBound - 1
            if first == last { single.append(String(first)) } else { parts.append("\(place) BETWEEN \(first) AND \(last)") }
        }
        if single.count == 1 { parts.append("\(place) = \(single[0])") } else if !single.isEmpty { parts.append("\(place) IN (\(single.joined(separator: ", ")))") }
        return parts.count == 1 ? parts[0] : "(" + parts.joined(separator: " OR ") + ")"
    }

    /// The condition that picks rows of the table itself (an UPDATE, a DELETE), by rowid.
    func rowidCondition(_ picked: SheetPick, alias: String? = nil) -> String? {
        let rowid = (alias.map { $0 + "." } ?? "") + "rowid"
        switch rows {
        case .dense: return condition(picked, place: rowid)
        case .listed(let list):
            return condition(picked, place: "p").map { "\(rowid) IN (SELECT r FROM \(list) WHERE \($0))" }
        }
    }
}

/// Rows of the sheet as a statement picks them: as ranges, or by a temporary table (one column `p`) when they are too scattered.
public struct SheetPick: Sendable {
    public var rows: IndexSet
    public var staged: String?
    public init(_ rows: IndexSet, staged: String? = nil) {
        self.rows = rows
        self.staged = staged
    }
    /// More ranges than this are put into a table.
    static let rangeLimit = 200
}

/// What kind of value an expression gives, as far as it can be told from its parts.
public enum FormulaType: Equatable, Sendable {
    case whole, number, text, truth, date, timestamp
    /// TIME and INTERVAL.
    case duration
    /// NULL.
    case empty
    /// Lists, JSON, ENUM, UUID …
    case other
    /// What a function of DuckDB's gives.
    case unknown

    init(_ column: SheetColumn) {
        let type = column.typeName.uppercased()
        switch column.typeClass {
        case .number: self = type.contains("INT") ? .whole : .number
        case .text: self = .text
        case .boolean: self = .truth
        case .temporal: self = type == "DATE" ? .date : type.hasPrefix("TIMESTAMP") ? .timestamp : .duration
        case .nested, .binary, .other: self = .other
        }
    }

    var isNumber: Bool { self == .whole || self == .number }
    var isTemporal: Bool { self == .date || self == .timestamp || self == .duration }
}

/// A formula as SQL, for one row or for many.
public struct CompiledFormula: Sendable {
    /// The value, in terms of the updated table's columns (under `alias` when there is one).
    public var expression: String
    public var type: FormulaType
    /// The alias of the row being written, when the expression needs one.
    var alias: String?
    /// Expressions over the rows around (`sum(b) OVER (…) AS w1`), worked out before the expression.
    var windows: [String] = []
    /// The expression reads the row's own place, or `windows`: it is worked out in a query of its own.
    var isLayered = false
    /// The rows the windows look at, from the first row written to the last; `nil`: all.
    var reach: (above: Int?, below: Int?) = (0, 0)
    /// The rows are calculated one after the other, each from the one before (-1: above, 1: below).
    var step: Int?
    /// A result that does not fit the column leaves its own cell empty; otherwise it stops the statement, and no cell is written.
    var isLenient = false
}

public struct FormulaCompiler {
    public enum Placement: Sendable {
        case row(Int)
        /// Many rows with one tree, from the first to the last.
        case rows(ClosedRange<Int>)
    }

    /// Thrown when a tree cannot be one statement for many rows: each row gets its own.
    struct RowByRow: Error {}

    private struct Fragment {
        var sql: String
        var level: Int
        var type: FormulaType
        init(_ sql: String, _ type: FormulaType, level: Int = Level.atom) {
            self.sql = sql
            self.type = type
            self.level = level
        }
    }

    /// How tightly SQL's operators bind.
    private enum Level {
        static let or = 1, and = 2, not = 3, compare = 4, add = 8, multiply = 9, sign = 11, atom = 20
    }

    /// The rows of a range.
    private enum Span: Equatable {
        case all
        case fixed(ClosedRange<Int>)
        /// None (above the first row).
        case none
        /// Ends that go along with the row being written.
        case moving(FormulaRow, FormulaRow)
    }

    private enum Piece {
        case value(Fragment)
        case column(Int, Span)
    }

    private let source: SheetSource
    private let column: Int
    private let placement: Placement
    private var alias: String?
    private var layered = false
    private var step: Int?
    private var needsAlias = false
    private var needsLayer = false
    private var windows: [String] = []
    private var reachAbove: Int? = 0, reachBelow: Int? = 0
    /// Inside a subquery (its conditions): the row being written is somebody else's there.
    private var depth = 0
    /// Something is counted over results of the same statement: it would be over what was there before.
    private var needsOwnResults = false

    /// The formula of `column` in SQL. `step`: the column's cell in the row above (-1) or below (1) is the
    /// value just calculated there (a running balance), not what the table holds.
    public static func compile(_ node: FormulaNode, source: SheetSource, column: Int, placement: Placement, step: Int? = nil) throws -> CompiledFormula {
        var alias: String? = step == nil ? nil : "o", layered = step != nil
        while true {
            var compiler = FormulaCompiler(source: source, column: column, placement: placement, alias: alias, layered: layered, step: step)
            let result = try compiler.topLevel(node)
            if compiler.needsLayer, !layered { layered = true; alias = "o"; continue }
            if compiler.needsAlias, alias == nil { alias = "o"; continue }
            if compiler.needsOwnResults { throw RowByRow() }
            return CompiledFormula(expression: result.sql, type: result.type, alias: alias, windows: compiler.windows, isLayered: layered,
                                   reach: (compiler.reachAbove, compiler.reachBelow), step: step)
        }
    }

    private init(source: SheetSource, column: Int, placement: Placement, alias: String?, layered: Bool, step: Int?) {
        self.source = source
        self.column = column
        self.placement = placement
        self.alias = alias
        self.layered = layered
        self.step = step
    }

    private var targetType: FormulaType { source.columns.indices.contains(column) ? FormulaType(source.columns[column]) : .unknown }

    private mutating func topLevel(_ node: FormulaNode) throws -> Fragment {
        // An empty text in a column that holds no text is an empty cell: =IF(B2>5,B2,"").
        if node.isEmptyText, targetType != .text { return Fragment("NULL", .empty) }
        return try compile(node)
    }

    // MARK: the row being written, and the others

    /// The place of the row being written.
    private mutating func ownPlace() -> String {
        switch placement {
        case .row(let row): return String(source.literal(row))
        case .rows:
            needsAlias = true
            if case .listed = source.rows { needsLayer = true }
            return layered ? "o.\(source.rowName)" : "o.rowid"
        }
    }

    private func moved(_ place: String, by distance: Int) -> String {
        if let number = Int(place) { return String(number + distance) }
        return distance == 0 ? place : distance > 0 ? "\(place) + \(distance)" : "\(place) - \(-distance)"
    }

    private mutating func own(_ column: Int) -> Fragment {
        if depth > 0 { needsAlias = true }
        return Fragment((alias.map { $0 + "." } ?? "") + source.quoted(column), FormulaType(source.columns[column]))
    }

    private mutating func cell(_ column: Int, _ row: FormulaRow) throws -> Fragment {
        let type = FormulaType(source.columns[column])
        switch placement {
        case .row(let own):
            let target = row.row(from: own)
            if target == own { return self.own(column) }
            return cell(column, at: target)
        case .rows:
            switch row {
            case .pinned(let target): return cell(column, at: target)
            case .offset(0): return own(column)
            case .offset(let distance):
                if column == self.column, let step {
                    guard distance == step, depth == 0 else { throw RowByRow() }
                    return Fragment("f.v", type)
                }
                let name = window("\(distance < 0 ? "lag" : "lead")(\(source.quoted(column)), \(abs(distance))) OVER (ORDER BY \(windowPlace))")
                reach(distance)
                return Fragment(name, type)
            }
        }
    }

    private func cell(_ column: Int, at row: Int) -> Fragment {
        guard row >= 0, row < source.rowCount else { return Fragment("NULL", .empty) }
        return Fragment("(SELECT x.\(source.quoted(column)) FROM \(source.from("x")) WHERE \(source.place("x")) = \(source.literal(row)))", FormulaType(source.columns[column]))
    }

    private var windowPlace: String { source.rowName }

    /// A value over the rows around, by the name it has for the expression.
    private mutating func window(_ sql: String) -> String {
        needsLayer = true
        needsAlias = true
        if let known = windows.firstIndex(where: { $0.hasPrefix(sql + " AS ") }) { return "o." + windowName(known + 1) }
        let name = windowName(windows.count + 1)
        windows.append(sql + " AS " + name)
        return "o." + name
    }

    private func windowName(_ number: Int) -> String { source.unused("w\(number)") }

    private mutating func reach(_ distance: Int?) {
        guard let distance else { reachAbove = nil; reachBelow = nil; return }
        if let above = reachAbove { reachAbove = min(above, distance) }
        if let below = reachBelow { reachBelow = max(below, distance) }
    }

    private func span(_ rows: FormulaReference.Rows) -> Span {
        guard case .span(let first, let last) = rows else { return .all }
        func fixed(_ one: Int, _ other: Int) -> Span {
            let low = max(0, min(one, other)), high = max(one, other)
            return high < 0 ? .none : .fixed(low...max(low, high))
        }
        switch (placement, first, last) {
        case (.row(let own), _, _): return fixed(first.row(from: own), last.row(from: own))
        case (.rows, .pinned(let one), .pinned(let other)): return fixed(one, other)
        case (.rows, .offset(let one), .offset(let other)): return .moving(.offset(min(one, other)), .offset(max(one, other)))
        case (.rows, _, _): return .moving(first, last)
        }
    }

    /// The condition for the rows of a span in a subquery over `x`.
    private mutating func condition(_ span: Span) -> String? {
        let place = source.place("x")
        switch span {
        case .all: return nil
        case .none: return "false"
        case .fixed(let rows):
            let first = source.literal(rows.lowerBound), last = source.literal(rows.upperBound)
            return first == last ? "\(place) = \(first)" : "\(place) BETWEEN \(first) AND \(last)"
        case .moving(let first, let last):
            func end(_ row: FormulaRow, _ own: String) -> String {
                switch row {
                case .pinned(let row): return String(source.literal(row))
                case .offset(let distance): return moved(own, by: distance)
                }
            }
            let own = ownPlace()
            let one = end(first, own), other = end(last, own)
            if case .offset = first, case .offset = last { return one == other ? "\(place) = \(one)" : "\(place) BETWEEN \(one) AND \(other)" }
            return "\(place) BETWEEN least(\(one), \(other)) AND greatest(\(one), \(other))"
        }
    }

    /// An aggregate over rows of a span: a subquery, or for ends that go along with the row a window, which costs one
    /// pass over the column where a subquery would read the range again for every row. `sql` gets the
    /// column's name in either place. `tested`: the columns the filter reads.
    private mutating func over(_ span: Span, where filter: String? = nil, testing tested: [Int] = [], otherwise: String? = nil, windowed: Bool = true, _ sql: ((Int) -> String) -> String) -> String {
        if step != nil, case .rows(let written) = placement {
            var read = Set(tested)
            _ = sql { read.insert($0); return "" }
            if read.contains(column) {
                switch span {
                case .none: break
                case .fixed(let rows): if rows.overlaps(written) { needsOwnResults = true }
                case .all, .moving: needsOwnResults = true
                }
            }
        }
        if windowed, filter == nil, case .moving(let first, let last) = span, case .rows(let written) = placement, let frame = frame(first, last, written) {
            let name = window(sql { source.quoted($0) } + frame)
            return otherwise.map { "coalesce(\(name), \($0))" } ?? name
        }
        let conditions = [condition(span), filter].compactMap { $0 }
        let value = sql { "x." + source.quoted($0) }
        return "(SELECT \(otherwise.map { "coalesce(\(value), \($0))" } ?? value) FROM \(source.from("x"))" + (conditions.isEmpty ? "" : " WHERE " + conditions.joined(separator: " AND ")) + ")"
    }

    private mutating func frame(_ first: FormulaRow, _ last: FormulaRow, _ written: ClosedRange<Int>) -> String? {
        func bound(_ distance: Int) -> String { distance == 0 ? "CURRENT ROW" : distance < 0 ? "\(-distance) PRECEDING" : "\(distance) FOLLOWING" }
        func text(_ from: String, _ to: String, filter: String = "") -> String { "\(filter) OVER (ORDER BY \(windowPlace) ROWS BETWEEN \(from) AND \(to))" }
        switch (first, last) {
        case (.offset(let one), .offset(let other)):
            reach(one)
            reach(other)
            return text(bound(one), bound(other))
        case (.pinned(let pinned), .offset(let distance)), (.offset(let distance), .pinned(let pinned)):
            if written.lowerBound + distance >= pinned {
                reach(nil)
                return text("UNBOUNDED PRECEDING", bound(distance), filter: pinned == 0 ? "" : " FILTER (WHERE \(windowPlace) >= \(source.literal(pinned)))")
            }
            if written.upperBound + distance <= pinned {
                reach(nil)
                return text(bound(distance), "UNBOUNDED FOLLOWING", filter: pinned >= source.rowCount - 1 ? "" : " FILTER (WHERE \(windowPlace) <= \(source.literal(pinned)))")
            }
            return nil
        default: return nil
        }
    }

    // MARK: expressions

    private func wrapped(_ fragment: Fragment, _ level: Int) -> String { fragment.level < level ? "(\(fragment.sql))" : fragment.sql }

    private static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    /// As a number: text that is none is empty.
    private func number(_ fragment: Fragment) -> Fragment {
        switch fragment.type {
        case .text, .other:
            if case .text = fragment.type, fragment.sql.hasPrefix("'"), let value = Double(fragment.sql.dropFirst().dropLast()), value.isFinite {
                return Fragment(String(fragment.sql.dropFirst().dropLast()), .number, level: value < 0 ? Level.sign : Level.atom)
            }
            return Fragment("TRY_CAST(\(fragment.sql) AS DOUBLE)", .number)
        case .truth: return Fragment("CAST(\(fragment.sql) AS INTEGER)", .whole)
        default: return fragment
        }
    }

    private func text(_ fragment: Fragment) -> Fragment {
        switch fragment.type {
        case .text, .empty: return fragment
        default: return Fragment("CAST(\(fragment.sql) AS VARCHAR)", .text)
        }
    }

    private func whole(_ fragment: Fragment) -> String {
        let number = number(fragment)
        return number.type == .whole || number.type == .empty ? number.sql : "CAST(\(number.sql) AS INTEGER)"
    }

    private func date(_ fragment: Fragment, _ function: String) throws -> Fragment {
        switch fragment.type {
        case .date, .timestamp, .duration, .empty, .unknown: return fragment
        case .text, .other: return Fragment("TRY_CAST(\(fragment.sql) AS TIMESTAMP)", .timestamp)
        case .number, .whole, .truth: throw FormulaError("\(function) needs a date, and this is a number.")
        }
    }

    private func truth(_ fragment: Fragment) -> Fragment {
        switch fragment.type {
        case .number, .whole: return Fragment("\(wrapped(fragment, Level.compare + 1)) <> 0", .truth, level: Level.compare)
        case .text: return Fragment("TRY_CAST(\(fragment.sql) AS BOOLEAN)", .truth)
        default: return fragment
        }
    }

    private mutating func compile(_ node: FormulaNode) throws -> Fragment {
        switch node {
        case .number(let digits): return Fragment(digits, digits.allSatisfy(\.isNumber) ? .whole : .number)
        case .text(let text): return Fragment(Self.quote(text), .text)
        case .truth(let value): return Fragment(value ? "true" : "false", .truth)
        case .missing, .lost: return Fragment("NULL", .empty)
        case .group(let inner): return try compile(inner)
        case .own(let column, _): return own(column)
        case .cell(let column, let row): return try cell(column.index, row)
        case .range, .columns, .named:
            let name = node.text(at: FormulaPlace(columnNames: source.columns.map(\.name), row: 0, column: 0)).dropFirst()
            throw FormulaError("A range like \(name) has many values: use it in a function such as SUM, or name one cell.")
        case .plus(let inner): return try compile(inner)
        case .minus(let inner):
            let value = number(try compile(inner))
            return Fragment("-" + wrapped(value, Level.sign + 1), value.type == .duration ? .duration : value.type.isNumber ? value.type : .number, level: Level.sign)
        case .percent(let inner):
            return Fragment("\(wrapped(number(try compile(inner)), Level.multiply)) / 100", .number, level: Level.multiply)
        case .binary(let op, let left, let right): return try binary(op, left, right)
        case .call(let name, let arguments): return try call(name, arguments)
        }
    }

    private mutating func binary(_ op: FormulaNode.Operator, _ left: FormulaNode, _ right: FormulaNode) throws -> Fragment {
        if op == .join {
            var parts: [FormulaNode] = []
            func flatten(_ node: FormulaNode) {
                if case .binary(.join, let left, let right) = node.bare { flatten(left); flatten(right) } else { parts.append(node) }
            }
            flatten(left)
            flatten(right)
            return Fragment("concat(\(try parts.map { try compile($0).sql }.joined(separator: ", ")))", .text)
        }
        if op.isComparison { return try compare(op, left, right) }
        let first = try compile(left), second = try compile(right)
        switch op {
        case .power: return Fragment("pow(\(number(first).sql), \(number(second).sql))", .number)
        case .add, .subtract:
            if first.type.isTemporal || second.type.isTemporal { return try days(op, first, second) }
            let one = number(first), other = number(second)
            let sql = "\(wrapped(one, Level.add)) \(op.rawValue) \(wrapped(other, Level.add + 1))"
            return Fragment(sql, one.type == .whole && other.type == .whole ? .whole : .number, level: Level.add)
        case .multiply:
            let one = number(first), other = number(second)
            return Fragment("\(wrapped(one, Level.multiply)) * \(wrapped(other, Level.multiply + 1))", one.type == .whole && other.type == .whole ? .whole : .number, level: Level.multiply)
        default:
            return Fragment("\(wrapped(number(first), Level.multiply)) / \(divisor(number(second), right))", .number, level: Level.multiply)
        }
    }

    /// What is divided by: nothing instead of zero, so that the result is empty.
    private func divisor(_ value: Fragment, _ node: FormulaNode) -> String {
        if case .number(let digits) = node.bare, let number = Double(digits), number != 0 { return digits }
        return "nullif(\(value.sql), 0)"
    }

    /// Dates and numbers of days.
    private func days(_ op: FormulaNode.Operator, _ first: Fragment, _ second: Fragment) throws -> Fragment {
        switch (first.type, second.type) {
        case (.date, .date) where op == .subtract:
            return Fragment("\(wrapped(first, Level.add)) - \(wrapped(second, Level.add + 1))", .whole, level: Level.add)
        case (.timestamp, .timestamp) where op == .subtract, (.timestamp, .date) where op == .subtract, (.date, .timestamp) where op == .subtract:
            return Fragment("epoch(\(wrapped(first, Level.add)) - \(wrapped(second, Level.add + 1))) / 86400", .number, level: Level.multiply)
        case (.date, .number), (.date, .whole), (.date, .text), (.date, .truth):
            return Fragment("\(wrapped(first, Level.add)) \(op.rawValue) \(whole(second))", .date, level: Level.add)
        case (.timestamp, .number), (.timestamp, .whole), (.timestamp, .text), (.timestamp, .truth):
            return Fragment("\(wrapped(first, Level.add)) \(op.rawValue) to_days(\(whole(second)))", .timestamp, level: Level.add)
        case (.number, .date), (.whole, .date), (.number, .timestamp), (.whole, .timestamp):
            guard op == .add else { throw FormulaError("A date cannot be subtracted from a number.") }
            return try days(.add, second, first)
        case (.date, .date), (.date, .timestamp), (.timestamp, .date), (.timestamp, .timestamp):
            throw FormulaError("Two dates cannot be added.")
        default:
            let type: FormulaType = first.type == .date || first.type == .timestamp ? .timestamp : second.type == .date || second.type == .timestamp ? .timestamp : .duration
            return Fragment("\(wrapped(first, Level.add)) \(op.rawValue) \(wrapped(second, Level.add + 1))", type, level: Level.add)
        }
    }

    private mutating func compare(_ op: FormulaNode.Operator, _ left: FormulaNode, _ right: FormulaNode) throws -> Fragment {
        // A comparison with "" asks whether the cell is empty. (Two questions and no loop over the two sides: Swift
        // 6.4 lets go of the text too early when it unrolls that loop, and its Windows build stops with an error there.)
        if op == .equal || op == .unequal {
            if left.isEmptyText { return try emptiness(op, of: right) }
            if right.isEmptyText { return try emptiness(op, of: left) }
        }
        return try comparison(op, compile(left), compile(right))
    }

    /// `node = ""` and `node <> ""`.
    private mutating func emptiness(_ op: FormulaNode.Operator, of node: FormulaNode) throws -> Fragment {
        let value = try compile(node)
        if value.type == .text || value.type == .unknown { return Fragment("coalesce(\(value.sql), '') \(op.rawValue) ''", .truth, level: Level.compare) }
        return Fragment("\(wrapped(value, Level.compare + 1)) IS \(op == .equal ? "" : "NOT ")NULL", .truth, level: Level.compare)
    }

    /// Text is compared as Excel does, without regard to case.
    private func comparison(_ op: FormulaNode.Operator, _ left: Fragment, _ right: Fragment) throws -> Fragment {
        var one = left, other = right
        func folded(_ fragment: Fragment) -> Fragment {
            let text = text(fragment)
            return text.sql.hasPrefix("'") ? Fragment(text.sql.lowercased(), .text) : Fragment("lower(\(text.sql))", .text)
        }
        switch (left.type, right.type) {
        case (.empty, _), (_, .empty), (.unknown, _), (_, .unknown): break
        case (.text, .text), (.text, .other), (.other, .text): one = folded(left); other = folded(right)
        case let (first, second) where first.isTemporal && second.isNumber || first.isNumber && second.isTemporal:
            throw FormulaError("A date can only be compared with a date: \"2024-01-31\" or DATE(2024,1,31).")
        case let (first, second) where first.isTemporal || second.isTemporal:
            if first == .text, !left.sql.hasPrefix("'") { one = Fragment("TRY_CAST(\(left.sql) AS TIMESTAMP)", .timestamp) }
            if second == .text, !right.sql.hasPrefix("'") { other = Fragment("TRY_CAST(\(right.sql) AS TIMESTAMP)", .timestamp) }
        case (.truth, .truth), (.other, .other): break
        default: one = number(left); other = number(right)
        }
        return Fragment("\(wrapped(one, Level.compare + 1)) \(op.rawValue) \(wrapped(other, Level.compare + 1))", .truth, level: Level.compare)
    }

    /// The values of a condition's branches as one type: text when any is text, and an empty text among others is an empty cell.
    private mutating func branches(_ nodes: [FormulaNode]) throws -> ([String], FormulaType) {
        let values = try nodes.map { try compile($0) }
        let isEmptyText = nodes.map(\.isEmptyText)
        let kinds = zip(values, isEmptyText).filter { !$0.1 && $0.0.type != .empty }.map(\.0.type)
        guard let first = kinds.first else { return (values.map { targetType == .text ? $0.sql : "NULL" }, .text) }
        if !kinds.contains(.text) {
            if targetType == .text, isEmptyText.contains(true) { return (values.map { text($0).sql }, .text) }
            let type = kinds.allSatisfy { $0 == first } ? first : kinds.allSatisfy(\.isNumber) ? .number : FormulaType.unknown
            if type == .unknown, !kinds.contains(.unknown), !kinds.allSatisfy({ $0.isTemporal }) {
                if kinds.allSatisfy({ $0.isNumber || $0 == .truth }) { return (zip(values, isEmptyText).map { $1 ? "NULL" : number($0).sql }, .number) }
                return (values.map { text($0).sql }, .text)
            }
            return (zip(values, isEmptyText).map { $1 ? "NULL" : $0.sql }, type)
        }
        return (zip(values, isEmptyText).map { $1 && targetType != .text ? "NULL" : text($0).sql }, .text)
    }

    // MARK: functions

    private mutating func call(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment {
        guard let function = FormulaFunction.named(name) else {
            if let instead = FormulaFunction.instead[name] { throw FormulaError("\(name) is not available: \(instead).") }
            return try foreign(name, arguments)
        }
        guard function.count.contains(arguments.count) else {
            throw FormulaError(arguments.count < function.count.lowerBound ? "\(name) needs more: \(function.signature)." : "\(name) takes fewer arguments: \(function.signature).")
        }
        if let value = try aggregate(name, arguments) { return value }
        if let value = try conditional(name, arguments) { return value }
        if let value = try lookup(name, arguments) { return value }
        if let value = try numeric(name, arguments) { return value }
        if let value = try textual(name, arguments) { return value }
        if let value = try temporal(name, arguments) { return value }
        throw FormulaError("\(name) is not available.")
    }

    /// The arguments of an aggregate: values, and whole stretches of columns. A stretch within the row being written is its cells.
    private mutating func pieces(_ arguments: [FormulaNode]) throws -> [Piece] {
        var pieces: [Piece] = []
        for argument in arguments {
            let node = argument.bare
            guard let reference = Self.stretch(node) else {
                if case .missing = node { continue }
                pieces.append(.value(try compile(node)))
                continue
            }
            for column in reference.columns {
                if case .span(let first, let last) = reference.rows, first == last { pieces.append(.value(try cell(column, first))); continue }
                let span = span(reference.rows)
                if case .fixed(let rows) = span, rows.count == 1 { pieces.append(.value(try cell(column, .pinned(rows.lowerBound)))) } else { pieces.append(.column(column, span)) }
            }
        }
        return pieces
    }

    /// A range, a column or columns; `nil` for anything that is one value.
    private static func stretch(_ node: FormulaNode) -> FormulaReference? {
        switch node.bare {
        case .range, .columns, .named: return node.bare.references.first
        default: return nil
        }
    }

    /// A column's values as numbers, for adding them up: text that says a number counts, other text and dates do not.
    private func numeric(_ column: Int, _ name: String) throws -> String {
        switch FormulaType(source.columns[column]) {
        case .date, .timestamp: throw FormulaError("The dates in \(source.columns[column].name) cannot be added up.")
        case .text, .other: return "TRY_CAST(\(name) AS DOUBLE)"
        case .truth: return "CAST(\(name) AS INTEGER)"
        default: return name
        }
    }

    private func sum(_ parts: [String]) -> Fragment { Fragment(parts.joined(separator: " + "), .number, level: parts.count == 1 ? Level.atom : Level.add) }

    /// Everything as one list of numbers, for what cannot be put together from parts.
    private mutating func list(_ pieces: [Piece]) throws -> String {
        var values: [String] = [], lists: [String] = []
        for piece in pieces {
            switch piece {
            case .value(let value): values.append("CAST(\(number(value).sql) AS DOUBLE)")
            case .column(let column, let span):
                let number = try numeric(column, "\u{1}")
                lists.append(over(span) { name in "list(CAST(\(number.replacingOccurrences(of: "\u{1}", with: name(column))) AS DOUBLE))" })
            }
        }
        if !values.isEmpty { lists.insert("[\(values.joined(separator: ", "))]", at: 0) }
        return lists.count == 1 ? lists[0] : lists.dropFirst().reduce(lists[0]) { "list_concat(\($0), \($1))" }
    }

    private static let statistics: [String: String] = ["MEDIAN": "median", "MODE": "mode", "STDEV": "stddev_samp", "STDEV.S": "stddev_samp", "STDEV.P": "stddev_pop",
                                                       "VAR": "var_samp", "VAR.S": "var_samp", "VAR.P": "var_pop"]

    private mutating func aggregate(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        switch name {
        case "SUM", "SUMSQ":
            let square = name == "SUMSQ"
            return sum(try pieces(arguments).map { piece in
                switch piece {
                case .value(let value):
                    let number = number(value).sql
                    return "coalesce(\(square ? "pow(\(number), 2)" : number), 0)"
                case .column(let column, let span):
                    let number = try numeric(column, "\u{1}")
                    return over(span, otherwise: "0") { name in
                        let value = number.replacingOccurrences(of: "\u{1}", with: name(column))
                        return square ? "sum(\(value) * \(value))" : "sum(\(value))"
                    }
                }
            })
        case "COUNT", "COUNTA":
            return Fragment(sum(try pieces(arguments).map { piece in
                switch piece {
                case .value(let value):
                    let counted = name == "COUNT" && !value.type.isTemporal ? number(value) : value
                    return "CAST(\(wrapped(counted, Level.compare + 1)) IS NOT NULL AS INTEGER)"
                case .column(let column, let span):
                    let isText = [.text, .other].contains(FormulaType(source.columns[column]))
                    return over(span) { reference in name == "COUNT" && isText ? "count(TRY_CAST(\(reference(column)) AS DOUBLE))" : "count(\(reference(column)))" }
                }
            }).sql, .whole, level: Level.add)
        case "COUNTBLANK":
            return Fragment(sum(try pieces(arguments).map { piece in
                switch piece {
                case .value(let value): return "CAST(\(wrapped(value, Level.compare + 1)) IS NULL AS INTEGER)"
                case .column(let column, let span):
                    let isText = FormulaType(source.columns[column]) == .text
                    return over(span) { reference in isText ? "count_if(coalesce(\(reference(column)), '') = '')" : "count_if(\(reference(column)) IS NULL)" }
                }
            }).sql, .whole, level: Level.add)
        case "AVERAGE":
            let pieces = try pieces(arguments)
            if pieces.count == 1, case .column(let column, let span) = pieces[0] {
                let number = try numeric(column, "\u{1}")
                return Fragment(over(span) { "avg(\(number.replacingOccurrences(of: "\u{1}", with: $0(column))))" }, .number)
            }
            guard pieces.contains(where: { if case .column = $0 { return true } else { return false } }) else { return Fragment("list_avg(\(try list(pieces)))", .number) }
            guard let total = try aggregate("SUM", arguments), let count = try aggregate("COUNT", arguments) else { return nil }
            return Fragment("(\(total.sql)) / nullif(\(count.sql), 0)", .number, level: Level.multiply)
        case "MIN", "MAX":
            let pieces = try pieces(arguments)
            let types = pieces.map { piece -> FormulaType in
                switch piece {
                case .value(let value): return value.type
                case .column(let column, _): return FormulaType(source.columns[column])
                }
            }
            // Dates among dates and names among names as they are; whatever is mixed as numbers.
            let native = types.allSatisfy(\.isTemporal) || types.allSatisfy { $0 == .text } || types.allSatisfy { $0 == .unknown }
            let parts = try pieces.map { piece -> String in
                switch piece {
                case .value(let value): return native ? value.sql : number(value).sql
                case .column(let column, let span):
                    let value = native ? "\u{1}" : try numeric(column, "\u{1}")
                    return over(span) { "\(name.lowercased())(\(value.replacingOccurrences(of: "\u{1}", with: $0(column))))" }
                }
            }
            let type = types.allSatisfy { $0 == types.first } ? types.first ?? .number : native ? .timestamp : .number
            return Fragment(parts.count == 1 ? parts[0] : "\(name == "MIN" ? "least" : "greatest")(\(parts.joined(separator: ", ")))", type)
        case "PRODUCT":
            let parts = try pieces(arguments).map { piece -> String in
                switch piece {
                case .value(let value): return "coalesce(\(number(value).sql), 1)"
                case .column(let column, let span):
                    let number = try numeric(column, "\u{1}")
                    return over(span, otherwise: "1") { "product(\(number.replacingOccurrences(of: "\u{1}", with: $0(column))))" }
                }
            }
            return Fragment(parts.joined(separator: " * "), .number, level: Level.multiply)
        case "MEDIAN", "MODE", "STDEV", "STDEV.S", "STDEV.P", "VAR", "VAR.S", "VAR.P":
            let function = Self.statistics[name]!
            let pieces = try pieces(arguments)
            if pieces.count == 1, case .column(let column, let span) = pieces[0] {
                let number = try numeric(column, "\u{1}")
                return Fragment(over(span) { "\(function)(\(number.replacingOccurrences(of: "\u{1}", with: $0(column))))" }, .number)
            }
            return Fragment("list_aggregate(\(try list(pieces)), '\(function)')", .number)
        case "PERCENTILE", "PERCENTILE.INC", "QUARTILE":
            var fraction = arguments[1].bare
            if case .percent(let inner) = fraction { fraction = inner.bare }
            guard case .number(let digits) = fraction, var part = Double(digits) else { throw FormulaError("\(name) needs a number typed into the formula, like \(name == "QUARTILE" ? "1" : "0.9").") }
            if case .percent = arguments[1].bare { part /= 100 }
            if name == "QUARTILE" { part /= 4 }
            guard (0...1).contains(part) else { throw FormulaError("\(name) needs a number from 0 to \(name == "QUARTILE" ? "4" : "1").") }
            return Fragment("list_aggregate(\(try list(pieces([arguments[0]]))), 'quantile_cont', \(part))", .number)
        case "LARGE", "SMALL":
            let numbers = try list(pieces([arguments[0]]))
            return Fragment("list_sort(\(numbers), '\(name == "LARGE" ? "DESC" : "ASC")', 'NULLS LAST')[\(whole(try compile(arguments[1])))]", .number)
        case "COUNTUNIQUE":
            guard let stretch = Self.stretch(arguments[0]), stretch.columns.count == 1 else { throw FormulaError("COUNTUNIQUE needs one column, like B:B.") }
            return Fragment(over(span(stretch.rows), windowed: false) { "count(DISTINCT \($0(stretch.columns.lowerBound)))" }, .whole)
        case "SUMPRODUCT":
            let (columns, span) = try aligned(name, arguments)
            let numbers = try columns.map { ($0, try numeric($0, "\u{1}")) }
            return Fragment(over(span, otherwise: "0") { reference in
                "sum(" + numbers.map { $0.1.replacingOccurrences(of: "\u{1}", with: reference($0.0)) }.joined(separator: " * ") + ")"
            }, .number)
        case "RANK":
            guard let stretch = Self.stretch(arguments[1]), stretch.columns.count == 1 else { throw FormulaError("RANK needs one column, like B:B.") }
            let column = stretch.columns.lowerBound, value = number(try compile(arguments[0]))
            var ascending = false
            if arguments.count == 3, case .number(let digits) = arguments[2].bare { ascending = Double(digits) != 0 } else if arguments.count == 3, case .truth(let value) = arguments[2].bare { ascending = value }
            let number = try numeric(column, "\u{1}")
            if case .rows = placement, span(stretch.rows) == .all, number == "\u{1}", value.sql == own(column).sql || value.sql == source.quoted(column) {
                // The rank of every row at once, where counting would compare each row with every other.
                let rank = window("rank() OVER (ORDER BY \(source.quoted(column)) \(ascending ? "ASC" : "DESC") NULLS LAST)")
                reach(nil)
                return Fragment("CASE WHEN \(value.sql) IS NOT NULL THEN \(rank) END", .whole)
            }
            depth += 1
            let inner = self.number(try compile(arguments[0]))
            depth -= 1
            let counted = over(span(stretch.rows), where: "\(number.replacingOccurrences(of: "\u{1}", with: "x." + source.quoted(column))) \(ascending ? "<" : ">") \(wrapped(inner, Level.compare + 1))", testing: [column]) { _ in "count(*) + 1" }
            return Fragment("CASE WHEN \(wrapped(value, Level.compare + 1)) IS NOT NULL THEN \(counted) END", .whole)
        default: return nil
        }
    }

    /// Ranges of one column each over the same rows.
    private func aligned(_ name: String, _ nodes: [FormulaNode]) throws -> ([Int], Span) {
        var columns: [Int] = [], rows: FormulaReference.Rows?
        for node in nodes {
            guard let stretch = Self.stretch(node), stretch.columns.count == 1 else { throw FormulaError("\(name) needs ranges of one column each, like B:B.") }
            if let rows, rows != stretch.rows { throw FormulaError("The ranges of \(name) must cover the same rows.") }
            rows = stretch.rows
            columns.append(stretch.columns.lowerBound)
        }
        return (columns, span(rows ?? .all))
    }

    /// Whether a column's cell meets a criterion of SUMIF and its kin: "5", ">5", "<>", "a*", ">"&B2, B2.
    private mutating func criterion(_ node: FormulaNode, _ column: Int) throws -> String {
        let name = "x." + source.quoted(column), type = FormulaType(source.columns[column])
        func split(_ text: String) -> (FormulaNode.Operator, String)? {
            for op in [FormulaNode.Operator.greaterOrEqual, .lessOrEqual, .unequal, .greater, .less, .equal] where text.hasPrefix(op.rawValue) {
                return (op, String(text.dropFirst(op.rawValue.count)).trimmingCharacters(in: .whitespaces))
            }
            return nil
        }
        depth += 1
        defer { depth -= 1 }
        if case .text(let text) = node.bare {
            let (op, rest) = split(text) ?? (.equal, text)
            return literal(op, rest, name, type)
        }
        // ">"&B2: the operator, and then a value.
        var parts: [FormulaNode] = []
        func flatten(_ node: FormulaNode) {
            if case .binary(.join, let left, let right) = node.bare { flatten(left); flatten(right) } else { parts.append(node) }
        }
        flatten(node)
        if parts.count > 1, case .text(let head) = parts[0].bare, let (op, rest) = split(head), rest.isEmpty {
            let value = try compile(parts.count == 2 ? parts[1] : parts[2...].reduce(parts[1]) { .binary(.join, $0, $1) })
            return try comparison(op, Fragment(name, type), value).sql
        }
        return try comparison(.equal, Fragment(name, type), compile(node)).sql
    }

    private func literal(_ op: FormulaNode.Operator, _ value: String, _ name: String, _ type: FormulaType) -> String {
        if value.isEmpty {
            let empty = type == .text ? "coalesce(\(name), '') = ''" : "\(name) IS NULL"
            return op == .unequal ? "NOT (\(empty))" : empty
        }
        // An empty cell is unequal to everything.
        let sign = op == .unequal ? "IS DISTINCT FROM" : op.rawValue
        let digits = value.replacingOccurrences(of: ",", with: "")
        switch type {
        case .whole, .number:
            guard let number = Double(digits), number.isFinite else { return op == .unequal ? "true" : "false" }
            return "\(name) \(sign) \(digits)"
        case .truth:
            guard ["true", "false"].contains(value.lowercased()) else { return op == .unequal ? "true" : "false" }
            return "\(name) \(sign) \(value.lowercased())"
        case .date, .timestamp, .duration: return "\(name) \(sign) \(Self.quote(value))"
        default:
            let text = type == .text ? name : "CAST(\(name) AS VARCHAR)"
            if op != .equal, op != .unequal, Double(digits) != nil { return "TRY_CAST(\(text) AS DOUBLE) \(sign) \(digits)" }
            guard op == .equal || op == .unequal, value.contains(where: { "*?~".contains($0) }) else { return "lower(\(text)) \(sign) \(Self.quote(value.lowercased()))" }
            var pattern = "", escaped = false
            for character in value {
                if escaped { pattern += "%_\\".contains(character) ? "\\\(character)" : String(character); escaped = false; continue }
                switch character {
                case "~": escaped = true
                case "*": pattern += "%"
                case "?": pattern += "_"
                case "%", "_", "\\": pattern += "\\\(character)"
                default: pattern.append(character)
                }
            }
            let match = "\(text) ILIKE \(Self.quote(pattern)) ESCAPE '\\'"
            return op == .equal ? match : "NOT coalesce(\(match), false)"
        }
    }

    private mutating func conditional(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        switch name {
        case "IF":
            let condition = truth(try compile(arguments[0]))
            let (values, type) = try branches([arguments[1], arguments.count > 2 ? arguments[2] : .truth(false)])
            return Fragment("CASE WHEN \(condition.sql) THEN \(values[0]) ELSE \(values[1]) END", type)
        case "IFS":
            guard arguments.count % 2 == 0 else { throw FormulaError("IFS needs a value for every condition.") }
            let conditions = try stride(from: 0, to: arguments.count, by: 2).map { truth(try compile(arguments[$0])).sql }
            let (values, type) = try branches(stride(from: 1, to: arguments.count, by: 2).map { arguments[$0] })
            return Fragment("CASE " + zip(conditions, values).map { "WHEN \($0) THEN \($1) " }.joined() + "END", type)
        case "SWITCH":
            let rest = Array(arguments.dropFirst())
            let pairs = rest.count / 2
            var results = (0..<pairs).map { rest[$0 * 2 + 1] }
            if rest.count % 2 == 1 { results.append(rest[rest.count - 1]) }
            let (values, type) = try branches(results)
            let cases = try (0..<pairs).map { "WHEN \(try compare(.equal, arguments[0], rest[$0 * 2]).sql) THEN \(values[$0]) " }
            return Fragment("CASE " + cases.joined() + (rest.count % 2 == 1 ? "ELSE \(values[pairs]) " : "") + "END", type)
        case "CHOOSE":
            let (values, type) = try branches(Array(arguments.dropFirst()))
            return Fragment("CASE \(whole(try compile(arguments[0]))) " + values.enumerated().map { "WHEN \($0.offset + 1) THEN \($0.element) " }.joined() + "END", type)
        case "AND", "OR":
            let level = name == "AND" ? Level.and : Level.or
            let parts = try arguments.map { wrapped(truth(try compile($0)), level + 1) }
            return Fragment(parts.joined(separator: " \(name) "), .truth, level: level)
        case "XOR":
            let parts = try arguments.map { "(\(truth(try compile($0)).sql))" }
            return Fragment("\(parts[0]) <> \(parts[1])", .truth, level: Level.compare)
        case "NOT": return Fragment("NOT \(wrapped(truth(try compile(arguments[0])), Level.not + 1))", .truth, level: Level.not)
        case "IFERROR", "IFNA":
            let (values, type) = try branches(arguments)
            return Fragment("coalesce(\(values[0]), \(values[1]))", type)
        case "ISBLANK", "ISERROR":
            return Fragment("\(wrapped(try compile(arguments[0]), Level.compare + 1)) IS NULL", .truth, level: Level.compare)
        case "ISNUMBER":
            let value = try compile(arguments[0])
            if value.type.isTemporal || value.type.isNumber { return Fragment("\(wrapped(value, Level.compare + 1)) IS NOT NULL", .truth, level: Level.compare) }
            return Fragment("\(number(value).sql) IS NOT NULL", .truth, level: Level.compare)
        case "SUMIF", "AVERAGEIF":
            let (columns, span) = try aligned(name, [arguments[0]] + (arguments.count > 2 ? [arguments[2]] : []))
            let number = try numeric(columns.last!, "\u{1}")
            let filter = try criterion(arguments[1], columns[0])
            return Fragment(over(span, where: filter, testing: [columns[0]], otherwise: name == "SUMIF" ? "0" : nil) { "\(name == "SUMIF" ? "sum" : "avg")(\(number.replacingOccurrences(of: "\u{1}", with: $0(columns.last!))))" }, .number)
        case "SUMIFS", "AVERAGEIFS", "MINIFS", "MAXIFS", "COUNTIF", "COUNTIFS":
            let counts = name.hasPrefix("COUNT")
            let tests = Array(arguments.dropFirst(counts ? 0 : 1))
            guard tests.count % 2 == 0 else { throw FormulaError("\(name) needs a criterion for every range.") }
            let ranges = stride(from: 0, to: tests.count, by: 2).map { tests[$0] }
            let (columns, span) = try aligned(name, (counts ? [] : [arguments[0]]) + ranges)
            let tested = Array(columns.dropFirst(counts ? 0 : 1))
            let filter = try tested.enumerated().map { try criterion(tests[$0.offset * 2 + 1], $0.element) }.joined(separator: " AND ")
            if counts { return Fragment(over(span, where: filter, testing: tested) { _ in "count(*)" }, .whole) }
            let function = ["SUMIFS": "sum", "AVERAGEIFS": "avg", "MINIFS": "min", "MAXIFS": "max"][name]!
            let type = FormulaType(source.columns[columns[0]])
            let number = type.isTemporal && function.hasPrefix("m") ? "\u{1}" : try numeric(columns[0], "\u{1}")
            return Fragment(over(span, where: filter, testing: tested, otherwise: name == "SUMIFS" ? "0" : nil) { "\(function)(\(number.replacingOccurrences(of: "\u{1}", with: $0(columns[0]))))" },
                            type.isTemporal ? type : .number)
        default: return nil
        }
    }

    /// The cell of `returned` in the first row of a span whose `searched` equals a value.
    private mutating func find(_ value: FormulaNode, in searched: Int, _ span: Span, giving returned: Int) throws -> Fragment {
        depth += 1
        let match = try comparison(.equal, Fragment("x." + source.quoted(searched), FormulaType(source.columns[searched])), compile(value)).sql
        depth -= 1
        let place = source.place("x")
        return Fragment(over(span, where: match, testing: [searched]) { "first(\($0(returned)) ORDER BY \(place))" }, FormulaType(source.columns[returned]))
    }

    /// The type argument of MATCH and VLOOKUP: only exact matches are looked up.
    private func demandExact(_ node: FormulaNode?, _ name: String) throws {
        switch node?.bare {
        case .truth(false)?, .number("0")?: return
        default: throw FormulaError("\(name) looks for an exact match only: give \(name == "MATCH" ? "0" : "FALSE") as its last argument.")
        }
    }

    private func firstRow(_ span: Span, _ name: String) throws -> Int {
        switch span {
        case .all: return 0
        case .fixed(let rows): return rows.lowerBound
        default: throw FormulaError("The rows of \(name)'s range must be fixed, like B$2:B$9 or B:B.")
        }
    }

    private mutating func lookup(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        switch name {
        case "XLOOKUP":
            if arguments.count == 5 { try demandExact(arguments[4], name) }
            let (columns, span) = try aligned(name, [arguments[1], arguments[2]])
            let found = try find(arguments[0], in: columns[0], span, giving: columns[1])
            guard arguments.count > 3, arguments[3] != .missing else { return found }
            let otherwise = try compile(arguments[3])
            if arguments[3].isEmptyText, targetType != .text { return found }
            let mixed = (found.type == .text) != (otherwise.type == .text)
            return Fragment("coalesce(\(mixed ? text(found).sql : found.sql), \(mixed ? text(otherwise).sql : otherwise.sql))", mixed ? .text : found.type)
        case "VLOOKUP":
            try demandExact(arguments.count > 3 ? arguments[3] : nil, name)
            guard let table = Self.stretch(arguments[1]) else { throw FormulaError("VLOOKUP needs a range of columns, like A:C.") }
            guard case .number(let digits) = arguments[2].bare, let number = Int(digits), number >= 1, number <= table.columns.count else {
                throw FormulaError("VLOOKUP's third argument is the number of a column of the range, from 1 to \(table.columns.count).")
            }
            return try find(arguments[0], in: table.columns.lowerBound, span(table.rows), giving: table.columns.lowerBound + number - 1)
        case "MATCH":
            try demandExact(arguments.count > 2 ? arguments[2] : nil, name)
            guard let stretch = Self.stretch(arguments[1]), stretch.columns.count == 1 else { throw FormulaError("MATCH needs a range of one column, like B:B.") }
            let column = stretch.columns.lowerBound, span = span(stretch.rows)
            let before = source.literal(try firstRow(span, name)) - 1
            depth += 1
            let match = try comparison(.equal, Fragment("x." + source.quoted(column), FormulaType(source.columns[column])), compile(arguments[0])).sql
            depth -= 1
            let number = moved(source.place("x"), by: -before)
            return Fragment(over(span, where: match, testing: [column]) { _ in "min(\(number))" }, .whole)
        case "INDEX":
            guard let stretch = Self.stretch(arguments[0]) else { throw FormulaError("INDEX needs a range, like B:B.") }
            var column = stretch.columns.lowerBound
            if stretch.columns.count > 1 || arguments.count > 2 {
                guard arguments.count > 2, case .number(let digits) = arguments[2].bare, let number = Int(digits), number >= 1, number <= stretch.columns.count else {
                    throw FormulaError("INDEX's third argument is the number of a column of the range, from 1 to \(stretch.columns.count).")
                }
                column += number - 1
            }
            if case .call("MATCH", let match) = arguments[1].bare, (2...3).contains(match.count), let searched = Self.stretch(match[1]), searched.columns.count == 1, searched.rows == stretch.rows {
                try demandExact(match.count > 2 ? match[2] : nil, "MATCH")
                return try find(match[0], in: searched.columns.lowerBound, span(stretch.rows), giving: column)
            }
            let span = span(stretch.rows)
            let before = source.literal(try firstRow(span, name)) - 1
            depth += 1
            let row = Fragment(whole(try compile(arguments[1])), .whole, level: Level.compare)
            depth -= 1
            let place = Int(row.sql).map { String($0 + before) } ?? moved(wrapped(row, Level.add), by: before)
            return Fragment(over(span, where: "\(source.place("x")) = \(place)", windowed: false) { "first(\($0(column)))" }, FormulaType(source.columns[column]))
        case "ROW":
            if let argument = arguments.first {
                guard case .cell(_, let row) = argument.bare else { throw FormulaError("ROW needs a cell, like B2, or nothing for its own row.") }
                if case .pinned(let row) = row { return Fragment(String(row + 1), .whole) }
                if case .offset(let distance) = row { return Fragment(moved(ownPlace(), by: distance + 1 - source.literal(0)), .whole, level: Level.add) }
            }
            return Fragment(moved(ownPlace(), by: 1 - source.literal(0)), .whole, level: Level.add)
        case "COLUMN":
            guard let argument = arguments.first else { return Fragment(String(column + 1), .whole) }
            guard let reference = argument.bare.references.first else { throw FormulaError("COLUMN needs a cell, like B2, or nothing for its own column.") }
            return Fragment(String(reference.columns.lowerBound + 1), .whole)
        case "COLUMNS", "ROWS":
            guard let stretch = Self.stretch(arguments[0]) else { throw FormulaError("\(name) needs a range, like B2:C9.") }
            if name == "COLUMNS" { return Fragment(String(stretch.columns.count), .whole) }
            guard case .span(let first, let last) = stretch.rows else { return Fragment(String(source.rowCount), .whole) }
            if case .fixed(let rows) = span(stretch.rows) { return Fragment(String(rows.count), .whole) }
            if case .offset(let one) = first, case .offset(let other) = last { return Fragment(String(abs(other - one) + 1), .whole) }
            return Fragment(over(span(stretch.rows)) { _ in "count(*)" }, .whole)
        default: return nil
        }
    }

    private mutating func numeric(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        guard FormulaFunction.named(name)?.group == .numbers else { return nil }
        let values = try arguments.map { number(try compile($0)) }
        for value in values where value.type.isTemporal && name != "N" { throw FormulaError("\(name) needs a number, and this is a date.") }
        func value(_ index: Int) -> String { values[index].sql }
        func plain(_ sql: String, _ type: FormulaType = .number, _ level: Int = Level.atom) -> Fragment { Fragment(sql, type, level: level) }
        func scaled(_ function: String) -> Fragment {
            guard arguments.count > 1, arguments[1].bare != .number("0") else { return plain(function == "floor" ? "trunc(\(value(0)))" : "sign(\(value(0))) * ceil(abs(\(value(0))))", .number, Level.multiply) }
            // (Rounded far behind the digits that count first: 1.1 * 100 is 110.00000000000001.)
            let power = "pow(10, \(value(1)))"
            return plain("sign(\(value(0))) * \(function)(round(abs(\(value(0))) * \(power), 9)) / \(power)", .number, Level.multiply)
        }
        switch name {
        case "ROUND": return plain("round(\(value(0))" + (arguments.count > 1 ? ", \(whole(values[1]))" : "") + ")")
        case "ROUNDUP": return scaled("ceil")
        case "ROUNDDOWN", "TRUNC": return scaled("floor")
        case "INT": return plain("floor(\(value(0)))")
        case "CEILING", "FLOOR":
            let function = name == "CEILING" ? "ceil" : "floor"
            guard arguments.count > 1 else { return plain("\(function)(\(value(0)))") }
            return plain("\(function)(\(wrapped(values[0], Level.multiply)) / \(divisor(values[1], arguments[1]))) * \(wrapped(values[1], Level.multiply + 1))", .number, Level.multiply)
        case "MROUND":
            return plain("round(\(wrapped(values[0], Level.multiply)) / \(divisor(values[1], arguments[1]))) * \(wrapped(values[1], Level.multiply + 1))", .number, Level.multiply)
        case "ABS", "SIGN", "EXP": return plain("\(name.lowercased())(\(value(0)))", name == "ABS" ? values[0].type : .number)
        case "MOD":
            // The sign is the divisor's, as in Excel (SQL's % has the number's).
            let divided = "floor(\(wrapped(values[0], Level.multiply)) / \(divisor(values[1], arguments[1])))"
            return plain("\(wrapped(values[0], Level.add)) - \(wrapped(values[1], Level.multiply)) * \(divided)", .number, Level.add)
        case "QUOTIENT": return plain("trunc(\(wrapped(values[0], Level.multiply)) / \(divisor(values[1], arguments[1])))")
        case "SQRT": return plain("sqrt(CASE WHEN \(wrapped(values[0], Level.compare + 1)) >= 0 THEN \(value(0)) END)")
        case "POWER": return plain("pow(\(value(0)), \(value(1)))")
        case "LN", "LOG", "LOG10":
            func positive(_ index: Int) -> String { "CASE WHEN \(wrapped(values[index], Level.compare + 1)) > 0 THEN \(value(index)) END" }
            if name == "LN" { return plain("ln(\(positive(0)))") }
            return arguments.count > 1 ? plain("ln(\(positive(0))) / nullif(ln(\(positive(1))), 0)", .number, Level.multiply) : plain("log10(\(positive(0)))")
        case "PI": return plain("pi()")
        case "RAND": return plain("random()")
        case "RANDBETWEEN": return plain("CAST(floor(\(wrapped(values[0], Level.add)) + random() * (\(wrapped(values[1], Level.add)) - \(wrapped(values[0], Level.add + 1)) + 1)) AS BIGINT)", .whole)
        case "N": return values[0].type.isTemporal ? values[0] : plain("coalesce(\(value(0)), 0)", values[0].type)
        default: return nil
        }
    }

    private mutating func textual(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        guard FormulaFunction.named(name)?.group == .text else { return nil }
        func plain(_ sql: String, _ type: FormulaType = .text, _ level: Int = Level.atom) -> Fragment { Fragment(sql, type, level: level) }
        if name == "CONCAT" || name == "CONCATENATE" || name == "TEXTJOIN" {
            let joins = name == "TEXTJOIN"
            let pieces = try pieces(Array(arguments.dropFirst(joins ? 2 : 0)))
            let separator = joins ? text(try compile(arguments[0])).sql : "''"
            var values: [String] = [], lists: [String] = []
            for piece in pieces {
                switch piece {
                case .value(let value): values.append(value.sql)
                case .column(let column, let span):
                    lists.append(over(span) { "list(CAST(\($0(column)) AS VARCHAR))" })
                }
            }
            if lists.isEmpty { return plain(joins ? "concat_ws(\(separator), \(values.joined(separator: ", ")))" : "concat(\(values.joined(separator: ", ")))") }
            if !values.isEmpty { lists.insert("[\(values.map { "CAST(\($0) AS VARCHAR)" }.joined(separator: ", "))]", at: 0) }
            return plain("array_to_string(\(lists.dropFirst().reduce(lists[0]) { "list_concat(\($0), \($1))" }), \(separator))")
        }
        let raw = try arguments.map { try compile($0) }
        func value(_ index: Int) -> String { text(raw[index]).sql }
        func count(_ index: Int) -> String { raw.count > index ? whole(raw[index]) : "1" }
        switch name {
        case "LEFT", "RIGHT": return plain("\(name.lowercased())(\(value(0)), \(count(1)))")
        case "MID": return plain("substr(\(value(0)), \(count(1)), \(count(2)))")
        case "LEN": return plain("length(\(value(0)))", .whole)
        case "UPPER", "LOWER": return plain("\(name.lowercased())(\(value(0)))")
        case "PROPER": return plain("array_to_string(list_transform(string_split(lower(\(value(0))), ' '), lambda w: upper(w[1]) || w[2:]), ' ')")
        case "TRIM": return plain("regexp_replace(trim(\(value(0))), ' +', ' ', 'g')")
        case "SUBSTITUTE": return plain("replace(\(value(0)), \(value(1)), \(value(2)))")
        case "REPLACE":
            return plain("concat(left(\(value(0)), \(count(1)) - 1), \(value(3)), substr(\(value(0)), \(count(1)) + \(count(2))))")
        case "FIND", "SEARCH":
            func folded(_ sql: String) -> String { name == "SEARCH" ? "lower(\(sql))" : sql }
            guard raw.count > 2 else { return plain("nullif(instr(\(folded(value(1))), \(folded(value(0)))), 0)", .whole) }
            return plain("nullif(instr(substr(\(folded(value(1))), \(count(2))), \(folded(value(0)))), 0) + \(count(2)) - 1", .whole, Level.add)
        case "REPT": return plain("repeat(\(value(0)), \(count(1)))")
        case "EXACT": return plain("\(value(0)) = \(value(1))", .truth, Level.compare)
        case "VALUE": return raw[0].type.isNumber ? raw[0] : plain("TRY_CAST(replace(\(value(0)), ',', '') AS DOUBLE)", .number)
        case "CHAR": return plain("chr(\(count(0)))")
        case "CODE": return plain("unicode(\(value(0)))", .whole)
        case "TEXT":
            guard case .text(let format) = arguments[1].bare else { throw FormulaError("TEXT needs its format in quotes, like \"0.00\" or \"yyyy-mm-dd\".") }
            let temporal = raw[0].type.isTemporal || (raw[0].type == .text && FormulaFormat.number(format) == nil)
            if temporal, let pattern = FormulaFormat.date(format) { return plain("strftime(\(try date(raw[0], name).sql), \(Self.quote(pattern)))") }
            guard let (pattern, isPercent) = FormulaFormat.number(format), !raw[0].type.isTemporal else {
                throw FormulaError("TEXT does not know the format \"\(format)\". Formats look like \"0.00\", \"#,##0\", \"0%\" or \"yyyy-mm-dd\".")
            }
            let number = wrapped(number(raw[0]), Level.multiply)
            // (With one value `format` says "NULL" for none; an empty cell stays empty.)
            return plain("CASE WHEN \(number) IS NOT NULL THEN format(\(Self.quote(pattern)), CAST(\(number)\(isPercent ? " * 100" : "") AS DOUBLE)) END")
        default: return nil
        }
    }

    private mutating func temporal(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment? {
        let raw = try arguments.map { try compile($0) }
        func plain(_ sql: String, _ type: FormulaType, _ level: Int = Level.atom) -> Fragment { Fragment(sql, type, level: level) }
        func day(_ index: Int) throws -> String { try date(raw[index], name).sql }
        switch name {
        case "TODAY": return plain("current_date", .date)
        case "NOW": return plain("localtimestamp", .timestamp)
        case "DATE":
            // Months and days beyond the calendar's roll over: month 13 is January.
            return plain("CAST(make_date(\(whole(raw[0])), 1, 1) + to_months(\(whole(raw[1])) - 1) + to_days(\(whole(raw[2])) - 1) AS DATE)", .date)
        case "DATEVALUE": return plain("TRY_CAST(\(raw[0].sql) AS DATE)", .date)
        case "YEAR", "MONTH", "DAY", "HOUR", "MINUTE", "SECOND": return plain("\(name.lowercased())(\(try day(0)))", .whole)
        case "WEEKDAY":
            let type = arguments.count > 1 ? arguments[1].bare : .number("1")
            switch type {
            case .number("1"): return plain("dayofweek(\(try day(0))) + 1", .whole, Level.add)
            case .number("2"): return plain("isodow(\(try day(0)))", .whole)
            case .number("3"): return plain("isodow(\(try day(0))) - 1", .whole, Level.add)
            default: throw FormulaError("WEEKDAY's type is 1 (Sunday is 1), 2 (Monday is 1) or 3 (Monday is 0).")
            }
        case "WEEKNUM", "ISOWEEKNUM": return plain("weekofyear(\(try day(0)))", .whole)
        case "DAYS": return plain("datediff('day', \(try day(1)), \(try day(0)))", .whole)
        case "DATEDIF":
            guard case .text(let unit) = arguments[2].bare, let part = ["Y": "year", "M": "month", "D": "day"][unit.uppercased()] else {
                throw FormulaError("DATEDIF's unit is \"Y\", \"M\" or \"D\".")
            }
            return plain("datesub('\(part)', \(try day(0)), \(try day(1)))", .whole)
        case "EDATE": return plain("CAST(\(try day(0)) + to_months(\(whole(raw[1]))) AS DATE)", .date)
        case "EOMONTH": return plain("last_day(\(try day(0)) + to_months(\(whole(raw[1]))))", .date)
        default: return nil
        }
    }

    /// A function of DuckDB's, by its own name. Over a range it is an aggregate: `=approx_quantile(B:B, 0.9)`.
    private mutating func foreign(_ name: String, _ arguments: [FormulaNode]) throws -> Fragment {
        let function = name.lowercased()
        guard function.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }) else { throw FormulaError("There is no function \(name).") }
        let probe = "SELECT \(function)(1)"
        if let syntax = source.syntax, let refusal = PreviewPolicy.standard.refusal(of: probe, syntax: syntax), refusal != .empty { throw FormulaError("\(name) cannot be used in a formula.") }
        let stretches = arguments.compactMap { Self.stretch($0) }
        guard let rows = stretches.first?.rows else { return Fragment("\(function)(\(try arguments.map { try compile($0).sql }.joined(separator: ", ")))", .unknown) }
        guard stretches.allSatisfy({ $0.rows == rows && $0.columns.count == 1 }) else { throw FormulaError("\(name) needs ranges of one column each, over the same rows.") }
        depth += 1
        let parts = try arguments.map { argument -> (Int?, String) in
            if let stretch = Self.stretch(argument) { return (stretch.columns.lowerBound, "") }
            return (nil, try compile(argument).sql)
        }
        depth -= 1
        return Fragment(over(span(rows), windowed: false) { reference in "\(function)(" + parts.map { $0.0.map(reference) ?? $0.1 }.joined(separator: ", ") + ")" }, .unknown)
    }
}

// MARK: - Statements

public extension CompiledFormula {
    /// The value as the column takes it: a text of no characters is an empty cell where the column holds no text.
    private func fitted(_ column: SheetColumn, casting: Bool = false) -> String {
        let value = type == .text && FormulaType(column) != .text ? "nullif(\(expression), '')" : expression
        return isLenient || casting ? "\(isLenient ? "TRY_CAST" : "CAST")(\(value) AS \(column.typeName))" : value
    }

    /// The UPDATE that writes the formula's results into `rows` of `column`.
    func update(_ source: SheetSource, column: Int, rows: SheetPick) -> String {
        let name = source.quoted(column)
        guard isLayered else {
            let target = alias.map { "\(source.table) AS \($0)" } ?? source.table
            return "UPDATE \(target) SET \(name) = \(fitted(source.columns[column]))" + (source.rowidCondition(rows, alias: alias).map { " WHERE " + $0 } ?? "")
        }
        // First every row with what is around it, then the formula over that, then the writing.
        let place = "o.\(source.rowName)"
        var around: String
        switch source.rows {
        case .dense: around = "SELECT rowid AS \(source.rowName), rowid AS \(source.idName), *\(windows.map { ", " + $0 }.joined()) FROM \(source.table)"
        case .listed: around = "SELECT *\(windows.map { ", " + $0 }.joined()) FROM \(source.from("s"))"
        }
        let written = (rows.rows.first ?? 0)...(rows.rows.last ?? 0)
        let first = reach.above.map { max(0, written.lowerBound + min(0, $0)) } ?? 0
        let last = reach.below.map { min(source.rowCount - 1, written.upperBound + max(0, $0)) } ?? source.rowCount - 1
        let bounded = windows.isEmpty ? SheetPick(IndexSet(integersIn: written)) : SheetPick(IndexSet(integersIn: first...max(first, last)))
        var inner = "rowid"
        if case .listed = source.rows { inner = source.rowName }
        if let condition = source.condition(bounded, place: inner) { around += " WHERE " + condition }
        let values: String
        if let step {
            // One row after the other, each with the value of the one before it. (Only the formula's own rows: a sum over
            // others brings those along in `a`.)
            let own = "\(place) BETWEEN \(source.literal(written.lowerBound)) AND \(source.literal(written.upperBound))"
            let start = source.literal(step < 0 ? written.lowerBound - 1 : written.upperBound + 1)
            let type = source.columns[column].typeName
            let seed = "(SELECT CAST(x.\(name) AS \(type)) FROM \(source.from("x")) WHERE \(source.place("x")) = \(start))"
            values = "WITH RECURSIVE a AS MATERIALIZED (\(around)), f(p, r, v) AS (SELECT CAST(\(start) AS BIGINT), CAST(NULL AS BIGINT), \(seed) UNION ALL "
                + "SELECT \(place), o.\(source.idName), \(fitted(source.columns[column], casting: true)) FROM f JOIN a AS o ON \(place) = f.p \(step < 0 ? "+" : "-") 1 AND \(own)) SELECT r, v FROM f WHERE r IS NOT NULL"
        } else {
            values = "SELECT o.\(source.idName) AS r, \(fitted(source.columns[column])) AS v FROM (\(around)) AS o" + (source.condition(rows, place: place).map { " WHERE " + $0 } ?? "")
        }
        return "UPDATE \(source.table) AS t SET \(name) = f.v FROM (\(values)) AS f WHERE t.rowid = f.r"
    }

    /// A query of the value for one row (compiled with `.row`), before it is made to fit the column.
    func select(_ source: SheetSource, row: Int) -> String {
        let condition = source.rowidCondition(SheetPick(IndexSet(integer: row)), alias: alias)
        let from = alias.map { "\(source.table) AS \($0)" } ?? source.table
        return "SELECT \(expression) AS v FROM \(from)" + (condition.map { " WHERE " + $0 } ?? "") + " LIMIT 1"
    }
}
