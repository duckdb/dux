// The formulas of a sheet as text and as a tree: `=B2*C2`, `=SUM(B:B)`, `=[@price]*1.21`,
// `=IF(price>100,"dear","cheap")`. The grammar is Excel's, with its precedence (a minus sign
// binds tighter than ^, & comes below +, comparisons below everything); the names of columns
// may be used beside their letters, as in a table of Excel's. Nothing here knows SQL or a
// database: what a tree means in SQL is `FormulaSQL.swift`.
//
// A reference to a row is kept as a distance from the formula's own row unless it was pinned
// with `$`, so that one tree serves every row a formula is filled into.
import Foundation

/// Why a formula cannot be read, in words for the person who typed it.
public struct FormulaError: Error, Equatable, Sendable {
    public var message: String
    /// Where in the text (UTF-16), when it is about a place.
    public var range: Range<Int>?
    public init(_ message: String, at range: Range<Int>? = nil) {
        self.message = message
        self.range = range
    }
}

public struct FormulaColumn: Hashable, Sendable {
    public var index: Int
    /// Pinned with `$`: filling to the right does not move it.
    public var isPinned: Bool
    public init(_ index: Int, isPinned: Bool = false) {
        self.index = index
        self.isPinned = isPinned
    }
}

public enum FormulaRow: Hashable, Sendable {
    /// So many rows below the formula's own (0: the same row; negative: above).
    case offset(Int)
    /// This row wherever the formula is, counted from 0 (`$7` is 6).
    case pinned(Int)

    /// The row that is meant by a formula in row `row`.
    public func row(from row: Int) -> Int {
        switch self {
        case .offset(let distance): return row + distance
        case .pinned(let pinned): return pinned
        }
    }
}

