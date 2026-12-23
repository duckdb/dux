// The sheet on DuckDB itself: what is typed is in the table, formulas give what a spreadsheet
// gives, what depends on a cell follows it, and Undo brings back exactly what was there.
import DuckDBEngine
import Foundation
import Testing
@testable import Workbench

@MainActor
final class SheetScratch {
    let scratch: QAScratch
    let instance: Instance
    let session: Session
    let sheet = SheetModel()

    init(_ sql: String..., open table: String = "sales", inFile: Bool = false) async throws {
        scratch = try QAScratch()
        instance = try await scratch.engine.open(inFile ? .file(scratch.directory.appendingPathComponent("sheet.duckdb")) : .memory, options: scratch.options)
        session = try instance.newSession()
        for statement in sql { _ = try await session.read(statement, maxRows: 1) }
        sheet.attach(instance, syntax: scratch.engine.syntax)
        try await open(table)
    }

    deinit { session.close() }

    func open(_ table: String, schema: String = "main") async throws {
        let snapshot = try await instance.catalog.snapshot()
        let target = try #require(TableSummaryTarget.find([snapshot.databases[0].name, schema, table], in: snapshot))
        sheet.open(target)
        sheet.show(rows: 0..<50)
        await sheet.waitUntilIdle()
    }

    /// The table as another session sees it, row by row in the order of `order`.
    func table(_ query: String = "SELECT * FROM sales ORDER BY rowid") async throws -> [[String?]] {
        let rows = try await session.read("SELECT CAST(COLUMNS(*) AS VARCHAR) FROM (\(query))", maxRows: 100_000)
        return (0..<rows.rowCount).map { row in (0..<rows.columnCount).map { rows[row, $0] } }
    }
    func column(_ name: String) async throws -> [String?] { try await table("SELECT \(name) FROM sales ORDER BY rowid").map { $0[0] } }

    /// What the sheet shows in a column.
    func shown(_ column: Int) async -> [String?] {
        sheet.show(rows: 0..<max(1, sheet.rowCount))
        await sheet.waitUntilIdle()
        return (0..<sheet.rowCount).map { if case .text(let text, _) = sheet.cell(row: $0, column: column) { return text } else { return nil } }
    }
    func enter(_ text: String, _ address: String) async -> String? {
        let cell = SheetAddress.selection(address, rowCount: sheet.rowCount + 1, columnCount: sheet.columns.count + 1)!.anchor
        return await sheet.enter(text, row: cell.row, column: cell.column)?.message
    }
    static let sales = "CREATE TABLE sales AS SELECT * FROM (VALUES ('apple', 2.5, 4, DATE '2024-01-05', 0.0), ('pear', 3.0, 2, DATE '2024-02-10', 0.0), ('Plum', 1.5, 10, DATE '2024-02-20', 0.0), ('fig', 8.0, NULL, NULL, 0.0)) t(item, price, qty, day, total)"
    static let typed = "ALTER TABLE sales ALTER price TYPE DOUBLE"
    static let typedTotal = "ALTER TABLE sales ALTER total TYPE DOUBLE"
    static func plain(open table: String = "sales") async throws -> SheetScratch { try await SheetScratch(sales, typed, typedTotal, open: table) }
}

@Suite struct SheetTableListTests {
    @Test func theListHasWhatASearchForEachTableFinds() {
        let column = CatalogColumn(name: "id", typeName: "INTEGER", typeClass: .number)
        func tables(_ names: String...) -> [CatalogTable] { names.map { CatalogTable(name: $0, kind: $0.hasPrefix("v") ? .view : .table, columns: [column], estimatedRowCount: 3) } }
        let snapshot = CatalogSnapshot(databases: [
            CatalogDatabase(name: "home", path: nil, isReadOnly: false, isMain: true, schemas: [CatalogSchema(name: "main", tables: tables("a", "v")), CatalogSchema(name: "other", tables: tables("a"))]),
            CatalogDatabase(name: "far", path: "/far.duckdb", isReadOnly: true, isMain: false, schemas: [CatalogSchema(name: "main", tables: tables("a", "b"))]),
        ])
        let all = TableSummaryTarget.all(in: snapshot)
        #expect(all.map(\.qualifiedName) == ["main.a", "main.v", "other.a", "far.main.a", "far.main.b"])
        #expect(all.allSatisfy { TableSummaryTarget.find($0.path, in: snapshot) == $0 })
        #expect(TableSummaryTarget.all(in: snapshot, limit: 2).map(\.name) == ["a", "v"])
        #expect(TableSummaryTarget.all(in: CatalogSnapshot(databases: [])).isEmpty)
    }
}

@MainActor
@Suite struct SheetEditingTests {
    @Test func typingAValueUpdatesTheRow() async throws {
        let it = try await SheetScratch.plain()
        #expect(it.sheet.state == .ready)
        #expect(it.sheet.rowCount == 4)
        #expect(await it.shown(0) == ["apple", "pear", "Plum", "fig"])
        #expect(await it.enter("9.75", "B2") == nil)
        #expect(try await it.column("price") == ["2.5", "9.75", "1.5", "8.0"])
        #expect(await it.shown(1) == ["2.5", "9.75", "1.5", "8.0"])
        #expect(it.sheet.statements.last?.sql == "UPDATE sales SET price = 9.75 WHERE rowid = 1")
        #expect(await it.enter("it's", "A1") == nil)
        #expect(it.sheet.statements.last?.sql == "UPDATE sales SET item = 'it''s' WHERE rowid = 0")
    }

    @Test func whatDoesNotFitIsRefusedAndNothingIsWritten() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("many", "C1") == "“many” does not fit qty, which is INTEGER.")
        #expect(await it.enter("31/12", "D1")?.contains("Dates look like 2024-12-31") == true)
        #expect(try await it.column("qty") == ["4", "2", "10", nil])
        #expect(it.sheet.undoLabel == nil)
        // The session is not left in a failed transaction.
        #expect(await it.enter("7", "C1") == nil)
        #expect(try await it.column("qty") == ["7", "2", "10", nil])
    }

    @Test func numbersAreReadAsPeopleWriteThem() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("1,234.50", "B1") == nil)
        #expect(await it.enter("12%", "B2") == nil)
        #expect(await it.enter("", "B3") == nil)
        #expect(try await it.column("price") == ["1234.5", "0.12", nil, "8.0"])
        #expect(await it.enter("2.5", "C1") == nil)
        #expect(it.sheet.note?.text == "Stored as 3: qty is INTEGER.")
    }

    @Test func undoAndRedoBringBackTheValues() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("9", "B1") == nil)
        #expect(await it.enter("10", "B1") == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.column("price").first == "9.0")
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.column("price").first == "2.5")
        #expect(it.sheet.undoLabel == nil)
        #expect(await it.sheet.redo() == nil)
        #expect(await it.sheet.redo() == nil)
        #expect(try await it.column("price").first == "10.0")
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.column("price").first == "9.0")
    }

    @Test func rowsAreAddedAndDeleted() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("kiwi", "A5") == nil)
        #expect(it.sheet.rowCount == 5)
        #expect(try await it.column("item") == ["apple", "pear", "Plum", "fig", "kiwi"])
        #expect(await it.sheet.deleteRows(1...2) == nil)
        #expect(try await it.column("item") == ["apple", "fig", "kiwi"])
        #expect(await it.shown(0) == ["apple", "fig", "kiwi"])
        // The right row is written after a gap.
        #expect(await it.enter("fig!", "A2") == nil)
        #expect(try await it.column("item") == ["apple", "fig!", "kiwi"])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(0) == ["apple", "pear", "Plum", "fig", "kiwi"])
        #expect(await it.shown(2) == ["4", "2", "10", nil, nil])
        #expect(await it.enter("PEAR", "A2") == nil)
        #expect(try await it.table("SELECT item FROM sales WHERE qty = 2") == [["PEAR"]])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(0) == ["apple", "pear", "Plum", "fig"])
        #expect(await it.sheet.redo() == nil)
        #expect(it.sheet.rowCount == 5)
    }

    @Test func aRowThatDuckDBMovesKeepsItsPlace() async throws {
        let it = try await SheetScratch(SheetScratch.sales, "CREATE UNIQUE INDEX names ON sales(item)")
        #expect(it.sheet.columns[0].movesRows)
        #expect(await it.enter("apricot", "A1") == nil)
        #expect(await it.shown(0) == ["apricot", "pear", "Plum", "fig"])
        #expect(await it.enter("99", "C1") == nil)
        #expect(await it.enter("50", "C2") == nil)
        #expect(try await it.table("SELECT item, qty FROM sales ORDER BY item") == [["Plum", "10"], ["apricot", "99"], ["fig", nil], ["pear", "50"]])
        #expect(await it.enter("pear", "A1")?.contains("pear") == true)
        for _ in 0..<3 { #expect(await it.sheet.undo() == nil) }
        #expect(await it.shown(0) == ["apple", "pear", "Plum", "fig"])
        #expect(await it.shown(2) == ["4", "2", "10", nil])
    }

    @Test func aTableChangedElsewhereIsReadAgainInsteadOfWrittenTo() async throws {
        let it = try await SheetScratch.plain()
        _ = try await it.session.read("DELETE FROM sales WHERE item = 'apple'", maxRows: 1)
        #expect(await it.enter("1", "B1")?.contains("changed outside the sheet") == true)
        #expect(try await it.column("price") == ["3.0", "1.5", "8.0"])
        #expect(await it.shown(0) == ["pear", "Plum", "fig"])
        #expect(await it.enter("1", "B1") == nil)
        #expect(try await it.table("SELECT price FROM sales WHERE item = 'pear'") == [["1.0"]])
    }

    @Test func aViewCanBeLookedAtOnly() async throws {
        let it = try await SheetScratch(SheetScratch.sales, "CREATE VIEW cheap AS SELECT item, price FROM sales WHERE price < 3", open: "cheap")
        #expect(await it.shown(0) == ["apple", "Plum"])
        #expect(!it.sheet.isEditable)
        #expect(await it.enter("x", "A1")?.contains("view") == true)
    }

    @Test func sortingShowsAnotherOrderAndWritesToTheRightRow() async throws {
        let it = try await SheetScratch.plain()
        await it.sheet.sort(by: SortKey(column: 1, ascending: false))
        #expect(await it.shown(0) == ["fig", "pear", "apple", "Plum"])
        #expect(it.sheet.sheetRow(0) == 3)
        #expect(await it.enter("FIG", "A1") == nil)
        #expect(try await it.column("item") == ["apple", "pear", "Plum", "FIG"])
        #expect(await it.sheet.deleteRows(0...0) == nil)
        #expect(await it.shown(0) == ["pear", "apple", "Plum"])
        await it.sheet.sort(by: nil)
        #expect(await it.shown(0) == ["apple", "pear", "Plum"])
    }

    @Test func columnsAreAddedRenamedAndDeleted() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.sheet.addColumn(named: "sum", type: nil, formula: "=price*qty") == nil)
        #expect(it.sheet.columns.last?.typeName == "DOUBLE")
        #expect(try await it.column("\"sum\"") == ["10.0", "6.0", "15.0", nil])
        #expect(await it.enter("done", "G1") == nil)
        #expect(it.sheet.columns.last?.name == "column7")
        #expect(await it.sheet.undo() == nil)
        #expect(it.sheet.columns.count == 6)
        #expect(await it.sheet.renameColumn(5, to: "unit total") == nil)
        #expect(await it.enter("5", "B1") == nil)
        #expect(try await it.column("\"unit total\"").first == "20.0")
        #expect(await it.sheet.deleteColumn(1) == nil)
        #expect(it.sheet.columns.map(\.name) == ["item", "qty", "day", "total", "unit total"])
        #expect(await it.sheet.addColumn(named: "Item", type: nil, formula: nil)?.message == "There is a column Item already.")
    }

    @Test func pastingWritesABlockAndAddsRows() async throws {
        let it = try await SheetScratch.plain()
        let clip = SheetClip(text: "a\t1\nb\t2,000\n\"c\tc\"\t\n")
        #expect(clip.cells == [["a", "1"], ["b", "2,000"], ["c\tc", nil]])
        #expect(await it.sheet.paste(clip, into: GridSelection(anchor: GridCell(row: 2, column: 0))) == nil)
        #expect(await it.shown(0) == ["apple", "pear", "a", "b", "c\tc"])
        #expect(await it.shown(1) == ["2.5", "3.0", "1.0", "2000.0", nil])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(0) == ["apple", "pear", "Plum", "fig"])
        #expect(await it.shown(1) == ["2.5", "3.0", "1.5", "8.0"])
    }
}

