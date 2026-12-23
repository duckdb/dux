// How a sheet names its columns and cells: letters for the columns (A, B … Z, AA …) and
// numbers from 1 for the rows, as every spreadsheet does. Rows and columns are counted from 0
// everywhere else.
import DuckDBEngine
import Foundation

public enum SheetAddress {
    /// The letters of a column: 0 is A, 25 is Z, 26 is AA.
    public static func letters(_ column: Int) -> String {
        var left = max(0, column) + 1
        var letters: [Character] = []
        while left > 0 {
            left -= 1
            letters.append(Character(UnicodeScalar(UInt8(65 + left % 26))))
            left /= 26
        }
        return String(letters.reversed())
    }

    /// The column that letters name, in either case; `nil` for anything but one to three letters.
    public static func column(_ letters: String) -> Int? {
        guard (1...3).contains(letters.utf8.count) else { return nil }
        var column = 0
        for byte in letters.uppercased().utf8 {
            guard (65...90).contains(byte) else { return nil }
            column = column * 26 + Int(byte - 64)
        }
        return column - 1
    }

    /// "C7" for row 6 of column 2.
    public static func cell(row: Int, column: Int) -> String { letters(column) + String(row + 1) }

    /// What the name box says of a selection: "C7", "B2:D9", "B:B" for whole columns.
    public static func name(of selection: GridSelection, rowCount: Int) -> String {
        let columns = selection.columns, rows = selection.rows
        if rowCount > 1, rows.lowerBound == 0, rows.upperBound >= rowCount - 1 {
            return letters(columns.lowerBound) + ":" + letters(columns.upperBound)
        }
        let first = cell(row: rows.lowerBound, column: columns.lowerBound)
        return selection.isSingleCell ? first : first + ":" + cell(row: rows.upperBound, column: columns.upperBound)
    }

    /// The cells that text typed into the name box means: "C7", "b2:d9", "B" or "B:D" for whole columns.
    /// `nil` when it names nothing of a sheet of this size.
    public static func selection(_ text: String, rowCount: Int, columnCount: Int) -> GridSelection? {
        guard rowCount > 0, columnCount > 0 else { return nil }
        let parts = text.replacingOccurrences(of: "$", with: "").split(separator: ":", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard (1...2).contains(parts.count) else { return nil }
        func corner(_ part: String) -> (row: Int?, column: Int)? {
            let head = part.prefix { $0.isLetter }, digits = part.dropFirst(head.count)
            guard let column = column(String(head)), column < columnCount else { return nil }
            if digits.isEmpty { return (nil, column) }
            guard let number = Int(digits), number >= 1 else { return nil }
            return (min(number, rowCount) - 1, column)
        }
        guard let first = corner(parts[0]), let last = corner(parts.last ?? "") else { return nil }
        guard (first.row == nil) == (last.row == nil) else { return nil }
        return GridSelection(anchor: GridCell(row: first.row ?? 0, column: first.column), focus: GridCell(row: last.row ?? rowCount - 1, column: last.column))
    }
}

/// A column of the table a sheet shows, with what editing it has to know.
public struct SheetColumn: Equatable, Sendable {
    public var name: String
    /// DuckDB's name of the type.
    public var typeName: String
    public var typeClass: ColumnClass
    public var isNullable: Bool
    /// A new row that says nothing about the column gets a value from DuckDB.
    public var hasDefault: Bool
    /// Computed by the table itself (`GENERATED ALWAYS AS`): nobody writes to it.
    public var isGenerated: Bool
    /// DuckDB does not change a value of this column in place: it deletes the row and appends
    /// it anew, so that its rowid changes (columns with an index or a key, and lists).
    public var movesRows: Bool

    public init(name: String, typeName: String, typeClass: ColumnClass, isNullable: Bool = true, hasDefault: Bool = false, isGenerated: Bool = false, movesRows: Bool = false) {
        self.name = name
        self.typeName = typeName
        self.typeClass = typeClass
        self.isNullable = isNullable
        self.hasDefault = hasDefault
        self.isGenerated = isGenerated
        self.movesRows = movesRows
    }

    /// It can be empty for a moment, while others in the column get new values.
    var canBeEmptyKey: Bool { movesRows && isNullable && !isGenerated }

    /// Whether DuckDB rewrites a row to change a value of the type, whatever indexes there are.
    public static func typeMovesRows(_ typeName: String) -> Bool {
        let name = typeName.uppercased()
        return name.contains("[") || name.contains("MAP(") || name.contains("VARIANT")
    }
}

public extension GridSelection {
    /// The part of the selection that is in the table; `nil` when none is. (The line for a new row and the place for a
    /// new column can be selected too. `clamped` would answer with the last row, which nobody had selected.)
    func inside(rowCount: Int, columnCount: Int) -> GridSelection? {
        guard rows.lowerBound < rowCount, columns.lowerBound < columnCount else { return nil }
        return clamped(rowCount: rowCount, columnCount: columnCount)
    }
}