/// A tree of a formula.
public indirect enum FormulaNode: Hashable, Sendable {
    public enum Operator: String, Hashable, Sendable {
        case add = "+", subtract = "-", multiply = "*", divide = "/", power = "^", join = "&"
        case equal = "=", unequal = "<>", less = "<", lessOrEqual = "<=", greater = ">", greaterOrEqual = ">="

        public var isComparison: Bool {
            switch self {
            case .equal, .unequal, .less, .lessOrEqual, .greater, .greaterOrEqual: return true
            default: return false
            }
        }

        var binding: Int {
            switch self {
            case .equal, .unequal, .less, .lessOrEqual, .greater, .greaterOrEqual: return 1
            case .join: return 2
            case .add, .subtract: return 3
            case .multiply, .divide: return 4
            case .power: return 5
            }
        }
    }

    /// As it was typed: "1.50" stays "1.50".
    case number(String)
    case text(String)
    case truth(Bool)
    /// An argument that was left out: `IF(a,,b)`.
    case missing
    case cell(FormulaColumn, FormulaRow)
    /// The column's cell in the formula's own row, by the column's name: `[@price]`, `price`.
    case own(Int, bracketed: Bool)
    case range(FormulaColumn, FormulaRow, FormulaColumn, FormulaRow)
    /// Whole columns: `B:D`.
    case columns(FormulaColumn, FormulaColumn)
    /// A whole column by its name: `[price]`.
    case named(Int)
    /// A reference to a row that was deleted.
    case lost
    case minus(FormulaNode)
    case plus(FormulaNode)
    case percent(FormulaNode)
    case binary(Operator, FormulaNode, FormulaNode)
    /// The name in upper case.
    case call(String, [FormulaNode])
    /// Parentheses, kept as they were typed.
    case group(FormulaNode)

    public var children: [FormulaNode] {
        switch self {
        case .minus(let node), .plus(let node), .percent(let node), .group(let node): return [node]
        case .binary(_, let left, let right): return [left, right]
        case .call(_, let arguments): return arguments
        default: return []
        }
    }

    /// The same tree with `change` applied to every node, from the leaves up.
    public func mapped(_ change: (FormulaNode) -> FormulaNode) -> FormulaNode {
        let inner: FormulaNode
        switch self {
        case .minus(let node): inner = .minus(node.mapped(change))
        case .plus(let node): inner = .plus(node.mapped(change))
        case .percent(let node): inner = .percent(node.mapped(change))
        case .group(let node): inner = .group(node.mapped(change))
        case .binary(let op, let left, let right): inner = .binary(op, left.mapped(change), right.mapped(change))
        case .call(let name, let arguments): inner = .call(name, arguments.map { $0.mapped(change) })
        default: inner = self
        }
        return change(inner)
    }

    /// The tree without the parentheses around it.
    public var bare: FormulaNode {
        if case .group(let node) = self { return node.bare }
        return self
    }

    /// Whether this is `""`, in parentheses or not: how a formula says "an empty cell".
    var isEmptyText: Bool {
        if case .text(let text) = bare { return text.isEmpty }
        return false
    }

    /// The formula in a column `distance` further to the right: references that are not pinned go along.
    /// `nil` when one of them would leave the sheet of `columnCount` columns.
    public func movedRight(by distance: Int, columnCount: Int) -> FormulaNode? {
        guard distance != 0 else { return self }
        var fits = true
        func move(_ column: FormulaColumn) -> FormulaColumn {
            guard !column.isPinned else { return column }
            let index = column.index + distance
            if index < 0 || index >= columnCount { fits = false }
            return FormulaColumn(index)
        }
        let moved = mapped { node in
            switch node {
            case .cell(let column, let row): return .cell(move(column), row)
            case .range(let first, let top, let last, let bottom): return .range(move(first), top, move(last), bottom)
            case .columns(let first, let last): return .columns(move(first), move(last))
            default: return node
            }
        }
        return fits ? moved : nil
    }

    /// Everything the tree refers to.
    public var references: [FormulaReference] {
        var found: [FormulaReference] = []
        func walk(_ node: FormulaNode) {
            switch node {
            case .cell(let column, let row): found.append(FormulaReference(columns: column.index...column.index, rows: .span(row, row)))
            case .own(let column, _): found.append(FormulaReference(columns: column...column, rows: .span(.offset(0), .offset(0))))
            case .range(let first, let top, let last, let bottom):
                found.append(FormulaReference(columns: min(first.index, last.index)...max(first.index, last.index), rows: .span(top, bottom)))
            case .columns(let first, let last): found.append(FormulaReference(columns: min(first.index, last.index)...max(first.index, last.index), rows: .all))
            case .named(let column): found.append(FormulaReference(columns: column...column, rows: .all))
            default: node.children.forEach(walk)
            }
        }
        walk(self)
        return found
    }

    /// How far above its own row it looks: in a row with fewer above it the formula cannot be read as it is.
    var rowsAbove: Int {
        references.reduce(0) { most, reference in
            guard case .span(let first, let last) = reference.rows else { return most }
            return [first, last].reduce(most) { if case .offset(let distance) = $1 { return max($0, -distance) } else { return $0 } }
        }
    }
}

/// What a formula reads: some columns, in some rows.
public struct FormulaReference: Hashable, Sendable {
    public enum Rows: Hashable, Sendable {
        case all
        /// From one row to another, whichever is higher up.
        case span(FormulaRow, FormulaRow)
    }
    public var columns: ClosedRange<Int>
    public var rows: Rows
}

// MARK: - Tokens