@MainActor
@Suite struct SheetFormulaTests {
    /// Every formula with what the cell holds afterwards, in the column `total` of the first row.
    @Test func formulasGiveWhatASpreadsheetGives() async throws {
        let it = try await SheetScratch(SheetScratch.sales, SheetScratch.typed, "ALTER TABLE sales ALTER total TYPE VARCHAR")
        for (formula, result) in [
            ("=B1*C1", "10.0"), ("=price*[@qty]+1", "11.0"), ("=B2*C2", "6.0"), ("=B1+B9", nil), ("=2+3*4", "14"), ("=(2+3)*4", "20"),
            ("=-2^2", "4.0"), ("=2^3^2", "64.0"), ("=10%", "0.1"), ("=7/2", "3.5"), ("=1/0", nil), ("=B1*C4", nil), ("=IFERROR(1/0,5)", "5.0"),
            ("=SUM(B:B)", "15.0"), ("=SUM(B1:B2)", "5.5"), ("=SUM(B1:C2)", "11.5"), ("=SUM([price])", "15.0"), ("=SUM(B1,C1,1)", "7.5"), ("=SUM(B1:C1)", "6.5"),
            ("=AVERAGE(B:B)", "3.75"), ("=AVERAGE(B1:C1)", "3.25"), ("=COUNT(C:C)", "3"), ("=COUNTA(A:A)", "4"), ("=COUNTBLANK(C:C)", "1"), ("=COUNT(A:A)", "0"),
            ("=MIN(B:B)", "1.5"), ("=MAX(B1:C3)", "10.0"), ("=MAX(D:D)", "2024-02-20"), ("=MEDIAN(B:B)", "2.75"), ("=MEDIAN(1,B1,9)", "2.5"), ("=LARGE(B:B,2)", "3.0"),
            ("=SMALL(B:B,1)", "1.5"), ("=PRODUCT(C:C)", "80.0"), ("=SUMPRODUCT(B:B,C:C)", "31.0"), ("=RANK(B1,B:B)", "3"), ("=PERCENTILE(B:B,0.5)", "2.75"),
            ("=IF(B1>2,\"big\",\"small\")", "big"), ("=IF(A1=\"APPLE\",1,0)", "1"), ("=IF(C4=\"\",\"none\",C4)", "none"), ("=IF(\"\"=C4,1,2)", "1"), ("=IF(C1<>(\"\"),1,2)", "1"), ("=A1=\"\"", "false"), ("=\"\"<>A1", "true"), ("=C4<>\"\"", "false"),
            ("=IF(AND(B1>2,C1<3),1,2)", "2"),
            ("=IFS(B1>5,\"a\",B1>2,\"b\")", "b"), ("=SWITCH(A1,\"pear\",1,\"apple\",2,3)", "2"), ("=NOT(B1>2)", "false"),
            ("=SUMIF(C:C,\">2\",B:B)", "4.0"), ("=SUMIF(C:C,\">\"&C2)", "14"), ("=COUNTIF(A:A,\"p*\")", "2"), ("=COUNTIF(A:A,\"plum\")", "1"), ("=COUNTIFS(B:B,\">2\",C:C,\"<5\")", "2"),
            ("=COUNTIF(A:A,\"<>apple\")", "3"), ("=AVERAGEIF(B:B,\"<3\")", "2.0"), ("=MAXIFS(B:B,C:C,\">1\")", "3.0"),
            ("=XLOOKUP(\"PLUM\",A:A,B:B)", "1.5"), ("=XLOOKUP(\"kiwi\",A:A,B:B,\"no\")", "no"), ("=VLOOKUP(\"pear\",A:C,3,FALSE)", "2"),
            ("=INDEX(B:B,MATCH(\"fig\",A:A,0))", "8.0"), ("=MATCH(\"pear\",A:A,0)", "2"), ("=INDEX(B2:B4,2)", "1.5"), ("=ROW()", "1"), ("=ROW(B7)", "7"), ("=COLUMN()", "5"), ("=ROWS(B2:B9)", "8"),
            ("=ROUND(2.567,1)", "2.6"), ("=ROUND(1234.5,-2)", "1200"), ("=ROUNDUP(1.1*100,0)", "110"), ("=ROUNDDOWN(-2.9)", "-2"), ("=INT(-2.5)", "-3"), ("=MOD(-7,3)", "2.0"), ("=CEILING(7,5)", "10.0"),
            ("=ABS(-4)", "4"), ("=SQRT(16)", "4.0"), ("=SQRT(-1)", nil), ("=LOG(100)", "2.0"), ("=LOG(8,2)", "3.0"),
            ("=A1&\"-\"&C1", "apple-4"), ("=LEFT(A1,2)", "ap"), ("=RIGHT(A1)", "e"), ("=MID(A1,2,3)", "ppl"), ("=LEN(A1)", "5"), ("=UPPER(A1)", "APPLE"), ("=PROPER(\"john o SMITH\")", "John O Smith"),
            ("=TRIM(\"  a   b \")", "a b"), ("=SUBSTITUTE(A1,\"p\",\"b\")", "abble"), ("=FIND(\"p\",A1)", "2"), ("=SEARCH(\"P\",A1,3)", "3"), ("=EXACT(A1,\"Apple\")", "false"),
            ("=TEXTJOIN(\", \",TRUE,A1:A3)", "apple, pear, Plum"), ("=CONCAT(A1,B1)", "apple2.5"), ("=VALUE(\"1,200\")", "1200.0"), ("=TEXT(1234.5,\"#,##0.00\")", "1,234.50"), ("=TEXT(0.256,\"0.0%\")", "25.6%"),
            ("=TEXT(D1,\"d mmm yyyy\")", "5 Jan 2024"), ("=YEAR(D1)", "2024"), ("=D2-D1", "36"), ("=D1+30", "2024-02-04"), ("=EOMONTH(D1,1)", "2024-02-29"), ("=EDATE(D1,1)", "2024-02-05"),
            ("=DATE(2023,14,1)", "2024-02-01"), ("=DATEDIF(D1,D3,\"M\")", "1"), ("=WEEKDAY(D1)", "6"), ("=IF(D1>\"2024-01-01\",1,0)", "1"),
            ("=levenshtein(A1,A2)", "4"), ("=quantile_cont(B:B,0.5)", "2.75"), ("=A1:A1", "apple?"),
        ] as [(String, String?)] {
            let wrong = await it.enter(formula, "E1")
            if result == "apple?" { #expect(wrong != nil); continue }
            #expect(wrong == nil, "\(formula)")
            #expect(try await it.column("total").first == result, "\(formula)")
            #expect(it.sheet.formula(row: 0, column: 4) != nil)
        }
    }

    @Test func whatCannotBeReadIsSaidInWords() async throws {
        let it = try await SheetScratch.plain()
        for (formula, words) in [("=B1*", "missing after"), ("=SUM(B1", "closing parenthesis"), ("=Z1", "There is no column Z"), ("=foo", "There is no column “foo”"), ("=NOSUCH(1)", "There is no function NOSUCH"),
                                 ("=B:B", "many values"), ("=E1+1", "depends on its own result"), ("=SUM(E:E)", "depends on its own result"), ("=OFFSET(A1,1,1)", "not available"), ("=ROUND()", "needs more"),
                                 ("=VLOOKUP(1,A:B,2)", "exact match"), ("=A1:B2", "many values"), ("=\"a", "closing quote"), ("=read_text('/etc/passwd')", "cannot be used")] {
            let said = await it.enter(formula, "E1")
            #expect(said?.contains(words) == true, "\(formula): \(said ?? "nothing")")
        }
        #expect(try await it.column("total") == ["0.0", "0.0", "0.0", "0.0"])
        #expect(it.sheet.book.isEmpty)
    }

    @Test func whatDependsOnACellFollowsIt() async throws {
        let it = try await SheetScratch(SheetScratch.sales, SheetScratch.typed, SheetScratch.typedTotal, "ALTER TABLE sales ADD COLUMN share DOUBLE")
        #expect(await it.enter("=B1*C1", "E1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 4), focus: GridCell(row: 3, column: 4))) == nil)
        #expect(it.sheet.statements.last?.sql == "UPDATE sales SET total = price * qty WHERE rowid BETWEEN 1 AND 3")
        #expect(await it.enter("=E1/SUM(E:E)", "F1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 5), focus: GridCell(row: 3, column: 5))) == nil)
        #expect(try await it.column("total") == ["10.0", "6.0", "15.0", nil])
        #expect(await it.enter("5", "C4") == nil)
        #expect(try await it.column("total") == ["10.0", "6.0", "15.0", "40.0"])
        #expect(try await it.column("round(share, 4)") == ["0.1408", "0.0845", "0.2113", "0.5634"])
        #expect(it.sheet.formula(row: 2, column: 4) == "=B3*C3")
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.column("total") == ["10.0", "6.0", "15.0", nil])
        // A value typed over a formula takes its place; the others go on.
        #expect(await it.enter("1", "E1") == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == nil)
        #expect(it.sheet.formula(row: 1, column: 4) == "=B2*C2")
        #expect(await it.sheet.undo() == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == "=B1*C1")
        // A new row is calculated like the others.
        #expect(await it.enter("kiwi", "A5") == nil)
        #expect(it.sheet.formula(row: 4, column: 4) == "=B5*C5")
        #expect(await it.enter("2", "B5") == nil)
        #expect(await it.enter("3", "C5") == nil)
        #expect(try await it.column("total").last == "6.0")
    }

