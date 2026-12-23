// The sheet of a window: one table as a spreadsheet. Its cells are read as they come on screen
// and written the moment they are changed: every edit is an UPDATE (an INSERT, a DELETE, an
// ALTER TABLE) in a transaction of its own, on a session of the sheet's own. There is no copy
// of the table here and nothing to save.
//
// This file opens a table, reads its rows and puts them in an order; SheetEditing.swift
// writes. A row of the SHEET is counted from 0 in the order of the table; a row of the VIEW is
// what is shown at a height, which is another one while the sheet is sorted.
import DuckDBEngine
import Foundation

public enum SheetCell: Equatable, Sendable {
    /// Not read yet.
    case loading
    /// NULL.
    case empty
    /// As DuckDB writes the value; `isCut` when there is more of it.
    case text(String, isCut: Bool)
}

/// A line below the sheet about what was just done.
public struct SheetNote: Equatable, Sendable {
    public enum Kind: Sendable { case info, problem }
    public var kind: Kind
    public var text: String
}

/// A statement the sheet has run.
public struct SheetStatement: Equatable, Sendable {
    public var sql: String
    /// How many more like it there were (a formula calculated row by row).
    public var more: Int
    public var date: Date
}

@MainActor
public final class SheetModel {
    public enum State: Equatable, Sendable {
        /// No table is open.
        case closed
        case loading
        case ready
        case failed(String)
    }

    static let pageSize = 200
    static let pagesKept = 40
    /// The most characters of a value that are read for the grid.
    static let textLimit = 1_000
    /// A view (or a table of another system) is copied to be scrolled through: up to this many rows.
    public static let snapshotLimit = 1_000_000

    /// Called on the main actor after every change of what is shown.
    public var onChange: (() -> Void)?
    /// The table's columns were changed: the window's catalog is out of date.
    public var onCatalogChange: (() -> Void)?
    /// What is kept with the window's tabs (`persisted`) has changed.
    public var onKeep: (() -> Void)?

    public internal(set) var state = State.closed
    public internal(set) var target: TableSummaryTarget? { didSet { if let target, target.path != lastPath { lastPath = target.path; onKeep?() } } }
    public internal(set) var source: SheetSource?
    /// Why the sheet can be looked at but not changed; `nil` when it can be changed.
    public internal(set) var readOnlyReason: String?
    /// The rows stop at `snapshotLimit`.
    public internal(set) var isCut = false
    public internal(set) var book = FormulaBook() { didSet { if book != oldValue { onKeep?() } } }
    public internal(set) var note: SheetNote?
    /// What the sheet has run, the newest last.
    public internal(set) var statements: [SheetStatement] = []
    /// Something is being written or read again.
    public internal(set) var isWorking = false
    public internal(set) var sort: SortKey?

    public var columns: [SheetColumn] { source?.columns ?? [] }
    public var rowCount: Int { source?.rowCount ?? 0 }
    public var isEditable: Bool { state == .ready && readOnlyReason == nil }

    // (Used by SheetEditing.swift.)
    var session: Session?
    var syntax: SQLSyntax?
    var expected: Expectation?
    /// Which row and which column has which place: another number once rows or columns have moved. (Rows and columns
    /// that are added at the end move nothing.) What a person asked for is about the places they saw then.
    public internal(set) var layout = 0
    /// The edit whose transaction is open (SheetEditing.swift).
    var running: SheetEdit?
    /// The table that was opened last, and the formulas of tables that are not open (SheetKeeping.swift).
    public internal(set) var lastPath: [String]?
    var kept: [PersistedSheet] = []
    /// The rows are where the table has them: none was written anew and kept its place here.
    public internal(set) var isInTableOrder = true
    var undoSteps: [UndoStep] = [], redoSteps: [UndoStep] = []
    var orderTable: String?
    var pendingStatements: [SheetStatement] = []
    private var instance: Instance?
    /// Another number for every table that is opened.
    private(set) var generation = 0
    /// The table to be opened when what was asked for before is done.
    private var opening: TableSummaryTarget?
    /// How much was asked for and is not done.
    private var waiting = 0
    private var tableNumber = 0
    private var tail: Task<Void, Never>?

    /// How many rows the table has and its highest rowid, when it was looked at last: when they
    /// are others, somebody else has changed the table.
    struct Expectation: Equatable {
        var count: Int
        var highest: Int
    }

