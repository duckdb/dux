// How a sheet is changed. Every edit is one transaction, whatever it consists of: the rows are
// looked at (somebody else may have changed the table), what was there is put aside for Undo (in
// a temporary table, so that every value comes back exactly), the statements run, the formulas
// that depend on it are calculated, and all of it is committed, or none of it is; the sheet is
// then what it was as well (`edit`, `SheetEdit`).
//
// DuckDB moves a row to another rowid when a value with an index or a list changes, and rows
// that are written get their rowids with the commit. Until then they have temporary ones, above
// all others and in the order they were written in: the edit follows them by those, and puts the
// final ones in their place when it is committed (`placeWrittenRows`).
import DuckDBEngine
import Foundation

/// What Undo does.
enum SheetChange {
    /// Cells get the values of a table (`p`, and a column for each of `columns`).
    case cells(table: String, columns: [Int], rows: IndexSet)
    /// Rows go.
    case remove(rows: IndexSet)
    /// Rows come back where they were, from a table (`p`, and every column that can be written).
    case restore(table: String, rows: IndexSet)
    case dropColumn(String)
    case addColumn(String, type: String)
    case rename(from: String, to: String)

    var table: String? {
        switch self {
        case .cells(let table, _, _), .restore(let table, _): return table
        default: return nil
        }
    }
}

struct UndoStep {
    var label: String
    var changes: [SheetChange]
    /// The formulas as they were.
    var book: FormulaBook
    var tables: [String] { changes.compactMap(\.table) }
}

/// What an edit has changed so far, and what the sheet was before it.
struct SheetEdit {
    let generation: Int
    let source: SheetSource?
    let book: FormulaBook
    let sort: SortKey?
    let orderTable: String?
    let isInTableOrder: Bool
    let undoSteps: [UndoStep], redoSteps: [UndoStep]

    /// The highest rowid before it. What is above was written by it.
    let highest: Int
    /// The highest rowid so far.
    var newest: Int
    /// The rows were compared with what the sheet knows of them.
    var isChecked = false
    /// Rows were added, deleted or moved to other rowids.
    var touchesRows = false
    /// A list of the rows that belongs to this edit, so that places in it can be changed.
    var list: String?
    /// Rows that were added to a table without gaps, and are in no list yet.
    var added: Added?
    /// The same once they are in a list, as long as nothing else has happened to the rows.
    var grown: Added?
    struct Added {
        /// The rowid of the first row, and how many rows there were before.
        var start: Int, count: Int
        /// The new ones have rowids above this.
        var above: Int
    }
    /// Temporary tables nobody needs when it is committed.
    var dropped: [String] = []
    var movesPlaces = false, changesColumns = false
    /// How often formulas were calculated, and what went wrong each time in the attempt before.
    var calculations = 0
    let failures: [Int: Failures]
    /// A key was refused because another row has it.
    var collides = false
    /// It was in the attempt before, and may be only on the way: rows are written one after the other, and one can get
    /// what another still has, though in the end all of them are different. So the cells are empty first.
    let emptiesKeys: Bool
    /// To be done when it is committed.
    var afterwards: [@MainActor () async -> Void] = []

    @MainActor init(_ sheet: SheetModel, failures: [Int: Failures], emptiesKeys: Bool) {
        generation = sheet.generation
        source = sheet.source
        book = sheet.book
        sort = sheet.sort
        orderTable = sheet.orderTable
        isInTableOrder = sheet.isInTableOrder
        undoSteps = sheet.undoSteps
        redoSteps = sheet.redoSteps
        highest = sheet.expected?.highest ?? -1
        newest = highest
        self.failures = failures
        self.emptiesKeys = emptiesKeys
    }
}

/// Formulas that could not be calculated the first time. The next time each cell is on its own: a result that does not
/// fit leaves its cell empty, and the others have theirs. What fails then too is empty altogether.
struct Failures {
    private(set) var errors: [Int: FormulaError] = [:]
    private var hopeless = Set<Int>()

    /// False when there is nothing left to try.
    fileprivate mutating func add(_ failure: CalculationFailure) -> Bool {
        if errors[failure.region] != nil { return hopeless.insert(failure.region).inserted }
        errors[failure.region] = failure.error
        return true
    }
    init() {}
    /// The formulas of a book that have failed before.
    init(_ book: FormulaBook) {
        for index in book.regions.indices {
            guard let error = book.regions[index].error else { continue }
            errors[index] = FormulaError(error)
            if book.regions[index].isEmptied { hopeless.insert(index) }
        }
    }
    func isHopeless(_ region: Int) -> Bool { hopeless.contains(region) }
}

/// A formula could not be calculated.
private struct CalculationFailure: Error {
    /// Which of the edit's calculations it was.
    var calculation: Int
    var region: Int
    var error: FormulaError
}

private struct ChangedOutside: Error {}

/// Where the sheet is copied from and pasted to: text for everybody, and the formulas for the sheet itself.
public struct SheetClip: Equatable, Sendable {
    /// Row after row; `nil` is an empty cell.
    public var cells: [[String?]]
    /// The formulas among them, seen from their own rows, with the column they were in.
    var formulas: [[FormulaNode?]] = []
    var firstColumn = 0

    public init(cells: [[String?]]) { self.cells = cells }

    /// What other programs put on the clipboard for cells: lines with tabs between the values, in quotes when they
    /// hold a tab or a line break themselves.
    public init(text: String) {
        var rows: [[String?]] = [], row: [String?] = [], field = "", quoted = false, wasQuoted = false
        let characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        func endField() { row.append(field.isEmpty && !wasQuoted ? nil : field); field = ""; wasQuoted = false }
        var at = 0
        while at < characters.count {
            let character = characters[at]
            if quoted {
                if character == "\"" {
                    if at + 1 < characters.count, characters[at + 1] == "\"" { field.append("\""); at += 1 } else { quoted = false }
                } else { field.append(character) }
            } else if character == "\"", field.isEmpty, !wasQuoted { quoted = true; wasQuoted = true } else if character == "\t" { endField() } else if character == "\n" { endField(); rows.append(row); row = [] } else { field.append(character) }
            at += 1
        }
        if !field.isEmpty || wasQuoted || !row.isEmpty { endField(); rows.append(row) }
        cells = rows
    }

    /// The cells as text for other programs.
    public var text: String {
        cells.map { row in
            row.map { cell in
                guard let cell else { return "" }
                return cell.contains(where: { "\t\n\r\"".contains($0) }) ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: "\t")
        }.joined(separator: "\n")
    }
}

extension SheetModel {
    /// The most rows that are changed one by one (a column with an index: DuckDB moves the rows).
    static let movingRowLimit = 5_000
    /// The most cells whose formulas are calculated one by one.
    static let singleCellLimit = 5_000
    /// The most rows of a running calculation (each row from the one before).
    static let runningRowLimit = 1_000_000
    static let undoLimit = 100
    static let pasteLimit = 1_000_000

    // MARK: transactions

    private func begin() async throws { _ = try await read("BEGIN TRANSACTION") }
    private func rollback() async {
        pendingStatements = []
        _ = try? await read("ROLLBACK")
    }
    private func commit() async throws {
        do { _ = try await read("COMMIT") } catch { throw noticed(error) }
        statements.append(contentsOf: pendingStatements)
        pendingStatements = []
        if statements.count > 200 { statements.removeFirst(statements.count - 200) }
    }

    /// A statement that changes the table, for the list of what the sheet has run.
    private func write(_ sql: String) async throws {
        do { _ = try await read(sql) } catch { throw noticed(error) }
        if pendingStatements.count < 20 { pendingStatements.append(SheetStatement(sql: sql, more: 0, date: Date())) } else { pendingStatements[pendingStatements.count - 1].more += 1 }
    }

    private func noticed(_ error: Error) -> Error {
        if case .sql(let failure)? = error as? EngineError, failure.type == "Constraint", failure.message.lowercased().contains("duplicate key") { running?.collides = true }
        return error
    }

    /// (Once in an edit: after that its own rows are among them, and nobody else's can be.)
    private func demandUnchanged() async throws {
        guard running?.isChecked != true else { return }
        guard try await readExpectation() == expected else { throw ChangedOutside() }
        running?.isChecked = true
    }

    /// What is said when rows or columns moved between asking for an edit and its turn.
    public static let hasMoved = FormulaError("Rows or columns have moved in the meantime: nothing was written. Look whether this is still the right place.")
    static let hasGone = FormulaError("Another table was opened in the meantime: nothing was written.")
    private static let cannotFollow = FormulaError("The table's rows are not where they were expected: nothing was written.")