public struct FormulaToken: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case number, text, word, bracket, `operator`, open, close, separator, colon
        /// Something no formula has (`{`, `#`), or a quote that is not closed.
        case stray
    }
    public var kind: Kind
    /// For `.text` and `.bracket` what is inside; for the rest as typed.
    public var text: String
    /// UTF-16, in the whole text (the `=` included).
    public var range: Range<Int>

    /// The tokens of a formula's text. A leading `=` is skipped. Never fails.
    public static func tokens(in text: String) -> [FormulaToken] {
        let characters = Array(text)
        var offsets: [Int] = [0]
        offsets.reserveCapacity(characters.count + 1)
        for character in characters { offsets.append(offsets.last! + character.utf16.count) }
        var tokens: [FormulaToken] = []
        var at = 0
        func add(_ kind: Kind, _ content: String, from start: Int) { tokens.append(FormulaToken(kind: kind, text: content, range: offsets[start]..<offsets[at])) }
        func isWordStart(_ character: Character) -> Bool { character.isLetter || character == "_" || character == "$" }
        while at < characters.count, characters[at].isWhitespace { at += 1 }
        if at < characters.count, characters[at] == "=" { at += 1 }
        while at < characters.count {
            let start = at, character = characters[at]
            let next = at + 1 < characters.count ? characters[at + 1] : nil
            if character.isWhitespace { at += 1; continue }
            if character.isASCII, character.isNumber || (character == "." && next?.isNumber == true) {
                while at < characters.count, characters[at].isASCII, characters[at].isNumber || characters[at] == "." { at += 1 }
                if at < characters.count, characters[at] == "e" || characters[at] == "E" {
                    var ahead = at + 1
                    if ahead < characters.count, characters[ahead] == "+" || characters[ahead] == "-" { ahead += 1 }
                    if ahead < characters.count, characters[ahead].isNumber {
                        at = ahead
                        while at < characters.count, characters[at].isNumber { at += 1 }
                    }
                }
                add(.number, String(characters[start..<at]), from: start)
                continue
            }
            if character == "\"" || character == "'" {
                var content = "", closed = false
                at += 1
                while at < characters.count {
                    if characters[at] == character {
                        if at + 1 < characters.count, characters[at + 1] == character { content.append(character); at += 2; continue }
                        at += 1
                        closed = true
                        break
                    }
                    content.append(characters[at])
                    at += 1
                }
                add(closed ? .text : .stray, content, from: start)
                continue
            }
            if character == "[" {
                // [price], [@price], [@[unit price]]
                var content = "", depth = 0, closed = false
                while at < characters.count {
                    let inner = characters[at]
                    at += 1
                    if inner == "[" { depth += 1; if depth == 1 { continue } }
                    if inner == "]" { depth -= 1; if depth == 0 { closed = true; break } }
                    content.append(inner)
                }
                add(closed ? .bracket : .stray, content, from: start)
                continue
            }
            if isWordStart(character) {
                while at < characters.count, isWordStart(characters[at]) || characters[at].isNumber || characters[at] == "." { at += 1 }
                add(.word, String(characters[start..<at]), from: start)
                continue
            }
            at += 1
            switch character {
            case "(": add(.open, "(", from: start)
            case ")": add(.close, ")", from: start)
            case ",", ";": add(.separator, String(character), from: start)
            case ":": add(.colon, ":", from: start)
            case "+", "-", "*", "/", "^", "&", "%": add(.operator, String(character), from: start)
            case "−": add(.operator, "-", from: start)
            case "×": add(.operator, "*", from: start)
            case "÷": add(.operator, "/", from: start)
            case "<", ">", "=", "!":
                let pair = next.map { String(character) + String($0) } ?? ""
                if ["<=", ">=", "<>", "==", "!="].contains(pair) {
                    at += 1
                    add(.operator, pair == "==" ? "=" : pair == "!=" ? "<>" : pair, from: start)
                } else { add(character == "!" ? .stray : .operator, String(character), from: start) }
            case "≤": add(.operator, "<=", from: start)
            case "≥": add(.operator, ">=", from: start)
            case "≠": add(.operator, "<>", from: start)
            default: add(.stray, String(character), from: start)
            }
        }
        return tokens
    }
}

// MARK: - Parsing

/// The columns a formula can name, and where the formula is.
public struct FormulaPlace: Sendable {
    public var columnNames: [String]
    /// The table's name: `sales[price]` may say it.
    public var tableName: String
    public var row: Int
    public var column: Int
    public init(columnNames: [String], tableName: String = "", row: Int, column: Int) {
        self.columnNames = columnNames
        self.tableName = tableName
        self.row = row
        self.column = column
    }

    /// The column of a name: as it is written, else whatever its case.
    public func column(named name: String) -> Int? {
        columnNames.firstIndex(of: name) ?? columnNames.firstIndex { $0.compare(name, options: .caseInsensitive) == .orderedSame }
    }
}

/// `$B$7`, `b7`: the parts of a word that is a cell's address.
struct CellWord: Equatable {
    var column: FormulaColumn
    /// Counted from 0.
    var row: Int
    var rowIsPinned: Bool