    @Test func runningCalculationsGoFromRowToRow() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS n, i % 5 AS qty, 0::DOUBLE AS balance, 0::DOUBLE AS total, 0::DOUBLE AS near FROM range(3000) r(i)")
        #expect(await it.enter("=B1", "C1") == nil)
        #expect(await it.sheet.enter("=C1+B2", into: GridSelection(anchor: GridCell(row: 1, column: 2), focus: GridCell(row: 2999, column: 2)), row: 1, column: 2) == nil)
        #expect(await it.sheet.enter("=SUM(B$1:B1)", into: GridSelection(anchor: GridCell(row: 0, column: 3), focus: GridCell(row: 2999, column: 3)), row: 0, column: 3) == nil)
        #expect(await it.sheet.enter("=AVERAGE(B1:B3)", into: GridSelection(anchor: GridCell(row: 0, column: 4), focus: GridCell(row: 2999, column: 4)), row: 0, column: 4) == nil)
        let check = "SELECT count(*) FROM (SELECT *, sum(qty) OVER (ORDER BY n) AS s, avg(qty) OVER (ORDER BY n ROWS BETWEEN CURRENT ROW AND 2 FOLLOWING) AS a FROM sales) WHERE balance <> s OR total <> s OR abs(near - a) > 1e-9"
        #expect(try await it.table(check) == [["0"]])
        #expect(await it.enter("100", "B2001") == nil)
        #expect(try await it.table(check) == [["0"]])
        #expect(it.sheet.formula(row: 2999, column: 3) == "=SUM(B$1:B3000)")
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.table(check) == [["0"]])
    }

    @Test func columnsThatTakeTurnsAreCalculatedRowByRow() async throws {
        // A loan: what is owed after a year is what was owed before, with interest, less the payment.
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS year, 0::DOUBLE AS opening, 0::DOUBLE AS closing FROM range(5) r(i)")
        #expect(await it.enter("1000", "B1") == nil)
        #expect(await it.sheet.enter("=B1*1.1-200", into: GridSelection(anchor: GridCell(row: 0, column: 2), focus: GridCell(row: 4, column: 2)), row: 0, column: 2) == nil)
        #expect(await it.sheet.enter("=C1", into: GridSelection(anchor: GridCell(row: 1, column: 1), focus: GridCell(row: 4, column: 1)), row: 1, column: 1) == nil)
        #expect(try await it.column("round(closing, 2)") == ["900.0", "790.0", "669.0", "535.9", "389.49"])
        #expect(await it.enter("500", "B1") == nil)
        #expect(try await it.column("round(closing, 1)").last == "-415.8")
    }

    @Test func aRunningFormulaStaysInItsRows() async throws {
        // In rows 2 and 3 only: what is below is nobody's result.
        for (formula, sums) in [("=SUM(A$1:A1)", ["5", "5", "10", "7", "8"]), ("=A1+SUM(A$1:A1)", ["5", "10", "25", "7", "8"]), ("=A1+1", ["5", "6", "7", "7", "8"])] {
            let it = try await SheetScratch("CREATE TABLE sales AS SELECT i + 4 AS a, 0 AS b FROM range(5) t(i)", "UPDATE sales SET a = 5 WHERE rowid = 0")
            #expect(await it.sheet.enter(formula, into: GridSelection(anchor: GridCell(row: 1, column: 0), focus: GridCell(row: 2, column: 0)), row: 1, column: 0) == nil)
            #expect(try await it.column("a") == sums, "\(formula)")
            #expect(await it.sheet.undo() == nil)
            #expect(try await it.column("a") == ["5", "5", "6", "7", "8"])
        }
        // The same from below, in a sheet whose rows have gaps.
        let up = try await SheetScratch("CREATE TABLE sales AS SELECT i + 1 AS a FROM range(5) t(i)", "DELETE FROM sales WHERE a = 2")
        #expect(await up.sheet.enter("=SUM(A3:A$4)", into: GridSelection(anchor: GridCell(row: 1, column: 0), focus: GridCell(row: 2, column: 0)), row: 1, column: 0) == nil)
        #expect(try await up.column("a") == ["1", "10", "5", "5"])
    }

    @Test func aFormulaInScatteredRowsReadsItsOwnResults() async throws {
        // Rows 3, 5 and 8 have the value two rows up plus one: 5 needs what 3 gives; nothing else does.
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT 10 * (i + 1) AS a, 0 AS b FROM range(9) t(i)")
        for row in [7, 4, 2] { #expect(await it.sheet.enter("=A\(row - 1)+1", row: row, column: 0) == nil) }
        #expect(it.sheet.book.regions.count == 1)
        #expect(try await it.column("a") == ["10", "20", "11", "40", "12", "60", "70", "61", "90"])
        #expect(await it.enter("100", "A1") == nil)
        #expect(try await it.column("a") == ["100", "20", "101", "40", "102", "60", "70", "61", "90"])
        #expect(await it.sheet.recalculate() == nil)
        #expect(try await it.column("a") == ["100", "20", "101", "40", "102", "60", "70", "61", "90"])
        // From below, in two stretches of which the upper one needs the lower one.
        for (rows, first) in [(5...6, 5), (2...4, 2)] {
            #expect(await it.sheet.enter("=B\(first + 2)+1", into: GridSelection(anchor: GridCell(row: rows.lowerBound, column: 1), focus: GridCell(row: rows.upperBound, column: 1)), row: first, column: 1) == nil)
        }
        #expect(await it.sheet.enter("5", row: 7, column: 1) == nil)
        #expect(try await it.column("b") == ["0", "0", "10", "9", "8", "7", "6", "5", "0"])
        #expect(await it.sheet.enter("0", row: 4, column: 1) == nil)
        #expect(await it.sheet.enter("1", row: 7, column: 1) == nil)
        #expect(try await it.column("b") == ["0", "0", "2", "1", "0", "3", "2", "1", "0"])
    }

    @Test func aFormulaThatFailsLaterLosesItsResultAndSaysWhy() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT 2::INTEGER AS a, 3::INTEGER AS b")
        #expect(await it.enter("=A1*1000000", "B1") == nil)
        #expect(try await it.column("b") == ["2000000"])
        #expect(await it.enter("2000000000", "A1") == nil)
        #expect(try await it.table() == [["2000000000", nil]])
        // (The reason belongs to a cell that is shown empty: it is there when the cell has been read again.)
        #expect(await it.shown(1) == [nil])
        #expect(it.sheet.formulaError(row: 0, column: 1) != nil)
        #expect(await it.enter("3", "A1") == nil)
        #expect(try await it.column("b") == ["3000000"])
        #expect(await it.shown(1) == ["3000000"])
        #expect(it.sheet.formulaError(row: 0, column: 1) == nil)
    }

    @Test func deletingRowsMovesReferences() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("=B4*2", "E1") == nil)
        #expect(await it.enter("=SUM(B1:B4)", "E2") == nil)
        #expect(await it.sheet.deleteRows(2...2) == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == "=B3*2")
        #expect(it.sheet.formula(row: 1, column: 4) == "=SUM(B1:B3)")
        #expect(try await it.column("total").prefix(2) == ["16.0", "13.5"])
        #expect(await it.sheet.deleteRows(2...2) == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == "=#REF!*2")
        let left = try await it.column("total")
        #expect(left == [nil, "5.5"])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == "=B4*2")
        #expect(await it.shown(4) == ["16.0", "15.0", "0.0", "0.0"])
    }

    @Test func aSharedFormulaKeepsItsCellsWhenRowsGo() async throws {
        // Four rows below, three rows further down, and from a pinned row to a far one: each row goes on with the cells it had.
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i + 1 AS a, 0 AS b, 0 AS c, 0 AS d FROM range(12) t(i)")
        func fill(_ text: String, _ column: Int, _ rows: ClosedRange<Int>) async -> FormulaError? {
            await it.sheet.enter(text, into: GridSelection(anchor: GridCell(row: rows.lowerBound, column: column), focus: GridCell(row: rows.upperBound, column: column)), row: rows.lowerBound, column: column)
        }
        #expect(await fill("=A5*10", 1, 0...7) == nil)
        #expect(await fill("=SUM(A4:A6)", 2, 0...5) == nil)
        #expect(await fill("=SUM(A$2:A5)", 3, 0...7) == nil)
        #expect(try await it.column("b") == ["50", "60", "70", "80", "90", "100", "110", "120", "0", "0", "0", "0"])
        #expect(await it.sheet.deleteRows(6...6) == nil)
        #expect(try await it.column("b") == ["50", "60", nil, "80", "90", "100", "120", "0", "0", "0", "0"])
        #expect(try await it.column("c") == ["15", "11", "14", "17", "27", "30", "0", "0", "0", "0", "0"])
        #expect(try await it.column("d") == ["14", "20", "20", "28", "37", "47", "70", "0", "0", "0", "0"])
        #expect(it.sheet.formula(row: 0, column: 1) == "=A5*10")
        #expect(it.sheet.formula(row: 3, column: 1) == "=A7*10")
        #expect(it.sheet.formula(row: 1, column: 2) == "=SUM(A5:A6)")
        // A row above everything: the pinned one is row 1 now.
        #expect(await it.sheet.deleteRows(0...0) == nil)
        #expect(it.sheet.formula(row: 0, column: 3) == "=SUM(A$1:A5)")
        #expect(try await it.column("d") == ["20", "20", "28", "37", "47", "70", "0", "0", "0", "0"])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(3) == ["14", "20", "27", "35", "44", "54", "65", "77", "0", "0", "0", "0"])
        #expect(it.sheet.formula(row: 7, column: 1) == "=A12*10")
    }

    @Test func pastedRowsAreCalculatedAndCounted() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i + 1 AS a, 0 AS twice, 0 AS every, 0 AS here FROM range(3) t(i)")
        #expect(await it.sheet.enter("=A1*2", into: GridSelection(anchor: GridCell(row: 0, column: 1), focus: GridCell(row: 2, column: 1)), row: 0, column: 1) == nil)
        #expect(await it.enter("=SUM(A:A)", "C1") == nil)
        #expect(await it.sheet.paste(SheetClip(text: "10\n20\n30"), into: GridSelection(anchor: GridCell(row: 2, column: 0))) == nil)
        #expect(try await it.table() == [["1", "2", "63", "0"], ["2", "4", "0", "0"], ["10", "20", "0", "0"], ["20", "40", nil, nil], ["30", "60", nil, nil]])
        #expect(it.sheet.formula(row: 4, column: 1) == "=A5*2")
        // Formulas from the clipboard are formulas in the new rows as well.
        guard case .success(let clip) = await it.sheet.copy(GridSelection(anchor: GridCell(row: 0, column: 0), focus: GridCell(row: 1, column: 1))) else { Issue.record("nothing copied"); return }
        #expect(await it.sheet.paste(clip, into: GridSelection(anchor: GridCell(row: 4, column: 0))) == nil)
        #expect(try await it.table().suffix(2) == [["1", "2", nil, nil], ["2", "4", nil, nil]])
        #expect(it.sheet.formula(row: 5, column: 1) == "=A6*2")
        #expect(try await it.column("every").first == "36")
        #expect(await it.sheet.undo() == nil)
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.table() == [["1", "2", "6", "0"], ["2", "4", "0", "0"], ["3", "6", "0", "0"]])
    }

    @Test func aFormulaTheTableRefusesInOneRow() async throws {
        let it = try await SheetScratch("CREATE TABLE sales(a INTEGER, b INTEGER CHECK (b < 60))", "INSERT INTO sales SELECT i + 1, 0 FROM range(4) t(i)")
        func isRefused(_ row: Int) -> Bool { it.sheet.formulaError(row: row, column: 1)?.contains("CHECK") == true }
        #expect(await it.sheet.enter("=A1*10", into: GridSelection(anchor: GridCell(row: 0, column: 1), focus: GridCell(row: 2, column: 1)), row: 0, column: 1) == nil)
        #expect(await it.enter("9", "A2") == nil)
        #expect(await it.shown(1) == ["10", nil, "30", "0"])
        #expect(isRefused(1))
        // The others go on without it, and the same formula in another cell does not hide what is wrong with this one.
        #expect(await it.enter("2", "A1") == nil)
        #expect(await it.sheet.enter("=A4*10", row: 3, column: 1) == nil)
        #expect(await it.shown(1) == ["20", nil, "30", "40"])
        #expect(isRefused(1))
        // Two that are calculated together are empty together, and both have their results when the table takes them.
        #expect(await it.sheet.paste(SheetClip(text: "8\n5"), into: GridSelection(anchor: GridCell(row: 2, column: 0))) == nil)
        #expect(await it.shown(1) == ["20", nil, nil, nil])
        #expect(isRefused(3))
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(1) == ["20", nil, "30", "40"])
        #expect(await it.sheet.redo() == nil)
        #expect(await it.sheet.paste(SheetClip(text: "3\n4"), into: GridSelection(anchor: GridCell(row: 1, column: 0))) == nil)
        #expect(await it.shown(1) == ["20", "30", "40", "50"])
        #expect(!isRefused(1) && !isRefused(3))
        // All of the column again: a new row has it too.
        #expect(await it.sheet.enter("1", row: 4, column: 0) == nil)
        #expect(await it.shown(1) == ["20", "30", "40", "50", "10"])
    }

    @Test func fillingGoesOnWithASeriesAndToTheRight() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS n, i::INTEGER AS a, i::INTEGER AS b, NULL::DATE AS day FROM range(6) r(i)")
        #expect(await it.enter("10", "B1") == nil)
        #expect(await it.enter("15", "B2") == nil)
        let two = GridSelection(anchor: GridCell(row: 0, column: 1), focus: GridCell(row: 1, column: 1))
        #expect(await it.sheet.fill(from: two, to: GridSelection(anchor: GridCell(row: 0, column: 1), focus: GridCell(row: 5, column: 1))) == nil)
        #expect(try await it.column("a") == ["10", "15", "20", "25", "30", "35"])
        #expect(await it.enter("=A1+1", "B1") == nil)
        #expect(await it.sheet.fillRight(GridSelection(anchor: GridCell(row: 0, column: 1), focus: GridCell(row: 0, column: 2))) == nil)
        #expect(it.sheet.formula(row: 0, column: 2) == "=B1+1")
        #expect(try await it.column("b").first == "2")
        guard case .success(let clip) = await it.sheet.copy(GridSelection(anchor: GridCell(row: 0, column: 1))) else { Issue.record("nothing copied"); return }
        #expect(await it.sheet.paste(clip, into: GridSelection(anchor: GridCell(row: 3, column: 1), focus: GridCell(row: 4, column: 1))) == nil)
        #expect(it.sheet.formula(row: 4, column: 1) == "=A5+1")
        #expect(try await it.column("a") == ["1", "15", "20", "4", "5", "35"])
    }
}