    /// Runs an edit in its turn, in one transaction. Gives what was wrong; then nothing was written, and the sheet, its
    /// formulas and what Undo would do are as they were.
    ///
    /// The body can run more than once: again when a formula could not be calculated (`Failures`: the next time that one
    /// is taken cell by cell, or is empty), when a key was taken (`emptiesKeys`), and when DuckDB has numbered the rows anew.
    /// - Parameter anywhere: it is not about places in the sheet, so that it does not matter whether those are others now.
    private func edit(anywhere: Bool = false, _ body: @escaping @MainActor () async throws -> Void) async -> FormulaError? {
        let asked = layout, table = generation
        return await serially { [self] in
            guard generation == table else { return Self.hasGone }
            guard state == .ready, source != nil else { return FormulaError("No table is open.") }
            guard anywhere || layout == asked else { return Self.hasMoved }
            if let readOnlyReason { return FormulaError(readOnlyReason) }
            note = nil
            let rowsBefore = rowCount
            var changesColumns = false
            // (The list of tables says how many rows each has.)
            defer { if rowCount != rowsBefore || changesColumns { onCatalogChange?() } }
            var failures: [Int: Failures] = [:], isFollowed = false, emptiesKeys = false
            /// Whether the cells of keys were still to be emptied.
            @MainActor func canEmptyKeys() -> Bool {
                guard !emptiesKeys, running?.collides == true, columns.contains(where: \.canBeEmptyKey) else { return false }
                emptiesKeys = true
                return true
            }
            while true {
                do {
                    running = SheetEdit(self, failures: failures, emptiesKeys: emptiesKeys)
                    try await begin()
                    try await body()
                    try await commit()
                } catch let failure as CalculationFailure {
                    let again = canEmptyKeys()
                    await takeBack()
                    if again { continue }
                    if failures[failure.calculation, default: Failures()].add(failure) { continue }
                    invalidate()
                    return failure.error
                } catch is ChangedOutside {
                    await takeBack()
                    // (DuckDB numbers the rows anew when it closes the gaps of deleted ones: the same rows, and the edit is still meant.)
                    if !isFollowed {
                        isFollowed = true
                        if (try? await followRenumbering()) == true { continue }
                    }
                    if let target { do { try await readAgain(target) } catch { state = .failed(words(for: error).message) } }
                    return FormulaError("The table was changed outside the sheet in the meantime. It has been read again; nothing was written.")
                } catch {
                    let again = canEmptyKeys()
                    await takeBack()
                    if again { continue }
                    invalidate()
                    return words(for: error)
                }
                changesColumns = running?.changesColumns ?? false
                await settle()
                invalidate()
                return nil
            }
        }
    }

    /// Nothing of the edit is left, in the table or here.
    private func takeBack() async {
        await rollback()
        guard let edit = running else { return }
        running = nil
        // (The window may have closed the database meanwhile.)
        guard edit.generation == generation else { return }
        source = edit.source
        if book != edit.book { book = edit.book }
        sort = edit.sort
        orderTable = edit.orderTable
        isInTableOrder = edit.isInTableOrder
        undoSteps = edit.undoSteps
        redoSteps = edit.redoSteps
        note = nil
    }

    /// The edit is committed: the rows it has written have their rowids now.
    private func settle() async {
        guard let edit = running else { return }
        running = nil
        if edit.movesPlaces { layout += 1 }
        guard edit.generation == generation else { return }
        do {
            if edit.touchesRows {
                do { try await placeWrittenRows(edit) } catch { try await startOver() }
            } else { try await lookForChanges() }
        } catch { state = .failed(words(for: error).message) }
        drop(edit.dropped)
        for work in edit.afterwards { await work() }
    }

    // MARK: writing cells

    /// Cells that get new values or formulas.
    private struct CellWrite {
        var columns: [Int]
        var rows: IndexSet
        /// The UPDATE for some of the rows; `nil` when only formulas are written.
        var statement: ((SheetPick) throws -> String)?
        var book: FormulaBook
        /// The columns whose cells in `rows` have a new formula.
        var fresh: [Int] = []
        /// What was typed, for the words of an error.
        var text: String?
    }

    private func demandWritable(_ columns: [Int]) throws {
        guard columns.allSatisfy(self.columns.indices.contains) else { throw Self.hasMoved }
        for column in columns where self.columns[column].isGenerated { throw FormulaError("\(self.columns[column].name) is calculated by the table itself and cannot be changed.") }
    }

    /// Rows as a statement picks them; scattered ones are put into a temporary table first.
    private func pick(_ rows: IndexSet) async throws -> SheetPick {
        guard rows.rangeView.count > SheetPick.rangeLimit else { return SheetPick(rows) }
        let table = newTable("pick")
        _ = try await read("CREATE TEMP TABLE \(table) (p BIGINT)")
        var batch: [String] = []
        for range in rows.rangeView {
            batch.append("SELECT unnest(range(\(range.lowerBound), \(range.upperBound)))")
            if batch.count == 500 { _ = try await read("INSERT INTO \(table) " + batch.joined(separator: " UNION ALL ")); batch = [] }
        }
        if !batch.isEmpty { _ = try await read("INSERT INTO \(table) " + batch.joined(separator: " UNION ALL ")) }
        return SheetPick(rows, staged: table)
    }

    /// Writes cells and calculates what depends on them. Gives what would undo it.
    private func write(_ cells: CellWrite) async throws -> SheetChange {
        guard let source else { throw EngineError.closed }
        try demandWritable(cells.columns)
        var book = cells.book
        var fresh: [Int: IndexSet] = [:]
        for column in cells.fresh {
            for index in book.regions.indices where book.regions[index].column == column {
                let rows = book.regions[index].rows.intersection(cells.rows)
                if !rows.isEmpty { fresh[index] = rows }
            }
        }
        let valued = cells.statement == nil ? [] : cells.columns.filter { !cells.fresh.contains($0) }
        let steps = try book.steps(after: Dictionary(uniqueKeysWithValues: valued.map { ($0, cells.rows) }), fresh: fresh)
        let moves = cells.statement != nil && cells.columns.contains { source.columns[$0].movesRows }
        guard !moves || cells.rows.count <= Self.movingRowLimit else {
            throw FormulaError("DuckDB writes these rows one by one, because the column has an index, a key or lists: change up to \(Words.count(Self.movingRowLimit)) of them at once.")
        }
        let saved = newTable("undo")
        try await demandUnchanged()
        if running?.added != nil { _ = try await ownList() }
        let picked = try await pick(cells.rows)
        try await save(cells.columns, picked, into: saved)
        try await emptyKeys(keys(of: steps, book).merging(cells.columns.map { ($0, cells.rows) }) { $0.union($1) })
        if let statement = cells.statement {
            do {
                if moves {
                    for row in cells.rows { try await write(statement(SheetPick(IndexSet(integer: row)))) }
                } else { try await write(statement(picked)) }
            } catch {
                guard let text = cells.text, let column = cells.columns.first else { throw error }
                throw words(for: error, column: column, text: text)
            }
            if moves { try await settle(moved: Array(cells.rows)) }
        }
        do { try await calculate(steps, &book, areKeysEmpty: true) } catch let failure as CalculationFailure where fresh[failure.region] != nil {
            // A formula that was just typed is refused; one that was there before loses its result, and says so.
            throw failure.error
        }
        book.join()
        self.book = book
        return .cells(table: saved, columns: cells.columns, rows: cells.rows)
    }

    /// Puts cells aside.
    private func save(_ columns: [Int], _ picked: SheetPick, into table: String) async throws {
        guard let source else { return }
        let names = columns.enumerated().map { "x.\(source.quoted($0.element)) AS c\($0.offset)" }.joined(separator: ", ")
        let place = source.place("x")
        _ = try await read("CREATE TEMP TABLE \(table) AS SELECT \(place) - \(source.literal(0)) AS p, \(names) FROM \(source.from("x"))" + (source.condition(picked, place: place).map { " WHERE " + $0 } ?? ""))
    }

    /// The cells that are going to be calculated, by column.
    private func keys(of steps: [FormulaStep], _ book: FormulaBook) -> [Int: IndexSet] {
        var cells: [Int: IndexSet] = [:]
        for step in steps { for (index, region) in step.regions.enumerated() { cells[book.regions[region].column, default: []].formUnion(step.rows[index]) } }
        return cells
    }

    /// Empties those of the cells that are keys, when that is what is to be tried (`SheetEdit.emptiesKeys`).
    private func emptyKeys(_ cells: [Int: IndexSet]) async throws {
        guard running?.emptiesKeys == true else { return }
        if running?.added != nil { _ = try await ownList() }
        for (column, rows) in cells.sorted(by: { $0.key < $1.key }) where columns.indices.contains(column) && columns[column].canBeEmptyKey && rows.count <= Self.singleCellLimit {
            guard let source else { throw EngineError.closed }
            for row in rows { try await write("UPDATE \(source.table) SET \(source.quoted(column)) = NULL WHERE \(source.rowidCondition(SheetPick(IndexSet(integer: row))) ?? "true")") }
            try await settle(moved: Array(rows))
        }
    }