    init?(_ word: String) {
        var rest = Substring(word)
        let columnPinned = rest.first == "$"
        if columnPinned { rest.removeFirst() }
        let letters = rest.prefix { $0.isASCII && $0.isLetter }
        rest.removeFirst(letters.count)
        let rowPinned = rest.first == "$"
        if rowPinned { rest.removeFirst() }
        guard let index = SheetAddress.column(String(letters)), (1...10).contains(rest.count), rest.allSatisfy({ $0.isASCII && $0.isNumber }),
              let number = Int(rest), number >= 1 else { return nil }
        column = FormulaColumn(index, isPinned: columnPinned)
        row = number - 1
        rowIsPinned = rowPinned
    }

    /// `B`, `$B`: the column alone, as in `B:B`.
    static func column(_ word: String) -> FormulaColumn? {
        let pinned = word.hasPrefix("$")
        return SheetAddress.column(pinned ? String(word.dropFirst()) : word).map { FormulaColumn($0, isPinned: pinned) }
    }
}

public struct FormulaParser {
    private let place: FormulaPlace
    private let tokens: [FormulaToken]
    private let end: Int
    private var at = 0

    /// The tree of a formula (`=…`; the sign may be left out) typed into the cell of `place`.
    public static func parse(_ text: String, at place: FormulaPlace) throws -> FormulaNode {
        let tokens = FormulaToken.tokens(in: text)
        guard !tokens.isEmpty else { throw FormulaError("Type a formula after the =, for instance =SUM(A:A).") }
        if let stray = tokens.first(where: { $0.kind == .stray }) { throw FormulaError(complaint(about: stray, in: text), at: stray.range) }
        var parser = FormulaParser(place: place, tokens: tokens, end: text.utf16.count)
        let node = try parser.expression(binding: 1)
        if let extra = parser.current {
            throw FormulaError(extra.kind == .close ? "There is a closing parenthesis too many." : "An operator is missing before “\(extra.text)”.", at: extra.range)
        }
        return node
    }

    /// The tree of a formula the app wrote down itself (`FormulaNode.text`): it may have lost cells, which nobody can type.
    static func parse(kept text: String, at place: FormulaPlace) throws -> FormulaNode {
        let text = text.replacingOccurrences(of: "#REF!", with: lostWord)
        var parser = FormulaParser(place: place, tokens: FormulaToken.tokens(in: text), end: text.utf16.count)
        parser.readsLost = true
        let node = try parser.expression(binding: 1)
        guard parser.current == nil else { throw FormulaError("The formula cannot be read.") }
        return node
    }
    private static let lostWord = "LOST_REFERENCE"
    private var readsLost = false

    private static func complaint(about token: FormulaToken, in text: String) -> String {
        switch (text as NSString).substring(with: NSRange(token.range.lowerBound..<token.range.upperBound)).first {
        case "\"": return "The text is missing its closing quote."
        case "'": return "The text is missing its closing quote."
        case "[": return "The column's name is missing its closing bracket."
        case "{", "}": return "Lists in braces cannot be used in a formula."
        case "#": return "The formula refers to a cell that is gone."
        case "!": return "Another sheet's or table's cells cannot be used in a formula yet."
        default: return "“\(token.text)” cannot be used in a formula."
        }
    }

    private init(place: FormulaPlace, tokens: [FormulaToken], end: Int) {
        self.place = place
        self.tokens = tokens
        self.end = end
    }

    private var current: FormulaToken? { at < tokens.count ? tokens[at] : nil }
    private func peek(_ distance: Int = 1) -> FormulaToken? { at + distance < tokens.count ? tokens[at + distance] : nil }

    private mutating func expression(binding: Int) throws -> FormulaNode {
        var left = try prefixed()
        while let token = current, token.kind == .operator, let op = FormulaNode.Operator(rawValue: token.text), op.binding >= binding {
            at += 1
            let right = try expression(binding: op.binding + 1)
            left = .binary(op, left, right)
        }
        return left
    }