@MainActor
@Suite struct SheetKeepingTests {
    static let other = "CREATE TABLE other AS SELECT 1 AS n"

    /// What a window writes down and reads again.
    static func written(_ sheet: SheetModel) throws -> PersistedSheets {
        try JSONDecoder().decode(PersistedSheets.self, from: JSONEncoder().encode(try #require(sheet.persisted)))
    }

    @Test func formulasAreThereAgainWhenTheTableIs() async throws {
        let it = try await SheetScratch(SheetScratch.sales, SheetScratch.typed, SheetScratch.typedTotal, Self.other)
        #expect(await it.enter("=B1*C1", "E1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 4), focus: GridCell(row: 2, column: 4))) == nil)
        #expect(await it.enter("=SUM(E$1:E$3)", "E4") == nil)
        try await it.open("other")
        #expect(it.sheet.book.isEmpty)
        try await it.open("sales")
        #expect(it.sheet.formula(row: 2, column: 4) == "=B3*C3")
        #expect(it.sheet.formula(row: 3, column: 4) == "=SUM(E$1:E$3)")
        #expect(await it.enter("100", "B1") == nil)
        #expect(try await it.column("total") == ["400.0", "6.0", "15.0", "421.0"])
    }

    @Test func aFormulaThatLooksAboveTheFirstRowIsKept() async throws {
        // A running balance whose first row was deleted: the one that is first now has no row above it.
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i + 1 AS a, 0 AS b, 0 AS c FROM range(5) t(i)", Self.other)
        for (text, column) in [("=B1+A2", 1), ("=SUM(A1:A2)", 2)] {
            #expect(await it.sheet.enter(text, into: GridSelection(anchor: GridCell(row: 1, column: column), focus: GridCell(row: 4, column: column)), row: 1, column: column) == nil)
        }
        #expect(await it.sheet.deleteRows(0...0) == nil)
        let balance = try await it.column("b"), pairs = try await it.column("c")
        #expect(pairs == ["2", "5", "7", "9"])
        #expect(it.sheet.formula(row: 0, column: 2) == "=SUM(A1:A1)")
        try await it.open("other")
        try await it.open("sales")
        #expect(it.sheet.formula(row: 1, column: 1) == "=B1+A2")
        #expect(it.sheet.formula(row: 3, column: 2) == "=SUM(A3:A4)")
        #expect(await it.sheet.recalculate() == nil)
        #expect(try await it.column("b") == balance)
        #expect(try await it.column("c") == pairs)
    }

    @Test func formulasOutliveTheWindow() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("=IF(C1>3,\"many #REF!\",A2)&A1", "A3") == nil)
        #expect(await it.enter("=B2*2", "E1") == nil)
        #expect(await it.sheet.deleteRows(1...1) == nil)
        #expect(it.sheet.formula(row: 0, column: 4) == "=#REF!*2")
        let saved = try Self.written(it.sheet)
        #expect(saved.open?.last == "sales")
        let next = SheetModel()
        next.restore(saved)
        next.attach(it.instance, syntax: it.scratch.engine.syntax)
        let snapshot = try await it.instance.catalog.snapshot()
        let path = try #require(next.lastPath)
        next.open(try #require(TableSummaryTarget.find(path, in: snapshot)))
        await next.waitUntilIdle()
        #expect(next.book == it.sheet.book)
        #expect(next.formula(row: 0, column: 4) == "=#REF!*2")
        #expect(next.formula(row: 1, column: 0) == "=IF(C1>3,\"many #REF!\",#REF!)&A1")
        next.close()
        #expect(try Self.written(next).tables == saved.tables)
    }

    @Test func formulasOfAChangedTableAreLetGoOf() async throws {
        let it = try await SheetScratch(SheetScratch.sales, SheetScratch.typed, SheetScratch.typedTotal, Self.other)
        #expect(await it.enter("=B1*C1", "E1") == nil)
        try await it.open("other")
        _ = try await it.session.read("INSERT INTO sales VALUES ('kiwi', 1, 1, NULL, 0)", maxRows: 1)
        try await it.open("sales")
        #expect(it.sheet.formula(row: 0, column: 4) == "=B1*C1")
        try await it.open("other")
        _ = try await it.session.read("DELETE FROM sales WHERE item = 'apple'", maxRows: 1)
        try await it.open("sales")
        #expect(it.sheet.book.isEmpty)
        #expect(it.sheet.note?.text.contains("let go of") == true)
    }

    /// A database file: in memory no checkpoint closes the gaps of deleted rows. (On disk one does when rows were added too.)
    private func withGaps() async throws -> SheetScratch {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS n, i::INTEGER AS a, 0::DOUBLE AS b, 0::BIGINT AS c FROM range(1000) t(i)", "CHECKPOINT", inFile: true)
        #expect(await it.enter("=[@a]*2", "C1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 2), focus: GridCell(row: 999, column: 2))) == nil)
        #expect(await it.enter("=SUM(B9:B10)", "D10") == nil)
        #expect(await it.sheet.deleteRows(2...3) == nil)
        #expect(it.sheet.formula(row: 7, column: 3) == "=SUM(B7:B8)")
        return it
    }

    @Test func anEditGoesOnAfterRowsWereNumberedAnew() async throws {
        let it = try await withGaps()
        for row in 999..<1019 {
            #expect(await it.enter("7", "A\(row)") == nil)
            _ = try await it.session.read("CHECKPOINT", maxRows: 1)
            if try await it.table("SELECT max(rowid) + 1 = count(*) FROM sales") == [["true"]] { break }
        }
        #expect(try await it.table("SELECT min(rowid), max(rowid) + 1 = count(*) FROM sales") == [["0", "true"]], "the rows were not numbered anew, so this test shows nothing")
        #expect(await it.enter("100", "B8") == nil)
        #expect(it.sheet.note == nil)
        #expect(it.sheet.formula(row: 7, column: 3) == "=SUM(B7:B8)")
        #expect(it.sheet.formula(row: 998, column: 2) == "=[@a]*2")
        #expect(try await it.table("SELECT a, b, c FROM sales WHERE n = 9") == [["100", "200.0", "108"]])
        #expect(try await it.table("SELECT count(*) FROM sales WHERE a * 2 <> b") == [["0"]])
    }

    @Test func otherRowsInTheirPlaceAreTold() async throws {
        let it = try await withGaps()
        // (A checkpoint leaves the gaps while anything else is going on in the database: then once more.)
        for n in 0..<20 {
            for sql in ["DELETE FROM sales WHERE n = (SELECT min(n) FROM sales)", "INSERT INTO sales VALUES (\(5000 + n), 1, 2, 0)", "CHECKPOINT"] { _ = try await it.session.read(sql, maxRows: 1) }
            if try await it.table("SELECT max(rowid) FROM sales") == [["997"]] { break }
        }
        #expect(try await it.table("SELECT min(rowid), max(rowid), count(*) FROM sales") == [["0", "997", "998"]], "the rows were not numbered anew, so this test shows nothing")
        it.sheet.refresh()
        await it.sheet.waitUntilIdle()
        #expect(it.sheet.formula(row: 7, column: 3) == nil)
        #expect(it.sheet.formula(row: 7, column: 2) == "=[@a]*2")
        #expect(it.sheet.note?.text.contains("a formula was let go of") == true)
        #expect(it.sheet.undoLabel == nil)
        #expect(try await it.table("SELECT count(*) FROM sales WHERE a * 2 <> b") == [["0"]])
    }

    @Test func movedRowsKeepTheirPlacesWhenRowsAreNumberedAnew() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS n, 'k' || i AS k, i::INTEGER AS a, 0::DOUBLE AS b FROM range(1000) t(i)", "CREATE UNIQUE INDEX one ON sales(k)", "CHECKPOINT", inFile: true)
        #expect(await it.enter("=C3*2", "D3") == nil)
        for n in 0..<20 {
            #expect(await it.enter(n % 2 == 0 ? "first" : "second", "B1") == nil)
            _ = try await it.session.read("CHECKPOINT", maxRows: 1)
            if n % 2 == 0, try await it.table("SELECT max(rowid) FROM sales") == [["999"]] { break }
        }
        #expect(try await it.table("SELECT min(rowid), max(rowid), count(*) FROM sales") == [["0", "999", "1000"]], "the rows were not numbered anew, so this test shows nothing")
        #expect(await it.enter("50", "C3") == nil)
        #expect(await it.shown(1).prefix(3) == ["first", "k1", "k2"])
        #expect(try await it.table("SELECT a, b FROM sales WHERE n = 2") == [["50", "100.0"]])
    }