    /// Calculates formulas, in the transaction that is open.
    private func calculate(_ steps: [FormulaStep], _ book: inout FormulaBook, _ given: Failures? = nil, areKeysEmpty: Bool = false) async throws {
        let calculation = running?.calculations ?? 0
        running?.calculations += 1
        let failed = given ?? running?.failures[calculation] ?? Failures()
        if !steps.isEmpty, running?.added != nil { _ = try await ownList() }
        if !areKeysEmpty { try await emptyKeys(keys(of: steps, book)) }
        for step in steps {
            for region in step.regions { try demandWritable([book.regions[region].column]) }
            if step.regions.count == 1 {
                let index = step.regions[0], rows = step.rows[0]
                let region = book.regions[index]
                guard let source, let first = rows.first, let last = rows.last else { continue }
                let error = failed.errors[index]
                // (Rows that move are written one by one, or it could not be told which went where.)
                let isOneStatement = !source.columns[region.column].movesRows || rows.count == 1
                if isOneStatement, let error = failed.isHopeless(index) ? error : region.node.hasLost ? FormulaError("The formula refers to a row that was deleted.") : nil {
                    do { try await write("UPDATE \(source.table) SET \(source.quoted(region.column)) = NULL" + (source.rowidCondition(try await pick(rows)).map { " WHERE " + $0 } ?? "")) } catch {
                        throw CalculationFailure(calculation: calculation, region: index, error: words(for: error))
                    }
                    if source.columns[region.column].movesRows { try await settle(moved: [first]) }
                    if region.node.hasLost { book.setError(error.message, at: index) } else { book.giveUp(rows, at: index, error.message) }
                    continue
                }
                do {
                    if isOneStatement {
                        do {
                            if let direction = step.direction, rows.count > 1 {
                                guard rows.count <= Self.runningRowLimit else { throw FormulaError("Each row is calculated from the one before it here: that is done for up to \(Words.count(Self.runningRowLimit)) rows. A SUM like SUM(B$1:B2) has no such limit.") }
                                for range in direction < 0 ? Array(rows.rangeView) : rows.rangeView.reversed() {
                                    var compiled = try FormulaCompiler.compile(region.node, source: source, column: region.column, placement: .rows(range.lowerBound...(range.upperBound - 1)), step: direction)
                                    compiled.isLenient = error != nil
                                    try await write(compiled.update(source, column: region.column, rows: SheetPick(IndexSet(integersIn: range))))
                                }
                            } else {
                                var compiled = try FormulaCompiler.compile(region.node, source: source, column: region.column, placement: rows.count == 1 ? .row(first) : .rows(first...last))
                                compiled.isLenient = error != nil
                                try await write(compiled.update(source, column: region.column, rows: try await pick(rows)))
                            }
                            if source.columns[region.column].movesRows { try await settle(moved: [first]) }
                            // (Calculated in some of its rows only, the others are still as they were.)
                            if error != nil || rows == region.rows { book.setError(error?.message, at: index) }
                            continue
                        } catch is FormulaCompiler.RowByRow {}
                    }
                } catch { throw CalculationFailure(calculation: calculation, region: index, error: words(for: error)) }
            }
            try await calculateRowByRow(step, &book, failed, calculation)
        }
    }

    /// Columns that need each other's results from row to row, and whatever has no single statement.
    private func calculateRowByRow(_ step: FormulaStep, _ book: inout FormulaBook, _ failed: Failures, _ calculation: Int) async throws {
        let count = step.rows.reduce(0) { $0 + $1.count }
        guard count <= Self.singleCellLimit else {
            throw CalculationFailure(calculation: calculation, region: step.regions[0], error: FormulaError("These cells have to be calculated one by one, which is done for up to \(Words.count(Self.singleCellLimit)) of them; here are \(Words.count(count))."))
        }
        let all = step.rows.reduce(into: IndexSet()) { $0.formUnion($1) }
        // (Rows that have moved are looked for right away when a formula may read them, or else all at once.)
        let isApart = step.regions.count == 1 && !book.regions[step.regions[0]].readsOtherRows
        var moved: [Int] = []
        for row in step.direction == 1 ? Array(all.reversed()) : Array(all) {
            for (index, region) in step.regions.enumerated() where step.rows[index].contains(row) {
                guard let source else { return }
                let column = book.regions[region].column, picked = SheetPick(IndexSet(integer: row))
                let error = failed.errors[region]
                do {
                    let isLost = book.regions[region].node.hasLost
                    if failed.isHopeless(region) || isLost {
                        try await write("UPDATE \(source.table) SET \(source.quoted(column)) = NULL WHERE \(source.rowidCondition(picked) ?? "true")")
                        if isLost { book.setError("The formula refers to a row that was deleted.", at: region) } else { book.giveUp(picked.rows, at: region, error?.message ?? "") }
                    } else {
                        var compiled = try FormulaCompiler.compile(book.regions[region].node, source: source, column: column, placement: .row(row))
                        compiled.isLenient = error != nil
                        try await write(compiled.update(source, column: column, rows: picked))
                        if error != nil || step.rows[index] == book.regions[region].rows { book.setError(error?.message, at: region) }
                    }
                    if source.columns[column].movesRows { if isApart { moved.append(row) } else { try await settle(moved: [row]) } }
                } catch { throw CalculationFailure(calculation: calculation, region: region, error: words(for: error)) }
            }
        }
        if !moved.isEmpty { try await settle(moved: moved) }
    }

    // MARK: which row is where

    /// A checkpoint closes the gaps deleted rows have left, and every row behind them has another rowid then: as many
    /// rows as before, in the same order, with a lower highest rowid. False when it is something else that changed.
    /// Rows that were deleted and others added in their place look the same; so the formulas have to prove themselves,
    /// and there is nothing to undo any more.
    func followRenumbering() async throws -> Bool {
        guard let source, let before = expected else { return false }
        let now = try await readExpectation()
        guard now.count == before.count, now.highest < before.highest else { return false }
        if case .listed(let list) = source.rows, !isInTableOrder {
            expected = now
            try await relist(inOrderOf: list, source)
        } else { try await readRows() }
        forgetSteps()
        if let sort { try await arrange(by: sort) }
        await keepWhatHolds("The table's rows have changed")
        return true
    }

    /// Calculates every formula, looks whether that gives what the table has, and takes it back: a formula that would
    /// give something else is not about these rows any more.
    func keepWhatHolds(_ reason: String) async {
        guard !book.isEmpty, let source else { return }
        let whole = IndexSet(integersIn: 0..<max(1, source.rowCount))
        /// Says the same wherever the rows are, or something else each time it is asked.
        func isAnywhere(_ region: FormulaRegion) -> Bool { region.rows == whole && !region.readsOtherRows }
        let tested = book.regions.indices.filter { !book.regions[$0].node.isVolatile }
        let columns = Set(tested.map { book.regions[$0].column }).sorted()
        var holding = Set<Int>()
        if !columns.isEmpty, !book.regions.contains(where: { source.columns[$0.column].movesRows }) {
            do {
                try await begin()
                let kept = newTable("before"), names = columns.map(source.quoted)
                _ = try await read("CREATE TEMP TABLE \(kept) AS SELECT rowid AS r, \(names.enumerated().map { "\($0.element) AS c\($0.offset)" }.joined(separator: ", ")) FROM \(source.table)")
                var trial = book
                try await calculate(try trial.steps(after: [:], fresh: Dictionary(uniqueKeysWithValues: tested.map { ($0, trial.regions[$0].rows) })), &trial, Failures(book))
                let counts = columns.enumerated().map { offset, column -> String in
                    let now = "t.\(source.quoted(column))", before = "k.c\(offset)"
                    // (A sum over many rows is added up in another order each time.)
                    let isClose = ["DOUBLE", "FLOAT"].contains(source.columns[column].typeName) ? " AND NOT coalesce(abs(\(now) - \(before)) <= 1e-9 * greatest(abs(\(now)), abs(\(before))), false)" : ""
                    return "count(*) FILTER (\(now) IS DISTINCT FROM \(before)\(isClose))"
                }
                let differing = try await read("SELECT \(counts.joined(separator: ", ")) FROM \(source.table) AS t JOIN \(kept) AS k ON k.r = t.rowid")
                for (offset, column) in columns.enumerated() where differing[0, offset] == "0" { holding.insert(column) }
            } catch {}
            await rollback()
        }
        let all = columns.allSatisfy(holding.contains) && !columns.isEmpty
        let regions = book.regions.filter { isAnywhere($0) || ($0.node.isVolatile ? all : holding.contains($0.column)) }
        guard regions.count < book.regions.count else { return }
        let lost = book.regions.count - regions.count
        book = FormulaBook(regions: regions)
        note = SheetNote(kind: .info, text: "\(reason) outside the sheet: \(lost == 1 ? "a formula was" : "\(lost) formulas were") let go of. The results are still there.")
    }

    /// The rows of the sheet with their rowids, as a table expression with `p` and `r`.
    private func rowTable(_ source: SheetSource) -> String {
        switch source.rows {
        case .dense(let first):
            guard let added = running?.added else { return "(SELECT range AS p, range + \(first) AS r FROM range(\(source.rowCount)))" }
            return rowTable(source, added)
        case .listed(let table): return table
        }
    }
    private func rowTable(_ source: SheetSource, _ added: SheetEdit.Added) -> String {
        "(SELECT range AS p, range + \(added.start) AS r FROM range(\(added.count)) UNION ALL SELECT \(added.count) + row_number() OVER (ORDER BY rowid) - 1, rowid FROM \(source.table) WHERE rowid > \(added.above))"
    }

    /// Replaces the list of rows by the rows of a query with `p` and `r`; a range without gaps needs no list.
    private func relist(_ query: String, count: Int) async throws {
        let table = newTable("rows")
        _ = try await read("CREATE TEMP TABLE \(table) AS \(query)")
        let shape = try await read("SELECT count(*), min(r - p), max(r - p), count(*) FILTER (falls) FROM (SELECT p, r, r < lag(r) OVER (ORDER BY p) AS falls FROM \(table))")
        guard Int(shape[0, 0] ?? "") == count else {
            drop([table])
            throw Self.cannotFollow
        }
        let old = source?.rows
        isInTableOrder = shape[0, 3] == "0"
        source?.rowCount = count
        running?.added = nil
        running?.grown = nil
        if count == 0 || shape[0, 1] == shape[0, 2] {
            source?.rows = .dense(first: Int(shape[0, 1] ?? "") ?? 0)
            drop([table])
        } else {
            source?.rows = .listed(table)
            running?.list = table
        }
        if case .listed(let table)? = old { drop([table]) }
    }