    struct Page {
        var rows: [Int]
        var cells: [String?]
        var version: Int
    }
    private var pages: [Int: Page] = [:]
    private var version = 0
    private var wanted = 0..<0
    private var fetching: Task<Void, Never>?

    public init() {}

    deinit { session?.close() }

    /// The instance whose tables are shown (`nil`: the database is closed; the sheet goes).
    public func attach(_ new: Instance?, syntax: SQLSyntax?) {
        guard new !== instance else { return }
        close()
        session?.close()
        session = nil
        instance = new
        self.syntax = syntax
    }

    // MARK: opening

    /// Shows a table or a view. The same one again is read again, with its formulas kept.
    ///
    /// What was typed before is written before: the table that is open goes when that is done.
    public func open(_ new: TableSummaryTarget) {
        if new.path == target?.path, state == .ready || state == .loading { opening = nil; refresh(); return }
        if new.path == opening?.path { return }
        guard waiting > 0 else {
            begin(with: new)
            let generation = self.generation
            chain { [weak self] in
                guard let self, self.generation == generation else { return }
                await self.load(new)
            }
            return
        }
        opening = new
        chain { [weak self] in
            // (Another one may have been asked for since, or this one again.)
            guard let self, self.opening?.path == new.path else { return }
            self.begin(with: new)
            await self.load(new)
        }
    }

    private func begin(with new: TableSummaryTarget) {
        close(keepingTarget: true)
        target = new
        state = .loading
        onChange?()
    }

    public func close() { close(keepingTarget: false) }

    private func close(keepingTarget: Bool) {
        kept = keptWithCurrent()
        generation += 1
        opening = nil
        // (No place of this table is one of the next.)
        layout += 1
        let tables = undoSteps.flatMap(\.tables) + redoSteps.flatMap(\.tables) + [orderTable, listTable, snapshotTable].compactMap { $0 }
        if let session, !tables.isEmpty {
            Task { for table in tables { _ = try? await session.read("DROP TABLE IF EXISTS \(table)", maxRows: 1) } }
        }
        fetching?.cancel()
        fetching = nil
        pages = [:]
        version += 1
        wanted = 0..<0
        source = nil
        readOnlyReason = nil
        isCut = false
        book = FormulaBook()
        note = nil
        sort = nil
        orderTable = nil
        snapshotTable = nil
        expected = nil
        undoSteps = []
        redoSteps = []
        statements = []
        state = .closed
        if !keepingTarget { target = nil; onChange?() }
    }

    private var snapshotTable: String?
    private var listTable: String? {
        if case .listed(let table)? = source?.rows { return table }
        return nil
    }

    /// Waits until everything asked for so far is done.
    public func waitUntilIdle() async {
        while true {
            let last = tail
            await last?.value
            if let fetching { await fetching.value; continue }
            if last == tail { return }
        }
    }

    /// One thing after the other: what is asked for while something is written waits for its turn.
    @discardableResult
    private func chain<T>(_ work: @escaping @MainActor () async -> T) -> Task<T, Never> {
        let before = tail
        waiting += 1
        let task = Task { @MainActor in
            await before?.value
            isWorking = true
            let result = await work()
            isWorking = false
            waiting -= 1
            onChange?()
            return result
        }
        tail = Task { _ = await task.value }
        return task
    }

    func serially<T>(_ work: @escaping @MainActor () async -> T) async -> T { await chain(work).value }

    /// The statement that is running is stopped; what it had written is not kept.
    public func interrupt() { session?.interrupt() }

    func read(_ sql: String, maxRows: Int = 1) async throws -> TextRows {
        if session == nil { session = try instance?.newSession() }
        guard let session else { throw EngineError.closed }
        return try await session.read(sql, maxRows: maxRows)
    }