    @Test func rowsThatMovedKeepOnlyWhatStillHolds() async throws {
        let it = try await SheetScratch("CREATE TABLE sales(k VARCHAR PRIMARY KEY, a INTEGER, b INTEGER, c INTEGER)", "INSERT INTO sales VALUES ('x', 1, 0, 0), ('y', 2, 0, 0), ('z', 3, 0, 0)", Self.other)
        #expect(await it.enter("=[@a]*2", "C1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 2), focus: GridCell(row: 2, column: 2))) == nil)
        #expect(await it.enter("=B1+B2", "D3") == nil)
        #expect(await it.enter("w", "A1") == nil)
        #expect(await it.shown(0) == ["w", "y", "z"])
        #expect(!it.sheet.isInTableOrder)
        try await it.open("other")
        try await it.open("sales")
        #expect(await it.shown(0) == ["y", "z", "w"])
        #expect(it.sheet.formula(row: 2, column: 2) == "=[@a]*2")
        #expect(it.sheet.formula(row: 2, column: 3) == nil)
        #expect(it.sheet.note?.text.hasPrefix("One formula was let go of") == true)
    }
}

/// The line under the last row can be selected, and is no row yet.
@MainActor
@Suite struct SheetNewLineTests {
    static let line = GridSelection(anchor: GridCell(row: 4, column: 0), focus: GridCell(row: 4, column: 4))
    static let cell = GridSelection(anchor: GridCell(row: 4, column: 1))
    static let beside = GridSelection(anchor: GridCell(row: 1, column: 5))

    @Test func commandsOnTheLineForANewRowChangeNothing() async throws {
        for isSorted in [false, true] {
            let it = try await SheetScratch.plain()
            if isSorted { await it.sheet.sort(by: SortKey(column: 1, ascending: false)) }
            let before = try await it.table()
            for selection in [Self.line, Self.cell, Self.beside] {
                #expect(await it.sheet.summary(of: selection) == nil)
                #expect(await it.sheet.clear(selection) == nil)
                #expect(await it.sheet.fillDown(selection) == nil)
                #expect(await it.sheet.fillRight(selection) == nil)
                #expect(await it.sheet.fill(from: selection, to: GridSelection(anchor: selection.anchor, focus: GridCell(row: 9, column: 4))) == nil)
                #expect(await it.sheet.enter("7", into: selection, row: 4, column: 1) == nil)
                if case .success = await it.sheet.copy(selection) { Issue.record("cells that are not there were copied") }
            }
            #expect(await it.sheet.deleteRows(4...4) == nil)
            #expect(await it.sheet.deleteRows(4...9) == nil)
            #expect(try await it.table() == before)
            #expect(it.sheet.undoLabel == nil)
        }
    }