    private mutating func prefixed() throws -> FormulaNode {
        if let token = current, token.kind == .operator, token.text == "-" || token.text == "+" {
            at += 1
            let inner = try prefixed()
            return token.text == "-" ? .minus(inner) : .plus(inner)
        }
        var node = try primary()
        while let token = current, token.kind == .operator, token.text == "%" {
            at += 1
            node = .percent(node)
        }
        return node
    }

    private mutating func primary() throws -> FormulaNode {
        guard let token = current else {
            throw FormulaError(tokens.last.map { "Something is missing after “\($0.kind == .text ? "\"" : $0.text)”." } ?? "The formula is empty.", at: end..<end)
        }
        at += 1
        switch token.kind {
        case .number:
            guard Double(token.text) != nil else { throw FormulaError("“\(token.text)” is not a number.", at: token.range) }
            return .number(token.text)
        case .text: return .text(readsLost ? token.text.replacingOccurrences(of: Self.lostWord, with: "#REF!") : token.text)
        case .open:
            let inner = try expression(binding: 1)
            guard current?.kind == .close else { throw FormulaError("A closing parenthesis is missing.", at: current?.range ?? end..<end) }
            at += 1
            return .group(inner)
        case .bracket: return try bracketed(token)
        case .word: return try word(token)
        case .operator: throw FormulaError("Something is missing before “\(token.text)”.", at: token.range)
        case .close, .separator, .colon, .stray: throw FormulaError("“\(token.text)” is not expected here.", at: token.range)
        }
    }

    private func bracketed(_ token: FormulaToken) throws -> FormulaNode {
        var name = token.text.trimmingCharacters(in: .whitespaces)
        let own = name.hasPrefix("@")
        if own { name = String(name.dropFirst()).trimmingCharacters(in: .whitespaces) }
        if name.hasPrefix("["), name.hasSuffix("]"), name.count >= 2 { name = String(name.dropFirst().dropLast()) }
        guard let column = place.column(named: name) else { throw FormulaError("There is no column “\(name)”.", at: token.range) }
        return own ? .own(column, bracketed: true) : .named(column)
    }

    private mutating func word(_ token: FormulaToken) throws -> FormulaNode {
        if readsLost, token.text == Self.lostWord { return .lost }
        if current?.kind == .open { return try call(token) }
        if let next = current, next.kind == .bracket {
            // sales[price]: this table's, or not yet.
            guard token.text.compare(place.tableName, options: .caseInsensitive) == .orderedSame else {
                throw FormulaError("A formula reads this table only: “\(token.text)” is another one.", at: token.range)
            }
            at += 1
            return try bracketed(next)
        }
        if current?.kind == .colon { return try range(from: token) }
        if let cell = CellWord(token.text) {
            if cell.column.index < place.columnNames.count { return .cell(cell.column, row(of: cell)) }
            // A column may be called q1 in a table that has no column Q.
            if let column = place.column(named: token.text) { return .own(column, bracketed: false) }
            throw outside(cell.column, token)
        }
        switch token.text.uppercased() {
        case "TRUE" where place.column(named: token.text) == nil: return .truth(true)
        case "FALSE" where place.column(named: token.text) == nil: return .truth(false)
        default: break
        }
        if let column = place.column(named: token.text) { return .own(column, bracketed: false) }
        if let letters = CellWord.column(token.text), letters.index < place.columnNames.count {
            let name = SheetAddress.letters(letters.index)
            throw FormulaError("“\(token.text)” needs a row: \(name)\(place.row + 1) for one cell, \(name):\(name) for the whole column.", at: token.range)
        }
        throw FormulaError("There is no column “\(token.text)”. Text goes in quotes: \"\(token.text)\".", at: token.range)
    }

    private func row(of cell: CellWord) -> FormulaRow { cell.rowIsPinned ? .pinned(cell.row) : .offset(cell.row - place.row) }

    private func outside(_ column: FormulaColumn, _ token: FormulaToken) -> FormulaError {
        let last = SheetAddress.letters(max(0, place.columnNames.count - 1))
        return FormulaError("There is no column \(SheetAddress.letters(column.index)): the last one is \(last).", at: token.range)
    }

    private mutating func range(from first: FormulaToken) throws -> FormulaNode {
        at += 1
        guard let last = current, last.kind == .word else {
            throw FormulaError("The end of the range is missing after the colon.", at: current?.range ?? end..<end)
        }
        at += 1
        if let top = CellWord(first.text), let bottom = CellWord(last.text) {
            for (cell, token) in [(top, first), (bottom, last)] where cell.column.index >= place.columnNames.count { throw outside(cell.column, token) }
            return .range(top.column, row(of: top), bottom.column, row(of: bottom))
        }
        if let left = CellWord.column(first.text), let right = CellWord.column(last.text) {
            for (column, token) in [(left, first), (right, last)] where column.index >= place.columnNames.count { throw outside(column, token) }
            return .columns(left, right)
        }
        throw FormulaError("“\(first.text):\(last.text)” is not a range. Ranges look like B2:B9 or B:B.", at: first.range.lowerBound..<last.range.upperBound)
    }

    private mutating func call(_ name: FormulaToken) throws -> FormulaNode {
        let open = current!.range
        at += 1
        var arguments: [FormulaNode] = []
        if current?.kind == .close { at += 1; return .call(name.text.uppercased(), []) }
        while true {
            if let token = current, token.kind == .separator || token.kind == .close { arguments.append(.missing) } else { arguments.append(try expression(binding: 1)) }
            guard let token = current else { throw FormulaError("\(name.text.uppercased())( is missing its closing parenthesis.", at: open) }
            at += 1
            switch token.kind {
            case .separator: continue
            case .close: return .call(name.text.uppercased(), arguments)
            default: throw FormulaError("A comma or an operator is missing before “\(token.text)”.", at: token.range)
            }
        }
    }
}

// MARK: - Writing a tree as text

public extension FormulaNode {
    /// The formula as it reads in the cell of `place`, with its `=`.
    func text(at place: FormulaPlace) -> String { "=" + written(at: place, binding: 0) }