    /// A name for a temporary table of the sheet's session.
    func newTable(_ purpose: String) -> String {
        tableNumber += 1
        return "temp.main.sheet_\(purpose)_\(tableNumber)"
    }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    private func load(_ target: TableSummaryTarget) async {
        do {
            guard target.path.count == 3 else { throw FormulaError("This table cannot be shown.") }
            let columns = try await readColumns(target)
            guard !columns.isEmpty else { throw FormulaError("There is no table \(target.qualifiedName) any more.") }
            guard !columns.contains(where: { $0.name.lowercased() == "rowid" }) else {
                throw FormulaError("The table has a column called rowid, which hides the row ids DuckDB finds rows by. Rename the column to open the table as a sheet.")
            }
            let database = try await read("SELECT type, CAST(readonly AS VARCHAR) FROM duckdb_databases() WHERE database_name = \(Self.quote(target.path[0]))")
            let isDuckDBs = database.rowCount == 1 && database[0, 0] == "duckdb", isReadOnly = database.rowCount == 1 && database[0, 1] == "true"
            var table = target.sqlName(syntax: syntax)
            if target.kind == .view || !isDuckDBs {
                // Rows without row ids are looked at in a copy.
                readOnlyReason = target.kind == .view ? "A view shows other tables' rows: change them in those tables." : "Only DuckDB's own tables can be changed in a sheet."
                let copy = newTable("view")
                _ = try await read("CREATE TEMP TABLE \(copy) AS SELECT * FROM \(table) LIMIT \(Self.snapshotLimit + 1)")
                snapshotTable = copy
                table = copy
            } else if isReadOnly { readOnlyReason = "The database is open for reading only." }
            source = SheetSource(table: table, name: target.name, columns: columns, rows: .dense(first: 0), rowCount: 0, syntax: syntax)
            try await readRows()
            if snapshotTable != nil, let count = source?.rowCount, count > Self.snapshotLimit {
                source?.rowCount = Self.snapshotLimit
                isCut = true
            }
            await restoreFormulas()
            state = .ready
        } catch {
            state = .failed(words(for: error).message)
        }
    }

    /// The columns as they are now, with what writing to them has to know.
    func readColumns(_ target: TableSummaryTarget) async throws -> [SheetColumn] {
        let path = target.path.map(Self.quote)
        let here = "database_name = \(path[0]) AND schema_name = \(path[1]) AND table_name = \(path[2])"
        let listed = try await read("SELECT column_name, data_type, CAST(is_nullable AS VARCHAR), CAST(column_default IS NOT NULL AS VARCHAR) FROM duckdb_columns() WHERE \(here) ORDER BY column_index", maxRows: 100_000)
        guard target.kind == .table else {
            return (0..<listed.rowCount).map { SheetColumn(name: listed[$0, 0] ?? "", typeName: listed[$0, 1] ?? "", typeClass: ColumnClass(typeName: listed[$0, 1] ?? "")) }
        }
        let generated = try await read("SELECT column_name FROM information_schema.columns WHERE table_catalog = \(path[0]) AND table_schema = \(path[1]) AND table_name = \(path[2]) AND is_generated = 'ALWAYS'", maxRows: 100_000)
        let keyed = try await read("SELECT DISTINCT unnest(constraint_column_names) FROM duckdb_constraints() WHERE \(here) AND constraint_type IN ('PRIMARY KEY', 'UNIQUE', 'FOREIGN KEY')", maxRows: 100_000)
        let indexed = try await read("SELECT CAST(expressions AS VARCHAR) FROM duckdb_indexes() WHERE \(here)", maxRows: 10_000)
        let generatedNames = Set(generated.cells.compactMap { $0 }), keys = Set(keyed.cells.compactMap { $0 }), expressions = indexed.cells.compactMap { $0 }
        return (0..<listed.rowCount).map { row in
            let name = listed[row, 0] ?? "", type = listed[row, 1] ?? ""
            return SheetColumn(name: name, typeName: type, typeClass: ColumnClass(typeName: type), isNullable: listed[row, 2] == "true", hasDefault: listed[row, 3] == "true", isGenerated: generatedNames.contains(name),
                               movesRows: keys.contains(name) || expressions.contains { $0.contains(name) } || SheetColumn.typeMovesRows(type))
        }
    }