    @Test func aSelectionThatReachesBelowTheLastRowIsTheRowsThatAreThere() async throws {
        let it = try await SheetScratch.plain()
        let reaching = GridSelection(anchor: GridCell(row: 2, column: 2), focus: GridCell(row: 4, column: 2))
        #expect(await it.sheet.summary(of: reaching) == "Sum 10   Average 10   Count 1")
        #expect(await it.sheet.clear(reaching) == nil)
        #expect(try await it.column("qty") == ["4", "2", nil, nil])
    }

    @Test func anEmptyTableTakesItsFirstRow() async throws {
        let it = try await SheetScratch("CREATE TABLE sales(item VARCHAR, price DOUBLE)")
        let line = GridSelection(anchor: GridCell(row: 0, column: 0), focus: GridCell(row: 0, column: 1))
        #expect(await it.sheet.summary(of: line) == nil)
        #expect(await it.sheet.clear(line) == nil)
        #expect(await it.sheet.insertRow() == nil)
        #expect(it.sheet.rowCount == 1)
        #expect(await it.enter("pear", "A2") == nil)
        #expect(try await it.table() == [[nil, nil], ["pear", nil]])
    }

    @Test func oneValueIsPastedIntoTheNewLine() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.sheet.paste(SheetClip(text: "kiwi"), into: Self.line) == nil)
        #expect(try await it.column("item") == ["apple", "pear", "Plum", "fig", "kiwi"])
    }
}

/// Formulas in and about a column with a key: DuckDB writes such a row anew.
@MainActor
@Suite struct SheetKeyedFormulaTests {
    /// One cell whose result does not fit does not take the results of the others with it.
    @Test func everyCellOfAFilledFormulaIsOnItsOwn() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i AS n, i::VARCHAR AS a, NULL::VARCHAR AS b, NULL::INTEGER AS c, NULL::INTEGER AS d FROM range(1, 5) t(i)")
        let all = GridSelection(anchor: GridCell(row: 0, column: 3), focus: GridCell(row: 3, column: 3))
        #expect(await it.enter("=B1&C1", "D1") == nil)
        #expect(await it.sheet.fillDown(all) == nil)
        #expect(await it.enter("=D1+1", "E1") == nil)
        #expect(await it.sheet.fillDown(GridSelection(anchor: GridCell(row: 0, column: 4), focus: GridCell(row: 3, column: 4))) == nil)
        #expect(try await it.column("c") == ["1", "2", "3", "4"])
        // Nothing with nothing is an empty cell, in a column of numbers too.
        #expect(await it.enter("", "B2") == nil)
        #expect(try await it.column("c") == ["1", nil, "3", "4"])
        #expect(it.sheet.formulaError(row: 1, column: 3) == nil)
        #expect(await it.enter("pear", "B3") == nil)
        #expect(await it.shown(3) == ["1", nil, nil, "4"])
        #expect(it.sheet.formulaError(row: 2, column: 3)?.contains("pear") == true)
        #expect(it.sheet.formulaError(row: 0, column: 3) == nil)
        #expect(await it.sheet.recalculate() == nil)
        #expect(await it.shown(3) == ["1", nil, nil, "4"])
        #expect(await it.shown(4) == ["2", nil, nil, "5"])
        #expect(it.sheet.formulaError(row: 2, column: 3)?.contains("pear") == true)
        #expect(await it.enter("30", "B3") == nil)
        #expect(await it.sheet.recalculate() == nil)
        #expect(await it.shown(4) == ["2", nil, "31", "5"])
        #expect(it.sheet.book.regions.allSatisfy { $0.error == nil })
    }

    @Test func aResultThatMovesItsRowIsReadByTheOthers() async throws {
        let it = try await SheetScratch("CREATE TABLE sales AS SELECT i + 100 AS id, NULL::VARCHAR AS item, i::DOUBLE AS price, 0::INTEGER AS quantity FROM range(4) t(i)", "CREATE UNIQUE INDEX one ON sales(id)")
        #expect(await it.enter("=SUM(C:C)", "A2") == nil)
        #expect(await it.enter("=A2&B2", "D2") == nil)
        let wanted: [[String?]] = [["100", nil, "0.0", "0"], ["6", nil, "1.0", "6"], ["102", nil, "2.0", "0"], ["103", nil, "3.0", "0"]]
        #expect(try await it.table("SELECT * FROM sales ORDER BY price") == wanted)
        #expect(await it.sheet.recalculate() == nil)
        #expect(try await it.table("SELECT * FROM sales ORDER BY price") == wanted)
        #expect(await it.enter("10", "C1") == nil)
        #expect(try await it.table("SELECT id, quantity FROM sales WHERE price = 1") == [["16", "16"]])
        #expect(await it.sheet.recalculate() == nil)
        #expect(try await it.table("SELECT id, quantity FROM sales WHERE price = 1") == [["16", "16"]])
    }
}

/// What is asked for while something else is still being written is about the places there were then.
@MainActor
@Suite struct SheetOrderTests {
    @Test func whatWasTypedDoesNotLandInARowThatMovedThere() async throws {
        let it = try await SheetScratch.plain()
        let deleting = Task { await it.sheet.deleteRows(0...0) }
        await Task.yield()
        let typing = Task { await it.enter("99", "B3") }
        #expect(await deleting.value == nil)
        #expect(await typing.value == SheetModel.hasMoved.message)
        #expect(try await it.column("price") == ["3.0", "1.5", "8.0"])
        #expect(await it.enter("99", "B3") == nil)
        #expect(try await it.column("price") == ["3.0", "1.5", "99.0"])
    }

    @Test func aColumnThatIsGoneIsNotWrittenTo() async throws {
        let it = try await SheetScratch.plain()
        #expect(await it.enter("7", "F1") == nil)
        #expect(it.sheet.columns.count == 6)
        let undoing = Task { await it.sheet.undo() }
        await Task.yield()
        let typing = Task { await it.sheet.enter("8", row: 1, column: 6)?.message }
        #expect(await undoing.value == nil)
        #expect(await typing.value == SheetModel.hasMoved.message)
        #expect(it.sheet.columns.count == 5)
    }

    @Test func whatIsAddedAtTheEndMovesNothing() async throws {
        let it = try await SheetScratch.plain()
        let adding = Task { await it.sheet.insertRow() }
        await Task.yield()
        let typing = Task { await it.enter("99", "B3") }
        #expect(await adding.value == nil)
        #expect(await typing.value == nil)
        #expect(try await it.column("price") == ["2.5", "3.0", "99.0", "8.0", nil])
    }
}

/// An edit is written as a whole or not at all, whatever it consists of: when it is refused the table, the formulas and
/// what Undo would do are as they were.
@MainActor
@Suite struct SheetWholeEditTests {
    /// Does something that has to be refused, and looks whether anything of it is left.
    private func refused(_ it: SheetScratch, _ order: String = "ALL", _ edit: () async -> FormulaError?, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        func state() async throws -> String {
            let table = try await it.table("SELECT * FROM sales ORDER BY \(order)"), columns = it.sheet.columns.map(\.name)
            let formulas = (0..<it.sheet.rowCount).flatMap { row in columns.indices.compactMap { it.sheet.formula(row: row, column: $0) } }
            return "\(table) \(columns) \(formulas) \(it.sheet.rowCount) \(it.sheet.undoLabel ?? "-") \(it.sheet.redoLabel ?? "-")"
        }
        let before = try await state()
        #expect(await edit() != nil, "it was not refused", sourceLocation: sourceLocation)
        #expect(try await state() == before, sourceLocation: sourceLocation)
        // The sheet and the table still agree about which row is which.
        for column in it.sheet.columns.indices {
            let name = SQLText.quoted(it.sheet.columns[column].name, syntax: nil)
            let shown = await it.shown(column)
            #expect(shown.map { $0 ?? "" }.sorted() == (try await it.table("SELECT \(name) FROM sales")).map { $0[0] ?? "" }.sorted(), sourceLocation: sourceLocation)
        }
    }
    private func rows(_ first: Int, _ last: Int, _ column: Int, to right: Int? = nil) -> GridSelection {
        GridSelection(anchor: GridCell(row: first, column: column), focus: GridCell(row: last, column: right ?? column))
    }
    private static let keyed = ["CREATE TABLE sales(n INTEGER, k INTEGER UNIQUE, twice INTEGER)", "INSERT INTO sales VALUES (1, 10, 0), (2, 20, 0), (3, 30, 0), (4, 40, 0)"]