    /// The same rows in the same order, with the rowids the table has now.
    private func relist(inOrderOf list: String, _ source: SheetSource) async throws {
        try await relist("""
            SELECT old.p, new.r FROM (SELECT p, row_number() OVER (ORDER BY r) AS n FROM \(list)) AS old
            JOIN (SELECT rowid AS r, row_number() OVER (ORDER BY rowid) AS n FROM \(source.table)) AS new ON new.n = old.n
            """, count: source.rowCount)
    }

    /// The list of the rows, as one that belongs to this edit.
    private func ownList() async throws -> String {
        guard let source, let edit = running else { throw EngineError.closed }
        if let list = edit.list, source.rows == .listed(list) { return list }
        let table = newTable("rows")
        _ = try await read("CREATE TEMP TABLE \(table) AS SELECT p, r FROM \(rowTable(source))")
        if case .listed(let old) = source.rows { drop([old]) }
        self.source?.rows = .listed(table)
        running?.list = table
        running?.grown = edit.added
        running?.added = nil
        return table
    }

    /// What is where cannot be told any more: the table is read as if it had just been opened.
    private func startOver() async throws {
        layout += 1
        try await readRows()
        forgetSteps()
        forgetFormulas("The table's rows have changed")
        if let sort { try await arrange(by: sort) }
    }

    /// DuckDB has written these rows anew, in this order, behind all others: they keep their places in the sheet.
    private func settle(moved rows: [Int]) async throws {
        guard let source, let newest = running?.newest else { throw EngineError.closed }
        let new = try await read("SELECT rowid FROM \(source.table) WHERE rowid > \(newest) ORDER BY rowid", maxRows: rows.count + 1)
        guard let last = new.cells.last ?? nil, let highest = Int(last) else { return }
        var moved = rows
        let list = try await ownList()
        if new.rowCount != rows.count {
            // (A row stays where it is when it gets the value it has.)
            let picked = try await pick(IndexSet(rows))
            let place = source.condition(picked, place: "m.p", from: 0).map { " WHERE " + $0 } ?? ""
            let still = Set(try await read("SELECT m.p FROM \(list) AS m JOIN \(source.table) AS t ON t.rowid = m.r\(place)", maxRows: rows.count).cells.compactMap { $0.flatMap { Int($0) } })
            moved = rows.filter { !still.contains($0) }
            guard moved.count == new.rowCount else { throw Self.cannotFollow }
        }
        let pairs = zip(moved, new.cells).map { "(\($0), \($1 ?? "-1"))" }.joined(separator: ", ")
        _ = try await read("UPDATE \(list) AS m SET r = n.r FROM (VALUES \(pairs)) AS n(p, r) WHERE m.p = n.p")
        running?.newest = highest
        running?.touchesRows = true
        running?.grown = nil
    }

    /// Rows were appended to the table: they are the last of the sheet.
    private func settle(inserted count: Int) async throws {
        guard let source, let edit = running else { throw EngineError.closed }
        let new = try await read("SELECT count(*), max(rowid) FROM \(source.table) WHERE rowid > \(edit.newest)")
        guard Int(new[0, 0] ?? "") == count, let highest = Int(new[0, 1] ?? "") else { throw Self.cannotFollow }
        if case .dense(let start) = source.rows, edit.newest == edit.highest || edit.added != nil {
            // (Many tables have no gaps and many rows: a list of them is made only if something has to find the new ones.)
            if edit.added == nil { running?.added = SheetEdit.Added(start: start, count: source.rowCount, above: edit.highest) }
        } else {
            let list = try await ownList()
            _ = try await read("INSERT INTO \(list) SELECT \(source.rowCount) + row_number() OVER (ORDER BY rowid) - 1, rowid FROM \(source.table) WHERE rowid > \(edit.newest)")
        }
        self.source?.rowCount += count
        running?.newest = highest
        running?.touchesRows = true
    }

    /// After the commit: what was written has other rowids now, in the same order.
    private func placeWrittenRows(_ edit: SheetEdit) async throws {
        guard let source else { return }
        let now = try await readExpectation()
        // (Somebody else has added or deleted rows in the same moment.)
        guard now.count == source.rowCount else { throw Self.cannotFollow }
        expected = now
        guard edit.newest > edit.highest else { return }
        let new = try await read("SELECT count(*), min(rowid), max(rowid) FROM \(source.table) WHERE rowid > \(edit.highest)")
        let count = Int(new[0, 0] ?? "") ?? 0, first = Int(new[0, 1] ?? "") ?? 0, last = Int(new[0, 2] ?? "") ?? -1
        if let added = edit.added ?? edit.grown, count == source.rowCount - added.count {
            if last - first + 1 == count, added.count == 0 || added.start + added.count == first {
                if case .listed(let list) = source.rows { drop([list]) }
                self.source?.rows = .dense(first: added.count == 0 ? first : added.start)
                isInTableOrder = true
                return
            }
            return try await relist("SELECT p, r FROM \(rowTable(source, added))", count: source.rowCount)
        }
        guard case .listed(let list) = source.rows else { return try await readRows() }
        guard try await read("SELECT count(*) FROM \(list) WHERE r > \(edit.highest)")[0, 0] == String(count) else {
            // (A checkpoint has closed gaps at once.)
            return try await relist(inOrderOf: list, source)
        }
        try await relist("""
            WITH old AS (SELECT p, row_number() OVER (ORDER BY r) AS n FROM \(list) WHERE r > \(edit.highest)),
            new AS (SELECT rowid AS r, row_number() OVER (ORDER BY rowid) AS n FROM \(source.table) WHERE rowid > \(edit.highest))
            SELECT m.p, coalesce(w.r, m.r) AS r FROM \(list) AS m LEFT JOIN (SELECT old.p, new.r FROM old JOIN new ON new.n = old.n) AS w ON w.p = m.p
            """, count: source.rowCount)
    }

    // MARK: undo

    private func remember(_ label: String, _ changes: [SheetChange], _ book: FormulaBook) {
        undoSteps.append(UndoStep(label: label, changes: changes, book: book))
        drop(redoSteps.flatMap(\.tables))
        redoSteps = []
        if undoSteps.count > Self.undoLimit { drop(undoSteps.removeFirst().tables) }
    }

    /// What Undo would take back: "Typing".
    public var undoLabel: String? { undoSteps.last?.label }
    public var redoLabel: String? { redoSteps.last?.label }

    public func undo() async -> FormulaError? { await step(back: true) }
    public func redo() async -> FormulaError? { await step(back: false) }

    private func step(back: Bool) async -> FormulaError? {
        await edit(anywhere: true) { [self] in
            guard let step = back ? undoSteps.last : redoSteps.last else { return }
            let now = book
            var opposite: [SheetChange] = []
            for change in step.changes { opposite.insert(try await apply(change, step.book), at: 0) }
            // (What is empty now because the table refused it had a result then, and what it reads may be what it was.)
            let given = Set(now.regions.filter(\.isEmptied).map(\.column)), revived = book.regions.indices.filter { given.contains(book.regions[$0].column) && !book.regions[$0].isEmptied }
            if !revived.isEmpty { try await calculate(after: [:], fresh: Dictionary(uniqueKeysWithValues: revived.map { ($0, book.regions[$0].rows) }), book) }
            let done = back ? undoSteps.removeLast() : redoSteps.removeLast()
            drop(done.tables)
            let taken = UndoStep(label: step.label, changes: opposite, book: now)
            if back { redoSteps.append(taken) } else { undoSteps.append(taken) }
        }
    }

    /// Makes a change that was kept, with the formulas as they were then. Gives its opposite.
    private func apply(_ change: SheetChange, _ book: FormulaBook) async throws -> SheetChange {
        guard let source else { throw EngineError.closed }
        switch change {
        case .cells(let table, let columns, let rows):
            let sets = columns.enumerated().map { "\(source.quoted($0.element)) = u.c\($0.offset)" }.joined(separator: ", ")
            return try await write(CellWrite(columns: columns, rows: rows, statement: { picked in
                let condition = picked.rows.count == rows.count ? "" : " AND u.p = \(picked.rows.first ?? -1)"
                return "UPDATE \(source.table) AS t SET \(sets) FROM (SELECT m.r AS sheet_r, s.* FROM \(table) AS s JOIN \(self.rowTable(self.source ?? source)) AS m ON m.p = s.p) AS u WHERE t.rowid = u.sheet_r\(condition)"
            }, book: book))
        case .remove(let rows):
            let opposite = try await delete(rows)
            self.book = book
            return opposite
        case .restore(let table, let rows):
            let names = source.columns.indices.filter { !source.columns[$0].isGenerated }
            try await demandUnchanged()
            try await emptyKeys(Dictionary(self.book.regions.map { ($0.column, $0.rows) }) { $0.union($1) })
            try await write("INSERT INTO \(source.table) (\(names.map(source.quoted).joined(separator: ", "))) SELECT \(names.indices.map { "c\($0)" }.joined(separator: ", ")) FROM \(table) ORDER BY p")
            try await settle(restored: rows)
            self.book = book
            try await recalculateMoved(andKeys: running?.emptiesKeys == true)
            return .remove(rows: rows)
        case .dropColumn(let name):
            guard let index = source.columns.firstIndex(where: { $0.name == name }) else { throw FormulaError("There is no column \(name) any more.") }
            let type = source.columns[index].typeName
            try await drop(index, of: source)
            self.book = book
            return .addColumn(name, type: type)
        case .addColumn(let name, let type):
            try await append(name, type: type)
            let fresh = book.regions.indices.filter { book.regions[$0].column == source.columns.count }
            self.book = book
            if !fresh.isEmpty { try await calculate(after: [:], fresh: Dictionary(uniqueKeysWithValues: fresh.map { ($0, book.regions[$0].rows) }), book) }
            return .dropColumn(name)
        case .rename(let from, let to):
            try await rename(from, to: to)
            self.book = book
            return .rename(from: to, to: from)
        }
    }