    /// Finds out which rows there are: in the order of their rowids, as a range when there are no gaps.
    func readRows() async throws {
        guard var source else { return }
        let old = listTable
        let answer = try await read("SELECT count(*), min(rowid), max(rowid) FROM \(source.table)")
        let count = Int(answer[0, 0] ?? "") ?? 0, first = Int(answer[0, 1] ?? "") ?? 0, last = Int(answer[0, 2] ?? "") ?? -1
        source.rowCount = count
        if count == 0 || last - first + 1 == count { source.rows = .dense(first: first) } else {
            let list = newTable("rows")
            _ = try await read("CREATE TEMP TABLE \(list) AS SELECT row_number() OVER (ORDER BY rowid) - 1 AS p, rowid AS r FROM \(source.table)")
            source.rows = .listed(list)
        }
        expected = Expectation(count: count, highest: last)
        isInTableOrder = true
        self.source = source
        if let old { _ = try? await read("DROP TABLE IF EXISTS \(old)") }
    }

    func readExpectation() async throws -> Expectation {
        guard let source else { throw EngineError.closed }
        let answer = try await read("SELECT count(*), max(rowid) FROM \(source.table)")
        return Expectation(count: Int(answer[0, 0] ?? "") ?? 0, highest: Int(answer[0, 1] ?? "") ?? -1)
    }

    // MARK: reading again

    /// The table may have been changed by somebody else (a query of the editor's): what is shown is read again.
    public func refresh() {
        guard state == .ready, let target else { return }
        let generation = self.generation
        chain { [weak self] in
            guard let self, self.generation == generation, self.state == .ready else { return }
            do { try await self.readAgain(target) } catch { self.state = .failed(self.words(for: error).message) }
        }
    }

    /// The same if the rows are others: a checkpoint gives them other rowids, one that a commit of the sheet's own sets
    /// off as well, and what is read by the old ones would be shown in the wrong places.
    func lookForChanges() async throws {
        guard snapshotTable == nil, let target, let expected, try await readExpectation() != expected else { return }
        try await readAgain(target)
    }

    /// Looks whether the columns or the rows are others than they were; the formulas stay where that can be told.
    func readAgain(_ target: TableSummaryTarget) async throws {
        guard snapshotTable == nil, let old = source, let expected else { return }
        let columns = try await readColumns(target)
        guard !columns.isEmpty else { throw FormulaError("There is no table \(target.qualifiedName) any more.") }
        let now = try await readExpectation()
        if columns != old.columns {
            let names = old.columns.map(\.name)
            source?.columns = columns
            // Columns that were added at the end leave the others where they are.
            if Array(columns.map(\.name).prefix(names.count)) != names { layout += 1; forgetFormulas("The table's columns have changed") }
            forgetSteps()
            onCatalogChange?()
        }
        if now != expected, try await !followRenumbering() {
            if now.count <= expected.count || sort != nil { layout += 1 }
            try await readRows()
            forgetSteps()
            let isLonger = now.count > expected.count && old.rows == source?.rows
            if !isLonger { forgetFormulas("The table's rows have changed") }
            if let sort { try await arrange(by: sort) }
        }
        invalidate()
    }

    /// The formulas do not say any more which cells they are about. Their results stay.
    func forgetFormulas(_ reason: String) {
        guard !book.isEmpty else { return }
        book = FormulaBook()
        note = SheetNote(kind: .info, text: "\(reason) outside the sheet: its formulas were let go of, their results are still there.")
    }

    func forgetSteps() {
        let tables = undoSteps.flatMap(\.tables) + redoSteps.flatMap(\.tables)
        undoSteps = []
        redoSteps = []
        drop(tables)
    }

    func drop(_ tables: [String]) {
        // (In the middle of an edit: when it is committed. If it is taken back they are needed again.)
        if running != nil { running?.dropped += tables; return }
        guard let session, !tables.isEmpty else { return }
        Task { for table in tables { _ = try? await session.read("DROP TABLE IF EXISTS \(table)", maxRows: 1) } }
    }

    // MARK: the rows on screen

    /// The rows of the view that are on screen: they are read if they are not here yet.
    public func show(rows: Range<Int>) {
        wanted = rows
        fetch()
    }

    /// What is shown is out of date: it stays until it has been read again.
    func invalidate() {
        version += 1
        fetch()
    }