    private func written(at place: FormulaPlace, binding: Int) -> String {
        func address(_ column: FormulaColumn, _ row: FormulaRow) -> String {
            var pin = ""
            if case .pinned = row { pin = "$" }
            return letters(column) + pin + String(max(0, row.row(from: place.row)) + 1)
        }
        func letters(_ column: FormulaColumn) -> String { (column.isPinned ? "$" : "") + SheetAddress.letters(column.index) }
        func name(_ column: Int) -> String { place.columnNames.indices.contains(column) ? place.columnNames[column] : "?" }
        switch self {
        case .number(let digits): return digits
        case .text(let text): return "\"" + text.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        case .truth(let value): return value ? "TRUE" : "FALSE"
        case .missing: return ""
        case .lost: return "#REF!"
        case .cell(let column, let row): return row.row(from: place.row) < 0 ? "#REF!" : address(column, row)
        case .own(let column, let bracketed):
            let name = name(column)
            if !bracketed { return name }
            let plain = name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" }
            return plain ? "[@\(name)]" : "[@[\(name)]]"
        case .named(let column): return "[\(name(column))]"
        case .columns(let first, let last): return letters(first) + ":" + letters(last)
        case .range(let first, let top, let last, let bottom):
            // (What there is of it: a stretch that begins above the first row begins with the first.)
            guard max(top.row(from: place.row), bottom.row(from: place.row)) >= 0 else { return "#REF!" }
            return address(first, top) + ":" + address(last, bottom)
        case .group(let node): return "(" + node.written(at: place, binding: 0) + ")"
        case .minus(let node): return "-" + node.written(at: place, binding: 6)
        case .plus(let node): return "+" + node.written(at: place, binding: 6)
        case .percent(let node): return node.written(at: place, binding: 7) + "%"
        case .call(let name, let arguments): return name + "(" + arguments.map { $0.written(at: place, binding: 0) }.joined(separator: ",") + ")"
        case .binary(let op, let left, let right):
            let text = left.written(at: place, binding: op.binding) + op.rawValue + right.written(at: place, binding: op.binding + 1)
            return op.binding < binding ? "(" + text + ")" : text
        }
    }
}