    @Test func aFormulaThatMakesADuplicateHalfway() async throws {
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        #expect(await it.sheet.enter("=B1*2", into: rows(0, 3, 2), row: 0, column: 2) == nil)
        try await refused(it) { await it.sheet.enter("=IF(A1<3, A1, 2)", into: rows(0, 3, 1), row: 0, column: 1) }
        // What can be kept is, and one Undo takes all of it back.
        #expect(await it.sheet.enter("=A1+100", into: rows(0, 3, 1), row: 0, column: 1) == nil)
        #expect(try await it.table("SELECT * FROM sales ORDER BY n") == [["1", "101", "202"], ["2", "102", "204"], ["3", "103", "206"], ["4", "104", "208"]])
        #expect(await it.shown(1) == ["101", "102", "103", "104"])
        #expect(await it.sheet.undo() == nil)
        #expect(try await it.table("SELECT * FROM sales ORDER BY n") == [["1", "10", "20"], ["2", "20", "40"], ["3", "30", "60"], ["4", "40", "80"]])
        #expect(await it.shown(1) == ["10", "20", "30", "40"])
    }

    @Test func aFormulaThatFollowsWithADuplicate() async throws {
        // Typing into A makes the key of a row the key of another one: what was typed stays, and the formula says why it has no result.
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        #expect(await it.sheet.enter("=A1*10", into: rows(0, 3, 1), row: 0, column: 1) == nil)
        #expect(await it.enter("3", "A1") == nil)
        #expect(try await it.table("SELECT n, k FROM sales ORDER BY n, k NULLS FIRST").map { $0[0] } == ["2", "3", "3", "4"])
        let shown = await it.shown(0)
        #expect(shown == ["3", "2", "3", "4"])
        let undone = await it.sheet.undo()?.message
        #expect(undone == nil)
        #expect(try await it.table("SELECT n, k FROM sales ORDER BY n") == [["1", "10"], ["2", "20"], ["3", "30"], ["4", "40"]])
    }