    private func fetch() {
        guard fetching == nil, state == .ready, rowCount > 0 else { return }
        let first = max(0, wanted.lowerBound) / Self.pageSize, last = min(max(wanted.upperBound, 1), rowCount) - 1
        guard last >= first * Self.pageSize else { return }
        let needed = Array(first...(last / Self.pageSize)) + [last / Self.pageSize + 1, first - 1]
        guard let page = needed.first(where: { $0 >= 0 && $0 * Self.pageSize < rowCount && pages[$0]?.version != version }) else { return }
        let generation = self.generation, version = self.version
        fetching = Task { [weak self] in
            await self?.serially { [weak self] in
                // (What was asked for before an edit is asked for again after it.)
                guard let self, self.generation == generation, version == self.version, self.state == .ready else { return }
                do {
                    let rows = try await self.read(self.pageStatement(page), maxRows: Self.pageSize)
                    guard self.generation == generation else { return }
                    var numbers: [Int] = [], cells: [String?] = []
                    cells.reserveCapacity(rows.cells.count)
                    for row in 0..<rows.rowCount {
                        numbers.append(Int(rows[row, 0] ?? "") ?? -1)
                        for column in 1..<max(1, rows.columnCount) { cells.append(rows[row, column]) }
                    }
                    self.pages[page] = Page(rows: numbers, cells: cells, version: version)
                    if self.pages.count > Self.pagesKept {
                        for far in self.pages.keys.sorted(by: { abs($0 - page) > abs($1 - page) }).prefix(self.pages.count - Self.pagesKept) { self.pages[far] = nil }
                    }
                } catch {
                    // (An empty page, so that it is not asked for again and again.)
                    self.pages[page] = Page(rows: self.pages[page]?.rows ?? [], cells: self.pages[page]?.cells ?? [], version: version)
                    self.note = SheetNote(kind: .problem, text: self.words(for: error).message)
                }
            }
            guard let self, self.generation == generation else { return }
            self.fetching = nil
            self.fetch()
        }
    }

    /// Rows of the view with the row of the sheet in front. A text is read up to `textLimit`.
    private func pageStatement(_ page: Int) -> String {
        guard let source else { return "SELECT 1" }
        let cells = source.columns.indices.map { index -> String in
            let name = "s." + source.quoted(index)
            switch source.columns[index].typeClass {
            case .number, .boolean, .temporal: return "CAST(\(name) AS VARCHAR)"
            default: return "left(CAST(\(name) AS VARCHAR), \(Self.textLimit + 1))"
            }
        }.joined(separator: ", ")
        let first = page * Self.pageSize, last = first + Self.pageSize - 1
        if let orderTable {
            let picked = "FROM \(orderTable) AS q "
            switch source.rows {
            case .dense(let start): return "SELECT q.p, \(cells) \(picked)LEFT JOIN \(source.table) AS s ON s.rowid = q.p + \(start) WHERE q.q BETWEEN \(first) AND \(last) ORDER BY q.q"
            case .listed(let list): return "SELECT q.p, \(cells) \(picked)JOIN \(list) AS m ON m.p = q.p LEFT JOIN \(source.table) AS s ON s.rowid = m.r WHERE q.q BETWEEN \(first) AND \(last) ORDER BY q.q"
            }
        }
        switch source.rows {
        case .dense(let start): return "SELECT s.rowid - \(start), \(cells) FROM \(source.table) AS s WHERE s.rowid BETWEEN \(start + first) AND \(start + last) ORDER BY s.rowid"
        case .listed(let list): return "SELECT m.p, \(cells) FROM \(list) AS m LEFT JOIN \(source.table) AS s ON s.rowid = m.r WHERE m.p BETWEEN \(first) AND \(last) ORDER BY m.p"
        }
    }

    public func cell(row: Int, column: Int) -> SheetCell {
        guard let page = pages[row / Self.pageSize], page.rows.indices.contains(row % Self.pageSize) else { return .loading }
        let index = row % Self.pageSize * columns.count + column
        guard page.cells.indices.contains(index), page.cells.count == page.rows.count * columns.count else { return .loading }
        guard let text = page.cells[index] else { return .empty }
        let head = CellText.head(text, limit: Self.textLimit)
        return .text(head.isWhole ? text : String(head.text), isCut: !head.isWhole)
    }

    /// The row of the sheet that is shown as row `row` of the view; `nil` while it is not known.
    public func sheetRow(_ row: Int) -> Int? {
        guard orderTable != nil else { return row }
        guard let page = pages[row / Self.pageSize], page.rows.indices.contains(row % Self.pageSize) else { return nil }
        return page.rows[row % Self.pageSize]
    }