    /// Rows came back into the middle of the sheet: the ones after them move down again.
    private func settle(restored rows: IndexSet) async throws {
        guard let source, let newest = running?.newest else { throw EngineError.closed }
        let total = source.rowCount + rows.count
        let picked = try await pick(rows)
        // (Among as many rows as there are now: that as many came back as were left does not make them all.)
        var whole = source
        whole.rowCount = total
        let condition = whole.condition(picked, place: "range", from: 0) ?? "true"
        try await relist("""
            WITH back AS (SELECT range AS p, row_number() OVER (ORDER BY range) AS n FROM range(\(total)) WHERE \(condition)),
            kept AS (SELECT range AS p, row_number() OVER (ORDER BY range) - 1 AS n FROM range(\(total)) WHERE NOT (\(condition))),
            new AS (SELECT rowid AS r, row_number() OVER (ORDER BY rowid) AS n FROM \(source.table) WHERE rowid > \(newest))
            SELECT kept.p, m.r FROM kept JOIN \(rowTable(source)) AS m ON m.p = kept.n UNION ALL SELECT back.p, new.r FROM back JOIN new ON new.n = back.n
            """, count: total)
        running?.newest = try await readExpectation().highest
        running?.touchesRows = true
        placesHaveMoved()
        if let sort { try await arrange(by: sort) }
    }

    // MARK: what a person does