    @Test func keysThatAreOnlyTakenOnTheWay() async throws {
        // In the end all of them are different; while one row is written after the other they are not.
        let it = try await SheetScratch(Self.keyed[0], "INSERT INTO sales VALUES (1, 1, 0), (2, 2, 0), (3, 3, 0), (4, 4, 0)")
        #expect(await it.sheet.enter("=A1+1", into: rows(0, 3, 1), row: 0, column: 1) == nil)
        #expect(await it.shown(1) == ["2", "3", "4", "5"])
        #expect(await it.enter("7", "A1") == nil)
        #expect(await it.sheet.paste(SheetClip(text: "2\n1"), into: rows(0, 1, 0)) == nil)
        #expect(await it.shown(1) == ["3", "2", "4", "5"])
        #expect(it.sheet.formulaError(row: 0, column: 1) == nil)
        for _ in 0..<3 { #expect(await it.sheet.undo() == nil) }
        #expect(await it.shown(1) == ["1", "2", "3", "4"])
        // Values that change places.
        #expect(await it.sheet.paste(SheetClip(text: "4\n3\n2\n1"), into: rows(0, 3, 1)) == nil)
        #expect(try await it.table("SELECT n, k FROM sales ORDER BY n") == [["1", "4"], ["2", "3"], ["3", "2"], ["4", "1"]])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(1) == ["1", "2", "3", "4"])
        // A row comes back whose key a formula has now, until it is calculated with that row.
        #expect(await it.enter("=SUM(A$1:A3)", "B4") == nil)
        #expect(await it.shown(1) == ["1", "2", "3", "6"])
        #expect(await it.enter("4", "B2") == nil)
        #expect(await it.sheet.deleteRows(1...1) == nil)
        #expect(await it.shown(1) == ["1", "3", "4"])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(1) == ["1", "4", "3", "6"])
        #expect(await it.shown(0) == ["1", "2", "3", "4"])
    }

    @Test func valuesSomeOfWhichAreThereAlready() async throws {
        // (DuckDB leaves a row where it is when it gets the value it has: the others are followed all the same.)
        let it = try await SheetScratch("CREATE TABLE sales(n INTEGER, tags VARCHAR[], total INTEGER)", "INSERT INTO sales VALUES (1, ['a'], 0), (2, ['b'], 0), (3, ['c'], 0)")
        #expect(await it.sheet.enter("=A1*2", into: rows(0, 2, 2), row: 0, column: 2) == nil)
        #expect(await it.sheet.enter("[b]", into: rows(0, 2, 1), row: 0, column: 1) == nil)
        #expect(await it.shown(0) == ["1", "2", "3"])
        #expect(await it.shown(1) == ["[b]", "[b]", "[b]"])
        #expect(it.sheet.formula(row: 2, column: 2) == "=A3*2")
        #expect(await it.enter("7", "A3") == nil)
        #expect(try await it.table("SELECT * FROM sales ORDER BY n") == [["1", "[b]", "2"], ["2", "[b]", "4"], ["7", "[b]", "14"]])
    }

    @Test func pastingOverTheEndWithADuplicateInside() async throws {
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        try await refused(it) { await it.sheet.paste(SheetClip(text: "10\n50\n60"), into: rows(3, 3, 1)) }
        #expect(await it.sheet.paste(SheetClip(text: "45\n50\n60"), into: rows(3, 3, 1)) == nil)
        #expect(await it.shown(1) == ["10", "20", "30", "45", "50", "60"])
        #expect(await it.sheet.undo() == nil)
        #expect(await it.shown(1) == ["10", "20", "30", "40"])
    }

    @Test func deletingARowAFormulaCannotDoWithout() async throws {
        let it = try await SheetScratch("CREATE TABLE sales(n INTEGER, k INTEGER NOT NULL)", "INSERT INTO sales VALUES (1, 1), (2, 2), (3, 3)")
        #expect(await it.enter("=A3*2", "B1") == nil)
        try await refused(it) { await it.sheet.deleteRows(2...2) }
        #expect(await it.sheet.deleteRows(1...1) == nil)
        #expect(it.sheet.formula(row: 0, column: 1) == "=A2*2")
    }

    @Test func aFormulaForTheNewLineThatIsRefused() async throws {
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        try await refused(it) { await it.sheet.enter("=10+0", row: 4, column: 1) }
        #expect(await it.sheet.enter("=45+0", row: 4, column: 1) == nil)
        #expect(await it.shown(1) == ["10", "20", "30", "40", "45"])
    }

    @Test func aNewColumnWhoseFormulaIsRefused() async throws {
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        try await refused(it) { await it.sheet.addColumn(named: "small", type: "TINYINT", formula: "=B1*1000") }
        #expect(await it.sheet.addColumn(named: "large", type: "INTEGER", formula: "=B1*1000") == nil)
        #expect(await it.shown(3) == ["10000", "20000", "30000", "40000"])
    }

    @Test func whatWasTypedIsWrittenBeforeAnotherTableIsOpened() async throws {
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1], "CREATE TABLE others AS SELECT i AS a, i AS b, i AS c FROM range(4) t(i)")
        let snapshot = try await it.instance.catalog.snapshot()
        let others = try #require(TableSummaryTarget.find([snapshot.databases[0].name, "main", "others"], in: snapshot))
        // As in the window: the edit is asked for, and the other table is clicked before its turn has come, or in the middle of it.
        for (value, turns) in [("91", 0), ("92", 1), ("93", 2), ("94", 5), ("95", 20)] {
            try await it.open("sales")
            let layout = it.sheet.layout
            let edit = Task { layout == it.sheet.layout ? await it.sheet.enter(value, row: 0, column: 2) : SheetModel.hasMoved }
            for _ in 0..<turns { await Task.yield() }
            it.sheet.open(others)
            let error = await edit.value
            await it.sheet.waitUntilIdle()
            #expect(it.sheet.target?.name == "others")
            let written = try await it.table("SELECT twice FROM sales WHERE n = 1")[0][0]
            #expect(error == nil && written == value || error != nil && written != value, "\(turns) turns: \(error?.message ?? "no error"), the table has \(written ?? "NULL")")
            #expect(turns == 0 || error == nil, "after \(turns) turns it was refused: \(error?.message ?? "")")
            #expect(try await it.table("SELECT * FROM others ORDER BY a") == (0..<4).map { i in [String?](repeating: String(i), count: 3) })
        }
    }

    @Test func undoingRowsAFormulaRefuses() async throws {
        // While the rows were away another program took the key of one.
        let it = try await SheetScratch(Self.keyed[0], Self.keyed[1])
        #expect(await it.sheet.deleteRows(1...2) == nil)
        _ = try await it.session.read("UPDATE sales SET k = 30 WHERE n = 4", maxRows: 1)
        _ = await it.shown(1)
        let before = try await it.table("SELECT * FROM sales ORDER BY n")
        _ = await it.sheet.undo()
        let after = try await it.table("SELECT * FROM sales ORDER BY n")
        #expect(after == before || after.count == 4)
        #expect(await it.shown(1).count == after.count)
    }

    /// Edits nobody would choose in a table that refuses much. What is refused leaves nothing behind; what is not is in
    /// the table as the sheet shows it, Undo and Redo give exactly what was there, and calculating everything again or
    /// opening the table again changes nothing. (`DUX_SHEET_SEEDS=1-200` for more.)
    @Test(arguments: SheetWholeEditTests.seeds) func atRandom(seed: UInt64) async throws {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random(_ count: Int) -> Int {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Int(state % UInt64(max(1, count)))
        }
        func one<T>(_ list: [T]) -> T { list[random(list.count)] }
        let it = try await SheetScratch(
            "CREATE TABLE sales(n INTEGER, k INTEGER UNIQUE, few INTEGER CHECK (few < 60), must INTEGER NOT NULL DEFAULT 1, tags VARCHAR[], total DOUBLE)",
            "INSERT INTO sales SELECT i, i * 10, i, i, ['t' || i], 0 FROM range(\(one([1, 4, 9, 14]))) t(i)", SheetKeepingTests.other, inFile: seed % 2 == 0)
        let sheet = it.sheet
        struct Look: Equatable {
            var grid: [[String]], places: Set<GridCell>, formulas: [String], errors: [String], undo: String, redo: String, names: [String]
            var cells: [String] { grid.map { $0.joined(separator: "|") } }
            var bare: [String] { cells.sorted() }
            /// The same values and formulas. (When a rule of the table refuses one result, all of the formula's cells are
            /// empty until it is calculated without that; so while there are errors only the values are compared.)
            func holds(_ other: Look) -> Bool {
                guard formulas == other.formulas, grid.count == other.grid.count else { return false }
                if errors.isEmpty, other.errors.isEmpty { return grid == other.grid }
                func values(_ look: Look) -> [[String]] { look.grid.enumerated().map { row, cells in cells.enumerated().map { places.contains(GridCell(row: row, column: $0.offset)) ? "" : $0.element } } }
                return values(self) == values(other)
            }
            /// What is only here, and what is only there.
            func difference(_ other: Look) -> String {
                func only(_ one: [String], _ two: [String]) -> [String] { one.indices.filter { !two.indices.contains($0) || two[$0] != one[$0] }.map { "\($0): \(one[$0])" } }
                return "is \(only(cells, other.cells) + only(formulas, other.formulas)), was \(only(other.cells, cells) + only(other.formulas, formulas)), errors are \(errors), were \(other.errors)"
            }
        }
        /// What the sheet shows, row by row in the sheet's own order.
        func look() async throws -> Look {
            sheet.show(rows: 0..<max(1, sheet.rowCount))
            await sheet.waitUntilIdle()
            var rows: [(Int, [String])] = [], places = Set<GridCell>(), formulas: [String] = [], errors: [String] = []
            for row in 0..<sheet.rowCount {
                guard let own = sheet.sheetRow(row) else { throw FormulaError("Row \(row) of \(sheet.rowCount) has no place.") }
                rows.append((own, sheet.columns.indices.map { column in
                    switch sheet.cell(row: row, column: column) { case .text(let text, _): return text; case .empty: return "NULL"; case .loading: return "?" }
                }))
                for column in sheet.columns.indices { if let formula = sheet.formula(row: row, column: column) { formulas.append("\(own),\(column) \(formula)"); places.insert(GridCell(row: own, column: column)) } }
                for column in sheet.columns.indices { if let error = sheet.formulaError(row: row, column: column) { errors.append("\(own),\(column) \(error)") } }
            }
            return Look(grid: rows.sorted { $0.0 < $1.0 }.map(\.1), places: places, formulas: formulas.sorted(), errors: errors.sorted(), undo: sheet.undoLabel ?? "", redo: sheet.redoLabel ?? "", names: sheet.columns.map(\.name))
        }
        func table() async throws -> [String] { try await it.table("SELECT * FROM sales").map { $0.map { $0 ?? "NULL" }.joined(separator: "|") }.sorted() }
        func cell(_ extra: Int = 0) -> GridCell { GridCell(row: random(sheet.rowCount + extra), column: random(sheet.columns.count)) }
        func area() -> GridSelection {
            let from = cell()
            return GridSelection(anchor: from, focus: GridCell(row: min(max(0, sheet.rowCount - 1), from.row + random(5)), column: min(sheet.columns.count - 1, from.column + one([0, 0, 0, 1, 2]))))
        }
        let texts = ["7", "20", "55", "61", "", "", "2.5", "[a, b]", "pear", "=A1*2", "=A1+100", "=C1", "=B2", "=A2+1", "=SUM(A:A)", "=SUM(A$1:A1)", "=IF(A1>3,A1,20)", "=IF(A1>3,A1,70)", "=B1/0", "=F1", "=D1*30",
                     "=A4", "=A5+A1", "=SUM(A3:A6)", "=AVERAGE(A1:A3)", "=SUM(C2:C$5)", "=SUM(D$2:D4)", "=COUNTIF(C:C,A1)", "=SUMIF(A:A,C1,D:D)", "=RANK(A1,A:A)", "=MATCH(A1,C:C,0)", "=ROW()*10"]
        var steps: [String] = [], refusals = 0
        for step in 0..<60 {
            let before = try await look(), stepsBefore = sheet.undoSteps.count
            var said = "", error: FormulaError?
            switch random(20) {
            case 0...4: let at = cell(1), text = one(texts); said = "\(text) into \(at)"; error = await sheet.enter(text, row: at.row, column: at.column)
            case 5...7: let to = area(), text = one(texts); said = "\(text) into all of \(to)"; error = await sheet.enter(text, into: to, row: to.anchor.row, column: to.anchor.column)
            case 8: let to = area(); said = "clear \(to)"; error = await sheet.clear(to)
            case 9: let to = area(); said = "fill down \(to)"; error = await sheet.fillDown(to)
            case 10: let to = area(); said = "fill right \(to)"; error = await sheet.fillRight(to)
            case 11: let from = area(), last = min(max(0, sheet.rowCount - 1), from.rows.upperBound + random(5)); said = "fill \(from) to \(last)"
                error = await sheet.fill(from: from, to: GridSelection(anchor: GridCell(row: from.rows.lowerBound, column: from.columns.lowerBound), focus: GridCell(row: last, column: from.columns.upperBound)))
            case 12, 13: let at = cell(1), text = (0...random(4)).map { _ in String(random(12) * 10) }.joined(separator: "\n"); said = "paste \(text.debugDescription) at \(at)"
                error = await sheet.paste(SheetClip(text: text), into: GridSelection(anchor: at))
            case 14: let from = area(), at = cell(1); said = "copy \(from) to \(at)"
                if case .success(let clip) = await sheet.copy(from) { error = await sheet.paste(clip, into: GridSelection(anchor: at)) }
            case 15: guard sheet.rowCount > 2 else { continue }; let first = random(sheet.rowCount), last = min(sheet.rowCount - 1, first + random(3)); said = "delete \(first)...\(last)"; error = await sheet.deleteRows(first...last)
            case 16: said = "a new row"; error = await sheet.insertRow()
            case 17: guard sheet.columns.count < 9 else { continue }; let text = one(["=B1", "=A1*100", "=K1"]), type = one(["TINYINT", "BIGINT"]); said = "a new column \(type) \(text)"
                error = await sheet.addColumn(named: "more\(step)", type: type, formula: text)
            case 18: let key = random(2) == 0 ? nil : SortKey(column: random(sheet.columns.count), ascending: random(2) == 0); said = "sort by \(String(describing: key))"; await sheet.sort(by: key)
            default: said = one(["undo", "undo", "redo", "checkpoint", "open again"])
                if said == "undo" { error = await sheet.undo() } else if said == "redo" { error = await sheet.redo() } else if said == "open again" {
                    let inOrder = sheet.isInTableOrder
                    try await it.open("other")
                    try await it.open("sales")
                    let again = try await look()
                    // (In another order than the table's a formula that looks at other rows is let go of.)
                    try #require(!inOrder || again.holds(before) && again.errors == before.errors, "Opened again: \(again.difference(before)); seed \(seed), step \(step): \(steps.suffix(6).joined(separator: " → "))")
                } else {
                    // (As the window does after a statement of the editor's. With other rowids there is nothing to undo.)
                    _ = try? await it.session.read("CHECKPOINT", maxRows: 1)
                    sheet.refresh()
                }
            }
            steps.append(said + (error.map { " — refused: \($0.message)" } ?? ""))
            let after = try await look(), story = Comment(rawValue: "seed \(seed), step \(step): " + steps.suffix(6).joined(separator: " → "))
            // (`DUX_SHEET_TRACE=1`: what each step did, to find out why a seed fails.)
            if ProcessInfo.processInfo.environment["DUX_SHEET_TRACE"] != nil { print("TRACE \(step) \(steps.last ?? "")\n   \(after.cells)\n   \(after.formulas) \(after.errors) \(sheet.statements.suffix(4).map(\.sql))") }
            try #require(try await table() == after.bare, story)
            if error != nil {
                refusals += 1
                try #require(after == before, story)
                continue
            }
            if !after.formulas.isEmpty, after.errors.isEmpty, random(4) == 0 {
                let refusal = await sheet.recalculate()?.message
                try #require(refusal == nil, "\(refusal ?? ""): \(story)")
                let again = try await look()
                try #require(again.holds(after), "Calculated again: \(again.difference(after)); \(story)")
            }
            guard after.undo != "", after.redo == "", random(3) == 0, after != before else { continue }
            let backwards = sheet.undoSteps.count - stepsBefore
            for _ in 0..<backwards {
                let refusal = await sheet.undo()?.message
                try #require(refusal == nil, "\(refusal ?? ""): \(story)")
            }
            let back = try await look()
            try #require(back.holds(before), "Undo: \(back.difference(before)); \(story)")
            for _ in 0..<backwards {
                let refusal = await sheet.redo()?.message
                try #require(refusal == nil, "\(refusal ?? ""): \(story)")
            }
            let again = try await look()
            try #require(again.holds(after), "Redo: \(again.difference(after)); \(story)")
        }
        #expect(sheet.state == .ready)
        if ProcessInfo.processInfo.environment["DUX_SHEET_SEEDS"] != nil { print("RANDOM edits \(steps.count) refused \(refusals)") }
    }
    nonisolated static let seeds: [UInt64] = {
        let ends = (ProcessInfo.processInfo.environment["DUX_SHEET_SEEDS"] ?? "1-6").split(separator: "-").compactMap { UInt64($0) }
        return ends.count == 2 ? Array(ends[0]...max(ends[0], ends[1])) : [1, 2, 3, 4, 5, 6]
    }()
}