    /// The formula of a cell of the view, as it is typed; `nil` for a value.
    public func formula(row: Int, column: Int) -> String? {
        guard !book.isEmpty, let own = sheetRow(row), let region = book.region(row: own, column: column) else { return nil }
        return region.node.text(at: place(row: own, column: column))
    }

    /// Why a cell with a formula is empty.
    public func formulaError(row: Int, column: Int) -> String? {
        guard !book.isEmpty, let own = sheetRow(row) else { return nil }
        // (Of a formula in many rows the ones that have a result are right.)
        guard case .empty = cell(row: row, column: column) else { return nil }
        return book.region(row: own, column: column)?.error
    }

    func place(row: Int, column: Int) -> FormulaPlace {
        FormulaPlace(columnNames: columns.map(\.name), tableName: source?.name ?? "", row: row, column: column)
    }

    /// What a cell is edited as: its formula, or the whole of its value.
    public func editingText(row: Int, column: Int) async -> String {
        if let formula = formula(row: row, column: column) { return formula }
        switch cell(row: row, column: column) {
        case .empty: return ""
        case .text(let text, false): return text.hasPrefix("=") && text.count > 1 ? "'" + text : text
        case .text, .loading: break
        }
        return await serially { [self] in
            guard let source, let own = sheetRow(row) else { return "" }
            let condition = source.rowidCondition(SheetPick(IndexSet(integer: own))) ?? "true"
            return ((try? await read("SELECT CAST(\(source.quoted(column)) AS VARCHAR) FROM \(source.table) WHERE \(condition)"))?.cells.first ?? nil) ?? ""
        }
    }

    // MARK: order

    /// Shows the rows in the order of a column; `nil`: in their own. The table itself stays as it
    /// is, and every row keeps its number.
    public func sort(by key: SortKey?) async {
        let table = generation
        await serially { [self] in
            guard table == generation else { return }
            do {
                try await lookForChanges()
                try await arrange(by: key)
                invalidate()
            } catch { note = SheetNote(kind: .problem, text: words(for: error).message) }
        }
    }

    func arrange(by key: SortKey?) async throws {
        guard let source, key.map({ source.columns.indices.contains($0.column) }) ?? true else { return }
        let old = orderTable
        if let key {
            let table = newTable("order")
            let direction = key.ascending ? "ASC" : "DESC"
            let place = source.place("x")
            _ = try await read("CREATE TEMP TABLE \(table) AS SELECT row_number() OVER (ORDER BY x.\(source.quoted(key.column)) \(direction) NULLS LAST, \(place)) - 1 AS q, \(place) - \(source.literal(0)) AS p FROM \(source.from("x"))")
            orderTable = table
        } else { orderTable = nil }
        sort = key
        placesHaveMoved()
        if let old { _ = try? await read("DROP TABLE IF EXISTS \(old)") }
    }

    /// Rows or columns have other places. (In the middle of an edit: once it is committed. Until then what is asked for is
    /// about the places before it, and if it is taken back those are still right.)
    func placesHaveMoved() { if running != nil { running?.movesPlaces = true } else { layout += 1 } }

    /// The part of a selection that is in the table.
    func inside(_ selection: GridSelection) -> GridSelection? { selection.inside(rowCount: rowCount, columnCount: columns.count) }

    /// The rows of the sheet that rows of the view show; none for the line under the last one.
    func sheetRows(_ rows: ClosedRange<Int>) async throws -> IndexSet {
        guard rows.upperBound >= 0, rows.lowerBound < rowCount else { return IndexSet() }
        let rows = max(0, rows.lowerBound)...min(rowCount - 1, rows.upperBound)
        guard let orderTable, rows.count < rowCount else { return IndexSet(integersIn: rows) }
        guard rows.count <= 1_000_000 else { throw FormulaError("While the sheet is sorted, up to a million rows can be changed at once, or all of them.") }
        let answer = try await read("SELECT p FROM \(orderTable) WHERE q BETWEEN \(rows.lowerBound) AND \(rows.upperBound) ORDER BY p", maxRows: rows.count)
        return IndexSet(answer.cells.compactMap { $0.flatMap { Int($0) } })
    }

    // MARK: words