    /// The value a typed text means for a column, as text for DuckDB to read: "1,234.50" and "12%" are numbers. `nil`: an empty cell.
    static func value(of text: String, for column: SheetColumn) -> String? {
        if text.isEmpty { return nil }
        if text.hasPrefix("'") { return String(text.dropFirst()) }
        guard column.typeClass != .text else { return text }
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return nil }
        guard column.typeClass == .number else { return trimmed }
        var number = trimmed, isPercent = false
        if number.hasSuffix("%") { number = number.dropLast().trimmingCharacters(in: .whitespaces); isPercent = true }
        if number.range(of: "^[-+]?[0-9]{1,3}(,[0-9]{3})+(\\.[0-9]*)?$", options: .regularExpression) != nil { number = number.replacingOccurrences(of: ",", with: "") }
        guard isPercent else { return number }
        guard let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")) else { return trimmed }
        return "\(value / 100)"
    }

    /// A value in SQL: a number as it is, everything else as text that DuckDB reads as the column's type.
    static func literal(_ value: String?, for column: SheetColumn) -> String {
        guard let value else { return "NULL" }
        if column.typeClass == .number, value.count <= 17, value.range(of: "^-?[0-9]+(\\.[0-9]+)?$", options: .regularExpression) != nil { return value }
        return quote(value)
    }

    private static func isFormula(_ text: String) -> Bool { text.hasPrefix("=") && text.count > 1 }

    /// Typing into a cell of the view: a value, a formula, or nothing for an empty cell. The row
    /// after the last one makes a new row, the column after the last one a new column.
    public func enter(_ text: String, row: Int, column: Int) async -> FormulaError? {
        await edit { [self] in
            if column == columns.count { return try await enterIntoNewColumn(text, row: row) }
            if row >= rowCount { return try await insert(text, column: column) }
            guard let own = try await sheetRows(row...row).first else { return }
            try await enter(text, rows: IndexSet(integer: own), columns: [column], at: own, "Typing")
        }
    }

    /// The same into every cell of a selection (⌘↩). A formula is seen from the cell at `row` and `column`, and goes along.
    public func enter(_ text: String, into selection: GridSelection, row: Int, column: Int) async -> FormulaError? {
        await edit { [self] in
            guard let selection = inside(selection), let own = try await sheetRows(row...row).first else { return }
            try await enter(text, rows: try await sheetRows(selection.rows), columns: Array(selection.columns), at: own, from: column, "Typing")
        }
    }

    private func enter(_ text: String, rows: IndexSet, columns: [Int], at row: Int, from origin: Int? = nil, _ label: String) async throws {
        guard let source else { return }
        let before = book
        var new = book
        if Self.isFormula(text) {
            let origin = origin ?? columns[0]
            let node = try FormulaParser.parse(text, at: place(row: row, column: origin))
            for column in columns {
                guard let moved = node.movedRight(by: column - origin, columnCount: source.columns.count) else { throw FormulaError("The formula would refer to a column that is not there.") }
                new.set(moved, column: column, rows: rows)
            }
            let change = try await write(CellWrite(columns: columns, rows: rows, book: new, fresh: columns))
            remember("Formula", [change], before)
            if rows.count == 1, columns.count == 1 { running?.afterwards.append { [self] in await tellRounding(node, row: row, column: columns[0]) } }
            return
        }
        let values = columns.map { Self.value(of: text, for: source.columns[$0]) }
        let sets = zip(columns, values).map { "\(source.quoted($0)) = \(Self.literal($1, for: source.columns[$0]))" }.joined(separator: ", ")
        for column in columns { new.clear(column: column, rows: rows) }
        let change = try await write(CellWrite(columns: columns, rows: rows, statement: { picked in
            let now = self.source ?? source
            return "UPDATE \(now.table) SET \(sets)" + (now.rowidCondition(picked).map { " WHERE " + $0 } ?? "")
        }, book: new, text: text))
        remember(label, [change], before)
        if rows.count == 1, columns.count == 1, let typed = values[0] { running?.afterwards.append { [self] in await tellRounding(typed, row: row, column: columns[0]) } }
    }

    /// Says when a column could not take a number as it was typed: 2.5 in a column of whole numbers is 3.
    private func tellRounding(_ typed: String, row: Int, column: Int) async {
        guard let source, source.columns[column].typeClass == .number, let meant = Double(typed) else { return }
        let condition = source.rowidCondition(SheetPick(IndexSet(integer: row))) ?? "true"
        guard let stored = try? await read("SELECT CAST(\(source.quoted(column)) AS VARCHAR) FROM \(source.table) WHERE \(condition)").cells.first ?? nil, let kept = Double(stored) else { return }
        if abs(kept - meant) > abs(meant) * 1e-6 { note = SheetNote(kind: .info, text: "Stored as \(stored): \(source.columns[column].name) is \(source.columns[column].typeName).") }
    }

    private func tellRounding(_ node: FormulaNode, row: Int, column: Int) async {
        guard let source, source.columns[column].typeClass == .number, !node.readsColumn(column),
              let compiled = try? FormulaCompiler.compile(node, source: source, column: column, placement: .row(row)),
              let answer = try? await read("SELECT CAST(v AS VARCHAR) FROM (\(compiled.select(source, row: row)))"), let value = answer.cells.first ?? nil else { return }
        await tellRounding(value, row: row, column: column)
    }

    /// Makes cells of the view empty.
    public func clear(_ selection: GridSelection) async -> FormulaError? {
        await edit { [self] in
            guard let selection = inside(selection) else { return }
            let columns = selection.columns.filter { !self.columns[$0].isGenerated }, rows = try await sheetRows(selection.rows)
            guard let first = rows.first, !columns.isEmpty else { return }
            try await enter("", rows: rows, columns: columns, at: first, "Clear")
        }
    }

    // MARK: filling

    /// Copies the first row of a selection into the others (⌘D).
    public func fillDown(_ selection: GridSelection) async -> FormulaError? {
        await edit { [self] in
            guard let selection = inside(selection), selection.rows.count > 1 else { return }
            try await fill(selection.columns, from: selection.rows.lowerBound...selection.rows.lowerBound, to: (selection.rows.lowerBound + 1)...selection.rows.upperBound)
        }
    }

    /// Copies the first column of a selection into the others (⌘R).
    public func fillRight(_ selection: GridSelection) async -> FormulaError? {
        await edit { [self] in
            guard let selection = inside(selection), selection.columns.count > 1, let source else { return }
            try await fill(source, rows: selection.rows, from: selection.columns.lowerBound, to: Array(selection.columns.dropFirst()))
        }
    }

    /// The fill handle was dragged from `from` to `to`, which is larger in one direction. Numbers that
    /// go up in steps go on doing so.
    public func fill(from: GridSelection, to: GridSelection) async -> FormulaError? {
        await edit { [self] in
            guard let from = inside(from), let to = inside(to) else { return }
            if to.rows.upperBound > from.rows.upperBound { try await fill(from.columns, from: from.rows, to: (from.rows.upperBound + 1)...to.rows.upperBound) }
            if to.rows.lowerBound < from.rows.lowerBound { try await fill(from.columns, from: from.rows, to: to.rows.lowerBound...(from.rows.lowerBound - 1)) }
            if to.columns.upperBound > from.columns.upperBound, let source {
                try await fill(source, rows: from.rows, from: from.columns.upperBound, to: Array((from.columns.upperBound + 1)...to.columns.upperBound))
            }
        }
    }

    private func fill(_ columns: ClosedRange<Int>, from: ClosedRange<Int>, to: ClosedRange<Int>) async throws {
        guard let source else { return }
        let columns = columns.filter { $0 < source.columns.count && !source.columns[$0].isGenerated }
        var origins: [Int] = []
        for row in from { if let own = try await sheetRows(row...row).first { origins.append(own) } }
        let rows = try await sheetRows(to)
        guard let first = origins.first, !columns.isEmpty, !rows.isEmpty else { return }
        guard origins.count <= 1_000 else { throw FormulaError("Fill from up to 1,000 rows at once.") }
        let before = book
        var new = book, fresh: [Int] = [], sets: [String] = [], valued: [Int] = []
        for column in columns {
            if let node = book.region(row: first, column: column)?.node, origins.allSatisfy({ book.region(row: $0, column: column)?.node == node }) {
                new.set(node, column: column, rows: rows)
                fresh.append(column)
                continue
            }
            new.clear(column: column, rows: rows)
            valued.append(column)
            if origins.count == 1 {
                sets.append("\(source.quoted(column)) = (SELECT x.\(source.quoted(column)) FROM \(source.from("x")) WHERE \(source.place("x")) = \(source.literal(first)))")
            } else { sets.append("\(source.quoted(column)) = \(try await series(source, column, origins, to: to, down: to.lowerBound > from.lowerBound))") }
        }
        let needsPlace = sets.contains { $0.contains("sheet_place") }
        let change = try await write(CellWrite(columns: columns, rows: rows, statement: sets.isEmpty ? nil : { picked in
            let now = self.source ?? source
            guard needsPlace else { return "UPDATE \(now.table) SET \(sets.joined(separator: ", "))" + (now.rowidCondition(picked).map { " WHERE " + $0 } ?? "") }
            // (Which row of the view it is: a series goes on in the order that is shown.)
            let view = self.orderTable.map { "(SELECT p, q FROM \($0))" } ?? "(SELECT range AS p, range AS q FROM range(\(now.rowCount)))"
            let place = now.condition(picked, place: "m.p", from: 0).map { " WHERE " + $0 } ?? ""
            return "UPDATE \(now.table) AS t SET \(sets.joined(separator: ", ")) FROM (SELECT m.r, v.q AS sheet_place FROM \(self.rowTable(now)) AS m JOIN \(view) AS v ON v.p = m.p\(place)) AS f WHERE t.rowid = f.r"
        }, book: new, fresh: fresh))
        remember("Fill", [change], before)
    }

    /// What goes on from several cells: the next numbers when they are evenly apart, else the same cells again and again.
    /// In terms of `f.sheet_place`, the row of the view.
    private func series(_ source: SheetSource, _ column: Int, _ origins: [Int], to: ClosedRange<Int>, down: Bool) async throws -> String {
        let name = source.quoted(column), count = origins.count
        var values: [String?] = []
        for origin in origins {
            values.append(try await read("SELECT CAST(x.\(name) AS VARCHAR) FROM \(source.from("x")) WHERE \(source.place("x")) = \(source.literal(origin))").cells.first ?? nil)
        }
        let start = down ? to.lowerBound - count : to.upperBound + 1
        if source.columns[column].typeClass == .number {
            let numbers = values.compactMap { $0.flatMap { Decimal(string: $0, locale: Locale(identifier: "en_US_POSIX")) } }
            if numbers.count == count {
                let distance = numbers[1] - numbers[0]
                if zip(numbers, numbers.dropFirst()).allSatisfy({ $1 - $0 == distance }) { return "\(numbers[0]) + (\(distance)) * (f.sheet_place - \(start))" }
            }
        }
        if source.columns[column].typeName == "DATE" {
            let days = try await read("SELECT " + values.map { "CAST(DATE \(Self.quote($0 ?? "2000-01-01")) - DATE '2000-01-01' AS VARCHAR)" }.joined(separator: ", ")).cells.compactMap { $0.flatMap { Int($0) } }
            if days.count == count, !values.contains(nil) {
                let distance = days[1] - days[0]
                if zip(days, days.dropFirst()).allSatisfy({ $1 - $0 == distance }) { return "DATE \(Self.quote(values[0]!)) + CAST((\(distance)) * (f.sheet_place - \(start)) AS INTEGER)" }
            }
        }
        let type = source.columns[column].typeName
        let cases = values.enumerated().map { "WHEN \($0.offset) THEN \($0.element.map { "CAST(\(Self.quote($0)) AS \(type))" } ?? "NULL")" }.joined(separator: " ")
        return "CASE ((f.sheet_place - \(start)) % \(count) + \(count)) % \(count) \(cases) END"
    }

    private func fill(_ source: SheetSource, rows: ClosedRange<Int>, from origin: Int, to columns: [Int]) async throws {
        let rows = try await sheetRows(rows)
        let columns = columns.filter { $0 < source.columns.count && !source.columns[$0].isGenerated }
        guard !rows.isEmpty, !columns.isEmpty else { return }
        let before = book
        var new = book, fresh: [Int] = []
        let formulas = book.regions.filter { $0.column == origin && !$0.rows.isDisjoint(with: rows) }
        let covered = formulas.reduce(into: IndexSet()) { $0.formUnion($1.rows.intersection(rows)) }
        guard covered.isEmpty || covered == rows else { throw FormulaError("Some of these cells have a formula and some have not: fill them one after the other.") }
        for column in columns {
            new.clear(column: column, rows: rows)
            for region in formulas {
                guard let moved = region.node.movedRight(by: column - origin, columnCount: source.columns.count) else { throw FormulaError("The formula would refer to a column that is not there.") }
                new.set(moved, column: column, rows: region.rows.intersection(rows))
            }
            if !formulas.isEmpty { fresh.append(column) }
        }
        let sets = columns.map { "\(source.quoted($0)) = \(source.quoted(origin))" }.joined(separator: ", ")
        let change = try await write(CellWrite(columns: columns, rows: rows, statement: !fresh.isEmpty ? nil : { picked in
            let now = self.source ?? source
            return "UPDATE \(now.table) SET \(sets)" + (now.rowidCondition(picked).map { " WHERE " + $0 } ?? "")
        }, book: new, fresh: fresh))
        remember("Fill", [change], before)
    }

    // MARK: copying and pasting

    /// The cells of a selection of the view: their values as text, and their formulas.
    public func copy(_ selection: GridSelection) async -> Result<SheetClip, FormulaError> {
        let asked = layout
        return await serially { [self] in
            guard layout == asked else { return .failure(FormulaError("Rows or columns have moved in the meantime: nothing was copied.")) }
            guard let source, let selection = inside(selection) else { return .failure(FormulaError("There is nothing to copy.")) }
            guard selection.cellCount <= Self.pasteLimit else { return .failure(FormulaError("Up to a million cells can be copied at once.")) }
            do {
                let columns = selection.columns.filter { $0 < source.columns.count }
                let names = columns.map { "CAST(x.\(source.quoted($0)) AS VARCHAR)" }.joined(separator: ", ")
                let place = source.place("x"), rows = selection.rows
                let statement: String
                if let orderTable {
                    statement = "SELECT q.p, \(names) FROM \(orderTable) AS q JOIN \(source.from("x")) ON \(place) = q.p + \(source.literal(0)) WHERE q.q BETWEEN \(rows.lowerBound) AND \(rows.upperBound) ORDER BY q.q"
                } else { statement = "SELECT \(place) - \(source.literal(0)), \(names) FROM \(source.from("x")) WHERE \(place) BETWEEN \(source.literal(rows.lowerBound)) AND \(source.literal(rows.upperBound)) ORDER BY \(place)" }
                let answer = try await read(statement, maxRows: rows.count)
                var clip = SheetClip(cells: (0..<answer.rowCount).map { row in (1..<answer.columnCount).map { answer[row, $0] } })
                clip.firstColumn = selection.columns.lowerBound
                if !book.isEmpty {
                    clip.formulas = (0..<answer.rowCount).map { row in
                        let own = Int(answer[row, 0] ?? "") ?? -1
                        return columns.map { book.region(row: own, column: $0)?.node }
                    }
                }
                return .success(clip)
            } catch { return .failure(words(for: error)) }
        }
    }

    /// Pastes cells with their upper left corner at a cell of the view; one cell fills the whole selection.
    /// Rows beyond the last one are added to the table.
    public func paste(_ clip: SheetClip, into selection: GridSelection) async -> FormulaError? {
        await edit { [self] in
            guard let source, let width = clip.cells.map(\.count).max(), width > 0 else { return }
            guard clip.cells.count * width <= Self.pasteLimit else { throw FormulaError("Up to a million cells can be pasted at once.") }
            if clip.cells.count == 1, width == 1, !selection.isSingleCell, let selection = inside(selection) {
                let rows = try await sheetRows(selection.rows), columns = selection.columns.filter { $0 < source.columns.count }
                if let node = clip.formulas.first?.first ?? nil {
                    let before = book
                    var new = book
                    for column in columns {
                        guard let moved = node.movedRight(by: column - clip.firstColumn, columnCount: source.columns.count) else { throw FormulaError("The formula would refer to a column that is not there.") }
                        new.set(moved, column: column, rows: rows)
                    }
                    remember("Paste", [try await write(CellWrite(columns: columns, rows: rows, book: new, fresh: columns))], before)
                    return
                }
                return try await enter((clip.cells[0][0]).map { $0.hasPrefix("=") ? "'" + $0 : $0 } ?? "", rows: rows, columns: columns, at: rows.first ?? 0, "Paste")
            }
            let left = selection.columns.lowerBound, top = selection.rows.lowerBound
            guard left + width <= source.columns.count else { throw FormulaError("The cells are \(width) columns wide: they do not fit from column \(SheetAddress.letters(left)) on.") }
            try await paste(clip, width: width, left: left, top: top)
        }
    }

    private func paste(_ clip: SheetClip, width: Int, left: Int, top: Int) async throws {
        guard let source else { return }
        let columns = Array(left..<(left + width))
        try demandWritable(columns)
        // The values wait in a table of texts; one UPDATE takes them from there.
        let table = newTable("paste")
        _ = try await read("CREATE TEMP TABLE \(table) (n BIGINT, \(columns.indices.map { "c\($0) VARCHAR" }.joined(separator: ", ")))")
        defer { drop([table]) }
        var lines: [String] = []
        for (number, row) in clip.cells.enumerated() {
            let values = columns.indices.map { index -> String in
                guard index < row.count, let text = row[index] else { return "NULL" }
                return Self.value(of: text.hasPrefix("'") ? "'" + text : text, for: source.columns[columns[index]]).map(Self.quote) ?? "NULL"
            }
            lines.append("(\(number), \(values.joined(separator: ", ")))")
            if lines.count == 500 { _ = try await read("INSERT INTO \(table) VALUES \(lines.joined(separator: ", "))"); lines = [] }
        }
        if !lines.isEmpty { _ = try await read("INSERT INTO \(table) VALUES \(lines.joined(separator: ", "))") }

        let before = book
        var changes: [SheetChange] = []
        let inside = min(clip.cells.count, max(0, rowCount - top))
        if clip.cells.count > inside {
            let first = rowCount, added = clip.cells.count - inside
            try await demandUnchanged()
            try await write("INSERT INTO \(source.table) (\(columns.map(source.quoted).joined(separator: ", "))) SELECT \(columns.enumerated().map { "CAST(c\($0.offset) AS \(source.columns[$0.element].typeName))" }.joined(separator: ", ")) FROM \(table) WHERE n >= \(inside) ORDER BY n")
            try await settle(inserted: added)
            changes.append(.remove(rows: IndexSet(integersIn: first..<(first + added))))
            if let orderTable { _ = try await read("INSERT INTO \(orderTable) SELECT range, range FROM range(\(first), \(first + added))") }
        }
        // (The values of new rows are in them already; their formulas are not.)
        let reach = clip.formulas.dropFirst(inside).contains { $0.contains { $0 != nil } } ? clip.cells.count : inside
        if reach > 0 {
            // Which row of the sheet each line goes to.
            var targets: [Int] = []
            if let orderTable { targets = try await read("SELECT p FROM \(orderTable) WHERE q BETWEEN \(top) AND \(top + reach - 1) ORDER BY q", maxRows: reach).cells.compactMap { $0.flatMap { Int($0) } } } else { targets = Array(top..<(top + reach)) }
            let rows = IndexSet(targets)
            var new = book, fresh: [Int] = []
            for (index, column) in columns.enumerated() {
                new.clear(column: column, rows: rows)
                let nodes = targets.indices.map { clip.formulas.indices.contains($0) && clip.formulas[$0].indices.contains(index) ? clip.formulas[$0][index] : nil }
                guard nodes.contains(where: { $0 != nil }) else { continue }
                guard !nodes.contains(where: { $0 == nil }) else { continue }
                for (target, node) in zip(targets, nodes) {
                    guard let moved = node?.movedRight(by: column - (clip.firstColumn + index), columnCount: source.columns.count) else { throw FormulaError("A formula would refer to a column that is not there.") }
                    new.set(moved, column: column, rows: IndexSet(integer: target))
                }
                fresh.append(column)
            }
            let view = orderTable.map { "(SELECT p, q FROM \($0))" } ?? "(SELECT range AS p, range AS q FROM range(\(rowCount)))"
            let sets = columns.enumerated().filter { !fresh.contains($0.element) }.map { "\(source.quoted($0.element)) = CAST(f.c\($0.offset) AS \(source.columns[$0.element].typeName))" }.joined(separator: ", ")
            let change = try await write(CellWrite(columns: columns, rows: rows, statement: sets.isEmpty ? nil : { picked in
                let now = self.source ?? source
                let one = picked.rows.count == rows.count ? "" : " AND m.p = \(picked.rows.first ?? -1)"
                return "UPDATE \(now.table) AS t SET \(sets) FROM (SELECT m.r AS sheet_r, s.* FROM \(table) AS s JOIN \(view) AS v ON v.q = s.n + \(top) JOIN \(self.rowTable(now)) AS m ON m.p = v.p WHERE s.n < \(reach)\(one)) AS f WHERE t.rowid = f.sheet_r"
            }, book: new, fresh: fresh))
            changes.insert(change, at: 0)
        }
        remember("Paste", changes, before)
        guard clip.cells.count > inside, !book.isEmpty else { return }
        let added = (rowCount - (clip.cells.count - inside))..<rowCount
        var new = book
        new.extend(to: added, except: Set(columns))
        try await calculate(afterAdding: IndexSet(integersIn: added), new)
    }

    // MARK: rows

    /// Adds an empty row at the end (DuckDB appends; a table has no order of its own to put it into).
    public func insertRow() async -> FormulaError? {
        await edit(anywhere: true) { [self] in try await insert([:]) }
    }

    private func insert(_ text: String, column: Int) async throws {
        guard let source else { return }
        try demandWritable([column])
        if Self.isFormula(text) {
            _ = try FormulaParser.parse(text, at: place(row: rowCount, column: column))
            try await insert([:])
            let row = rowCount - 1
            try await enter(text, rows: IndexSet(integer: row), columns: [column], at: row, "Formula")
            return
        }
        guard let value = Self.value(of: text, for: source.columns[column]) else { return }
        try await insert([column: value], text: text)
    }

    /// - Parameter text: what was typed, for the words of an error.
    private func insert(_ values: [Int: String], text: String? = nil) async throws {
        guard let source else { return }
        let before = book, row = source.rowCount
        try await demandUnchanged()
        let given = values.keys.sorted()
        do {
            try await write(given.isEmpty ? "INSERT INTO \(source.table) DEFAULT VALUES"
                : "INSERT INTO \(source.table) (\(given.map(source.quoted).joined(separator: ", "))) VALUES (\(given.map { Self.literal(values[$0], for: source.columns[$0]) }.joined(separator: ", ")))")
        } catch {
            guard let text, let column = given.first else { throw error }
            throw words(for: error, column: column, text: text)
        }
        try await settle(inserted: 1)
        if let orderTable { _ = try await read("INSERT INTO \(orderTable) VALUES (\(row), \(row))") }
        remember("New Row", [.remove(rows: IndexSet(integer: row))], before)
        guard !book.isEmpty else { return }
        // Columns that are calculated in every row are in the new one, and sums over the column count it.
        var new = book
        new.extend(to: row..<(row + 1), except: Set(given))
        try await calculate(afterAdding: IndexSet(integer: row), new)
    }

    /// Rows were added: their own formulas, and those that look at them.
    private func calculate(afterAdding rows: IndexSet, _ new: FormulaBook) async throws {
        var fresh: [Int: IndexSet] = [:]
        for index in new.regions.indices {
            let own = new.regions[index].rows.intersection(rows)
            if !own.isEmpty { fresh[index] = own }
        }
        try await calculate(after: Dictionary(uniqueKeysWithValues: columns.indices.map { ($0, rows) }), fresh: fresh, new)
    }

    /// Calculates formulas after a change that is written already; what cannot be calculated is empty and says so.
    private func calculate(after changes: [Int: IndexSet], fresh: [Int: IndexSet], _ new: FormulaBook) async throws {
        var book = new
        try await calculate(try book.steps(after: changes, fresh: fresh), &book)
        book.join()
        self.book = book
    }

    /// Deletes rows of the view.
    public func deleteRows(_ rows: ClosedRange<Int>) async -> FormulaError? {
        await edit { [self] in
            let rows = try await sheetRows(rows)
            guard !rows.isEmpty else { return }
            let before = book
            let change = try await delete(rows)
            remember("Delete Rows", [change], before)
        }
    }

    private func delete(_ rows: IndexSet) async throws -> SheetChange {
        guard let source else { throw EngineError.closed }
        let saved = newTable("undo")
        try await demandUnchanged()
        let picked = try await pick(rows)
        try await save(source.columns.indices.filter { !source.columns[$0].isGenerated }, picked, into: saved)
        try await write("DELETE FROM \(source.table)" + (source.rowidCondition(picked).map { " WHERE " + $0 } ?? ""))
        running?.touchesRows = true
        placesHaveMoved()
        let left = source.rowCount - rows.count
        guard try await readExpectation().count == left else { throw Self.cannotFollow }
        let condition = source.condition(picked, place: "m.p", from: 0) ?? "true"
        try await relist("SELECT row_number() OVER (ORDER BY m.p) - 1 AS p, m.r FROM \(rowTable(source)) AS m WHERE NOT (\(condition))", count: left)
        book.delete(rows: rows)
        try await recalculateMoved()
        if let sort { try await arrange(by: sort) }
        return .restore(table: saved, rows: rows)
    }

    /// Rows are at other places: formulas that look at more than their own row are calculated again.
    private func recalculateMoved(andKeys: Bool = false) async throws {
        let moved = book.regions.indices.filter { book.regions[$0].readsOtherRows || andKeys && columns[book.regions[$0].column].canBeEmptyKey }
        guard !moved.isEmpty else { return }
        try await calculate(after: [:], fresh: Dictionary(uniqueKeysWithValues: moved.map { ($0, book.regions[$0].rows) }), book)
    }

    /// Calculates every formula again, for values that were changed outside the sheet, and for TODAY() and RAND().
    public func recalculate() async -> FormulaError? {
        await edit(anywhere: true) { [self] in
            try await calculate(after: [:], fresh: Dictionary(uniqueKeysWithValues: book.regions.indices.map { ($0, book.regions[$0].rows) }), book)
        }
    }

    // MARK: columns

    /// Adds a column at the right. With a formula every row has it, and the column has its type unless one is said.
    public func addColumn(named name: String, type: String?, formula: String?) async -> FormulaError? {
        await edit(anywhere: true) { [self] in try await add(name, type: type, formula: formula) }
    }

    private func add(_ name: String, type: String?, formula: String?) async throws {
        guard let source else { return }
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { throw FormulaError("The column needs a name.") }
        guard !source.columns.contains(where: { $0.name.lowercased() == name.lowercased() }), name.lowercased() != "rowid" else { throw FormulaError("There is a column \(name) already.") }
        let column = source.columns.count
        var node: FormulaNode?
        if let formula, Self.isFormula(formula) { node = try FormulaParser.parse(formula, at: place(row: 0, column: column)) }
        let given = type ?? ""
        let type = given.isEmpty ? try await self.type(of: node, source) : given
        let before = book
        try await append(name, type: type)
        remember("New Column", [.dropColumn(name)], before)
        if let node, rowCount > 0 {
            var new = book
            new.set(node, column: column, rows: IndexSet(integersIn: 0..<rowCount))
            let change = try await write(CellWrite(columns: [column], rows: IndexSet(integersIn: 0..<rowCount), book: new, fresh: [column]))
            drop([change.table].compactMap { $0 })
        }
    }

    private func append(_ name: String, type: String) async throws {
        guard let source else { return }
        try await write("ALTER TABLE \(source.table) ADD COLUMN \(SQLText.quoted(name, syntax: syntax)) \(type)")
        // (With the type as DuckDB writes it.)
        if let target { self.source?.columns = try await readColumns(target) }
        running?.changesColumns = true
    }

    private func drop(_ column: Int, of source: SheetSource) async throws {
        try await write("ALTER TABLE \(source.table) DROP COLUMN \(source.quoted(column))")
        self.source?.columns.remove(at: column)
        placesHaveMoved()
        if let sort {
            if sort.column == column { try await arrange(by: nil) } else if sort.column > column { self.sort?.column -= 1 }
        }
        running?.changesColumns = true
    }

    /// The type for a formula's results.
    private func type(of node: FormulaNode?, _ source: SheetSource) async throws -> String {
        guard let node, source.rowCount > 0 else { return "DOUBLE" }
        let compiled = try FormulaCompiler.compile(node, source: source, column: source.columns.count, placement: .row(0))
        let type = try await read("SELECT typeof(v) FROM (\(compiled.select(source, row: 0)))").cells.first ?? nil
        switch type ?? "" {
        case "TINYINT", "SMALLINT", "INTEGER", "BIGINT", "UTINYINT", "USMALLINT", "UINTEGER": return "BIGINT"
        case "", "\"NULL\"", "NULL", "FLOAT", "HUGEINT", "UHUGEINT", "UBIGINT": return "DOUBLE"
        case let type where type.hasPrefix("DECIMAL"): return "DOUBLE"
        default: return type ?? "DOUBLE"
        }
    }

    /// The type a typed value wants.
    static func type(ofTyped text: String) -> String {
        func matches(_ pattern: String) -> Bool { text.range(of: pattern, options: .regularExpression) != nil }
        if matches("^[-+]?[0-9]{1,18}$") { return "BIGINT" }
        if matches("^[-+]?([0-9]{1,3}(,[0-9]{3})+|[0-9]*)(\\.[0-9]+)?([eE][-+]?[0-9]+)?%?$"), matches("[0-9]") { return "DOUBLE" }
        if matches("^[0-9]{4}-[0-9]{2}-[0-9]{2}$") { return "DATE" }
        if matches("^[0-9]{4}-[0-9]{2}-[0-9]{2}[ T][0-9]{2}:[0-9]{2}(:[0-9]{2}(\\.[0-9]+)?)?$") { return "TIMESTAMP" }
        if ["true", "false"].contains(text.lowercased()) { return "BOOLEAN" }
        return "VARCHAR"
    }

    private func enterIntoNewColumn(_ text: String, row: Int) async throws {
        guard let source, !text.isEmpty else { return }
        var number = source.columns.count + 1
        while source.columns.contains(where: { $0.name.lowercased() == "column\(number)" }) { number += 1 }
        let column = source.columns.count
        let own = row < rowCount ? try await sheetRows(row...row).first ?? 0 : rowCount
        var type = Self.type(ofTyped: text)
        if Self.isFormula(text) { type = try await self.type(of: try FormulaParser.parse(text, at: place(row: own, column: column)), source) }
        try await add("column\(number)", type: type, formula: nil)
        if own < rowCount { try await enter(text, rows: IndexSet(integer: own), columns: [column], at: own, "Typing") } else { try await insert(text, column: column) }
        // One step back takes the value and its column.
        guard undoSteps.count > 1, let last = undoSteps.popLast() else { return }
        undoSteps[undoSteps.count - 1].changes = last.changes + undoSteps[undoSteps.count - 1].changes
    }

    public func renameColumn(_ column: Int, to name: String) async -> FormulaError? {
        await edit { [self] in
            let name = name.trimmingCharacters(in: .whitespaces), old = columns[column].name
            guard !name.isEmpty, name != old else { return }
            let before = book
            try await rename(old, to: name)
            remember("Rename Column", [.rename(from: name, to: old)], before)
        }
    }

    private func rename(_ from: String, to: String) async throws {
        guard let source, let column = source.columns.firstIndex(where: { $0.name == from }) else { return }
        try await write("ALTER TABLE \(source.table) RENAME COLUMN \(source.quoted(column)) TO \(SQLText.quoted(to, syntax: syntax))")
        self.source?.columns[column].name = to
        running?.changesColumns = true
    }

    /// Deletes a column with everything in it. This is not undone.
    public func deleteColumn(_ column: Int) async -> FormulaError? {
        await edit { [self] in
            guard let source, source.columns.indices.contains(column) else { return }
            guard source.columns.count > 1 else { throw FormulaError("A table keeps at least one column.") }
            try await drop(column, of: source)
            book.delete(column: column)
            forgetSteps()
        }
    }
}

