// What happens to a formula's text while it is typed: a click on a cell puts the cell's address
// into it, the cells it names are marked in the sheet, and the function around the cursor is
// explained. Decisions about text only; nothing here draws.
import Foundation

public enum FormulaEditing {
    /// Cells that a formula names, and where in its text (UTF-16).
    public struct Mention: Equatable, Sendable {
        public var range: Range<Int>
        public var columns: ClosedRange<Int>
        /// `nil`: whole columns.
        public var rows: ClosedRange<Int>?
    }

    public static func isFormula(_ text: String) -> Bool { text.hasPrefix("=") }

    /// The cells a formula names, in the order of its text. `row`: the row the formula is in (rows of the sheet).
    public static func mentions(in text: String, columnNames: [String], row: Int) -> [Mention] {
        guard isFormula(text) else { return [] }
        let tokens = FormulaToken.tokens(in: text), place = FormulaPlace(columnNames: columnNames, row: row, column: 0)
        var mentions: [Mention] = [], at = 0
        while at < tokens.count {
            let token = tokens[at]
            at += 1
            if token.kind == .bracket {
                var name = token.text
                let isOwn = name.hasPrefix("@")
                if isOwn { name.removeFirst() }
                if name.hasPrefix("["), name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
                if let column = place.column(named: name) { mentions.append(Mention(range: token.range, columns: column...column, rows: isOwn ? row...row : nil)) }
                continue
            }
            guard token.kind == .word, at >= tokens.count || tokens[at].kind != .open else { continue }
            if at + 1 < tokens.count, tokens[at].kind == .colon, tokens[at + 1].kind == .word {
                let last = tokens[at + 1]
                if let one = CellWord(token.text), let other = CellWord(last.text) {
                    mentions.append(Mention(range: token.range.lowerBound..<last.range.upperBound, columns: min(one.column.index, other.column.index)...max(one.column.index, other.column.index), rows: min(one.row, other.row)...max(one.row, other.row)))
                    at += 2
                    continue
                }
                if let one = CellWord.column(token.text), let other = CellWord.column(last.text) {
                    mentions.append(Mention(range: token.range.lowerBound..<last.range.upperBound, columns: min(one.index, other.index)...max(one.index, other.index), rows: nil))
                    at += 2
                    continue
                }
            }
            if let cell = CellWord(token.text), cell.column.index < columnNames.count { mentions.append(Mention(range: token.range, columns: cell.column.index...cell.column.index, rows: cell.row...cell.row)) }
            else if let column = place.column(named: token.text) { mentions.append(Mention(range: token.range, columns: column...column, rows: row...row)) }
        }
        return mentions
    }

    /// The text with a reference at the cursor, when a click on a cell means one there: behind an
    /// operator, a parenthesis or a comma, or over the reference that the click before put there
    /// (`pointed`). `nil` where a formula takes none: the click ends the typing.
    public static func pointing(at reference: String, in text: String, caret: Int, pointed: Range<Int>?) -> (text: String, pointed: Range<Int>)? {
        guard isFormula(text), caret >= 1 else { return nil }
        let whole = text as NSString
        if let pointed, pointed.upperBound == caret, pointed.upperBound <= whole.length {
            let new = whole.replacingCharacters(in: NSRange(pointed), with: reference)
            return (new, pointed.lowerBound..<(pointed.lowerBound + reference.utf16.count))
        }
        let tokens = FormulaToken.tokens(in: text)
        guard !tokens.contains(where: { $0.range.lowerBound < caret && caret < $0.range.upperBound }) else { return nil }
        if let before = tokens.last(where: { $0.range.upperBound <= caret }) {
            guard before.kind == .operator && before.text != "%" || before.kind == .open || before.kind == .separator else { return nil }
        }
        if let after = tokens.first(where: { $0.range.lowerBound >= caret }), ![.operator, .close, .separator].contains(after.kind) { return nil }
        let new = whole.replacingCharacters(in: NSRange(location: caret, length: 0), with: reference)
        return (new, caret..<(caret + reference.utf16.count))
    }

    /// The function whose arguments the cursor is in, or whose name is being typed.
    public static func function(at caret: Int, in text: String) -> FormulaFunction? {
        guard isFormula(text) else { return nil }
        var open: [FormulaFunction?] = [], last: FormulaToken?
        for token in FormulaToken.tokens(in: text) where token.range.lowerBound < caret {
            switch token.kind {
            case .open: open.append(last?.kind == .word ? FormulaFunction.named(last!.text) : nil)
            case .close where token.range.upperBound <= caret: _ = open.popLast()
            default: break
            }
            last = token
        }
        if let last, last.kind == .word, last.range.upperBound == caret, last.text.count > 1, let named = FormulaFunction.suggestions(for: last.text, limit: 1).first { return named }
        return open.last(where: { $0 != nil }) ?? nil
    }

    /// Closes what is left open at the end, as Excel does: `=SUM(B1:B4` is `=SUM(B1:B4)`.
    public static func closed(_ text: String) -> String {
        guard isFormula(text) else { return text }
        let tokens = FormulaToken.tokens(in: text)
        guard !tokens.contains(where: { $0.kind == .stray }) else { return text }
        let missing = tokens.filter { $0.kind == .open }.count - tokens.filter { $0.kind == .close }.count
        return missing > 0 ? text + String(repeating: ")", count: missing) : text
    }
}