    /// An error in words for the person at the sheet.
    func words(for error: Error, column: Int? = nil, text: String? = nil) -> FormulaError {
        if let error = error as? FormulaError { return error }
        guard case .sql(let failure)? = error as? EngineError else { return FormulaError((error as? EngineError)?.description ?? error.localizedDescription) }
        let line = failure.message.split(separator: "\n").first.map(String.init) ?? failure.message
        let named = column.flatMap { columns.indices.contains($0) ? columns[$0] : nil }
        switch failure.type {
        case "Conversion":
            guard let named, let text else { return FormulaError(line) }
            let example: String
            switch named.typeClass {
            case .number: example = ""
            case .temporal: example = named.typeName == "DATE" ? " Dates look like 2024-12-31." : named.typeName.hasPrefix("TIMESTAMP") ? " Times look like 2024-12-31 18:30:00." : ""
            case .boolean: example = " It is true or false."
            default: example = ""
            }
            return FormulaError("“\(CellText.oneLine(text, limit: 40))” does not fit \(named.name), which is \(named.typeName).\(example)")
        case "Constraint":
            if line.contains("NOT NULL"), let column = line.components(separatedBy: ".").last { return FormulaError("\(column.trimmingCharacters(in: .whitespaces)) may not be empty.") }
            return FormulaError(line)
        case "Catalog":
            if let name = failure.name, line.contains("unction") { return FormulaError("There is no function \(name.uppercased()).") }
            return FormulaError(line)
        case "TransactionContext", "Transaction": return FormulaError("Another statement is changing this table at the moment. Nothing was written; try again.")
        default: return FormulaError(line)
        }
    }
}

// MARK: - what the window asks

public extension SheetModel {
    /// What is wrong with a formula as far as its text tells, before anything runs.
    func complaint(about text: String, row: Int, column: Int) -> FormulaError? {
        guard text.hasPrefix("="), text.count > 1 else { return nil }
        do { _ = try FormulaParser.parse(text, at: place(row: row < rowCount ? sheetRow(row) ?? row : rowCount, column: column)); return nil } catch { return error as? FormulaError }
    }

    /// The numbers of a selection in a line: "Sum 1,240.5   Average 62.03   Count 20"; `nil` for a single cell.
    func summary(of selection: GridSelection) async -> String? {
        guard !selection.isSingleCell, selection.columns.count <= 50 else { return nil }
        return await serially { [self] in
            guard let source, let selection = inside(selection), let rows = try? await sheetRows(selection.rows), !rows.isEmpty else { return nil }
            let columns = selection.columns.filter { $0 < source.columns.count }
            guard !columns.isEmpty, rows.rangeView.count <= SheetPick.rangeLimit else { return nil }
            let place = source.place("x"), numbers = columns.filter { source.columns[$0].typeClass == .number }
            let parts = columns.map { "count(x.\(source.quoted($0)))" } + numbers.flatMap { ["CAST(sum(x.\(source.quoted($0))) AS DOUBLE)", "count(x.\(source.quoted($0)))"] }
            let condition = source.condition(SheetPick(rows), place: place).map { " WHERE " + $0 } ?? ""
            guard let answer = try? await read("SELECT \(parts.joined(separator: ", ")) FROM \(source.from("x"))\(condition)"), answer.rowCount == 1 else { return nil }
            let filled = columns.indices.reduce(0) { $0 + (Int(answer[0, $1] ?? "") ?? 0) }
            guard !numbers.isEmpty else { return "Count \(Words.count(filled))" }
            var sum = 0.0, count = 0
            for index in numbers.indices {
                sum += Double(answer[0, columns.count + index * 2] ?? "") ?? 0
                count += Int(answer[0, columns.count + index * 2 + 1] ?? "") ?? 0
            }
            guard count > 0 else { return "Count \(Words.count(filled))" }
            return "Sum \(Self.short(sum))   Average \(Self.short(sum / Double(count)))   Count \(Words.count(filled))"
        }
    }

    private static func short(_ value: Double) -> String {
        guard value.isFinite, abs(value) < 1e15 else { return String(format: "%g", value) }
        let digits = String(format: "%.4f", abs(value)).split(separator: ".")
        var decimals = String(digits[1])
        while decimals.hasSuffix("0") { decimals.removeLast() }
        return (value < 0 ? "-" : "") + Words.count(Int(digits[0]) ?? 0) + (decimals.isEmpty ? "" : "." + decimals)
    }
}