extension FormulaNode {
    /// It refers to a row that was deleted.
    var hasLost: Bool { self == .lost || children.contains(where: \.hasLost) }
    func readsColumn(_ column: Int) -> Bool { references.contains { $0.columns.contains(column) } }
}

extension FormulaBook {
    /// A column is gone; those to its right move left.
    mutating func delete(column: Int) {
        func moved(_ index: Int) -> Int { index > column ? index - 1 : index }
        func moved(_ index: FormulaColumn) -> FormulaColumn { FormulaColumn(moved(index.index), isPinned: index.isPinned) }
        var kept: [FormulaRegion] = []
        for var region in regions where region.column != column {
            region.node = region.node.mapped { node in
                switch node {
                case .cell(let index, let row): return index.index == column ? .lost : .cell(moved(index), row)
                case .own(let index, let bracketed): return index == column ? .lost : .own(moved(index), bracketed: bracketed)
                case .named(let index): return index == column ? .lost : .named(moved(index))
                case .range(let first, let top, let last, let bottom):
                    if first.index == column, last.index == column { return .lost }
                    return .range(moved(first), top, FormulaColumn(last.index >= column && last.index > first.index ? last.index - 1 : moved(last.index), isPinned: last.isPinned), bottom)
                case .columns(let first, let last):
                    if first.index == column, last.index == column { return .lost }
                    return .columns(moved(first), FormulaColumn(last.index >= column && last.index > first.index ? last.index - 1 : moved(last.index), isPinned: last.isPinned))
                default: return node
                }
            }
            region.column = moved(region.column)
            kept.append(region)
        }
        self = FormulaBook(regions: kept)
    }
}
