// Formulas between two times a table is open as a sheet. The table keeps only what they gave; the formulas are the
// window's, and are kept with its tabs: by the table's path, as the text of a cell and the rows that have it.
// They come back when the table is still the one they were typed into, as far as that can be told: the same
// columns, and as many rows as there were (or more, added at the end).
import DuckDBEngine
import Foundation

public struct PersistedFormula: Codable, Equatable, Sendable {
    public var column: Int
    /// The formula as it reads in the first of its rows, or in `row`.
    public var text: String
    /// Set when it looks at rows above the first one: there it could not be written down.
    public var row: Int?
    /// Its rows, as ranges: the first and the last one of each.
    public var rows: [[Int]]
    public var error: String?
    /// `FormulaRegion.isEmptied`.
    public var isEmptied: Bool?
}

/// The formulas of one table.
public struct PersistedSheet: Codable, Equatable, Sendable {
    public var path: [String]
    public var columns: [String]
    public var rowCount: Int
    /// The highest rowid there was.
    public var highest: Int
    public var formulas: [PersistedFormula]
    /// Formulas that could not be kept: they are about rows by their numbers, and rows had moved.
    public var lost: Int?
}

public struct PersistedSheets: Codable, Equatable, Sendable {
    /// The table that was up.
    public var open: [String]?
    public var tables: [PersistedSheet]

    public init(open: [String]? = nil, tables: [PersistedSheet] = []) {
        self.open = open
        self.tables = tables
    }
}

extension SheetModel {
    /// What there is to keep now; `nil` when no table was ever opened.
    public var persisted: PersistedSheets? {
        let state = PersistedSheets(open: lastPath, tables: keptWithCurrent())
        return state.open == nil && state.tables.isEmpty ? nil : state
    }

    /// Before a table is opened: what an earlier window (or the same one, before it was closed) had.
    public func restore(_ saved: PersistedSheets) {
        lastPath = saved.open
        kept = saved.tables
    }

    /// The kept formulas of the other tables, and those of the table that is open as they are now.
    func keptWithCurrent() -> [PersistedSheet] {
        guard state == .ready, let target, isEditable(target), let source, let expected else { return kept }
        var all = kept.filter { $0.path != target.path }
        guard !book.isEmpty else { return all }
        let whole = source.rowCount > 0 ? IndexSet(integersIn: 0..<source.rowCount) : IndexSet()
        var sheet = PersistedSheet(path: target.path, columns: source.columns.map(\.name), rowCount: source.rowCount, highest: expected.highest, formulas: [])
        for region in book.regions {
            guard let first = region.rows.first else { continue }
            // Opened again the rows are in the table's order. Where that is another one than here, only a formula
            // that every row has, about its own row, still says the same.
            guard isInTableOrder || (region.rows == whole && !region.readsOtherRows) else { sheet.lost = (sheet.lost ?? 0) + 1; continue }
            let row = max(first, region.node.rowsAbove)
            sheet.formulas.append(PersistedFormula(column: region.column, text: region.node.text(at: place(row: row, column: region.column)), row: row == first ? nil : row,
                                                   rows: region.rows.rangeView.map { [$0.lowerBound, $0.upperBound - 1] }, error: region.error, isEmptied: region.isEmptied ? true : nil))
        }
        all.append(sheet)
        return all
    }

    /// The table was just read: its formulas come back, if it is still the same.
    func restoreFormulas() async {
        guard let target, let source, let expected, isEditable(target), let sheet = kept.first(where: { $0.path == target.path }) else { return }
        let added = expected.count - sheet.rowCount
        let isSame = Array(source.columns.map(\.name).prefix(sheet.columns.count)) == sheet.columns
            && (added == 0 && expected.highest <= sheet.highest || added > 0 && expected.highest - sheet.highest == added)
        guard isSame else {
            note = SheetNote(kind: .info, text: "The table was changed since it was open here: its formulas were let go of, their results are still there.")
            return
        }
        var regions: [FormulaRegion] = [], lost = sheet.lost ?? 0
        for formula in sheet.formulas {
            var rows = IndexSet()
            for range in formula.rows where range.count == 2 && range[0] >= 0 && range[0] <= range[1] && range[1] < sheet.rowCount { rows.insert(integersIn: range[0]...range[1]) }
            guard let first = rows.first, source.columns.indices.contains(formula.column),
                  let node = try? FormulaParser.parse(kept: formula.text, at: place(row: max(first, formula.row ?? 0), column: formula.column)) else { lost += 1; continue }
            regions.append(FormulaRegion(column: formula.column, node: node, rows: rows, error: formula.error, isEmptied: formula.isEmptied ?? false))
        }
        book = FormulaBook(regions: regions)
        // (As many rows as before with a lower rowid: DuckDB has closed the gaps of deleted rows, or others are there now.)
        if added == 0, expected.highest < sheet.highest { await keepWhatHolds("The table's rows have changed") }
        if lost > 0 { note = SheetNote(kind: .info, text: "\(lost == 1 ? "One formula was" : "\(lost) formulas were") let go of, because rows have moved; the results are still there.") }
    }

    private func isEditable(_ target: TableSummaryTarget) -> Bool { target.kind == .table && readOnlyReason == nil }
}
