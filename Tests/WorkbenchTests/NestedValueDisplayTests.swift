// Nested values as the grid and the inspector show them: from the typed values, in runs with
// roles; the outline with its folded levels and paths; the page cache and copying.
import Foundation
import Testing
import DuckDBEngine
import DuckDBEngineMock
@testable import Workbench

@Suite struct NestedValuesOnOneLine {
    static func number(_ value: Int) -> NestedValue { .scalar(text: String(value), kind: .number) }
    static func text(_ value: String) -> NestedValue { .scalar(text: value, kind: .string) }
    static func list(_ values: [NestedValue]) -> NestedValue { .list(values, count: values.count) }
    static func fields(_ pairs: [(String, NestedValue)]) -> NestedValue { .structure(pairs.map { NestedField(name: $0.0, value: $0.1) }) }
    let formatter = NestedFormatter.standard

    func line(_ value: NestedValue, _ budget: Int = 300, _ formatter: NestedFormatter = .standard) -> String { formatter.oneLine(value, budget: budget).plainText }

    @Test func bracketsAndBracesAreThereAtEveryLevelAndFieldNamesHaveNoQuotes() {
        let value = Self.fields([("name", Self.text("Mallard")), ("kg", .scalar(text: "1.2", kind: .number)), ("tags", Self.list([Self.text("a"), Self.text("b")])),
                                 ("inner", Self.fields([("x", Self.number(1)), ("none", .null)])), ("empty", Self.list([]))])
        #expect(line(value) == "{name: Mallard, kg: 1.2, tags: [a, b], inner: {x: 1, none: NULL}, empty: []}")
        #expect(line(Self.list([Self.list([Self.number(1), Self.number(2)]), Self.list([])])) == "[[1, 2], []]")
        // Each piece has its role: names quieter, punctuation dimmed, NULL as a NULL cell.
        let runs = formatter.oneLine(Self.fields([("a", Self.number(1)), ("b", .null)]))
        #expect(runs == [NestedRun("{", .punctuation), NestedRun("a", .fieldName), NestedRun(": ", .punctuation), NestedRun("1", .value), NestedRun(", ", .punctuation),
                         NestedRun("b", .fieldName), NestedRun(": ", .punctuation), NestedRun("NULL", .null), NestedRun("}", .punctuation)])
        // A map is written as DuckDB writes it, its keys in their own role; a union names its member.
        let map = NestedValue.map([NestedEntry(key: Self.text("k1"), value: Self.list([Self.number(1)])), NestedEntry(key: Self.text("k2"), value: .null)], count: 2)
        #expect(line(map) == "{k1=[1], k2=NULL}")
        #expect(formatter.oneLine(map).filter { $0.role == .mapKey }.map(\.text) == ["k1", "k2"])
        #expect(line(.union(tag: "num", value: Self.number(2))) == "num: 2")
    }

    @Test func textKeepsItsQuotesOnlyWhereItCouldBeTakenForSomethingElse() {
        let texts = ["plain", "two words", "hello, world", "", " padded", "12", "-1.5e3", "true", "NULL", "it's", "a=b", "[x]", "key: value", "2026-11-16", "https://duckdb.org/a?b", "line\nbreak"]
        #expect(line(Self.list(texts.map(Self.text)))
                == "[plain, two words, 'hello, world', '', ' padded', '12', '-1.5e3', 'true', 'NULL', 'it''s', 'a=b', '[x]', 'key: value', 2026-11-16, https://duckdb.org/a?b, 'line⏎break']")
        // A number that is a number, a date and a boolean are never quoted.
        #expect(line(Self.list([Self.number(12), .scalar(text: "2026-11-16 10:00:00", kind: .temporal), .scalar(text: "true", kind: .boolean)])) == "[12, 2026-11-16 10:00:00, true]")
        // The switches of the one formatter: no enclosures, quotes always or never.
        let value = Self.fields([("a", Self.list([Self.text("x"), Self.text("1")]))])
        #expect(line(value, 300, NestedFormatter(showsBrackets: false, showsBraces: false)) == "a: x, '1'")
        #expect(line(value, 300, NestedFormatter(stringQuotes: .always)) == "{a: ['x', '1']}")
        #expect(line(value, 300, NestedFormatter(showsBrackets: false, stringQuotes: .never)) == "{a: x, 1}")
    }

    @Test func aValueThatDoesNotFitEndsAtAnElementWithACountAndItsClosingBracket() {
        let numbers = Self.list((0..<300).map(Self.number))
        let cut = line(numbers, 40)
        #expect(cut == "[0, 1, 2, 3, 4, 5, 6, 7, 8, 9, … +290]" && cut.count <= 40)
        for budget in [12, 25, 60, 133] {
            let text = line(numbers, budget)
            let more = try? #require(Int(text.components(separatedBy: "… +").last?.dropLast() ?? ""))
            let shown = text.dropFirst().components(separatedBy: ", ").count - 1
            #expect(text.count <= budget + 2 && text.hasSuffix("]") && shown + (more ?? 0) == 300, "\(budget): \(text)")
        }
        // No room is kept for a count that is not needed.
        #expect(line(Self.list([10, 11, 12].map(Self.number)), 12) == "[10, 11, 12]" && line(Self.list([10, 11, 12, 13].map(Self.number)), 12) == "[10, … +3]")
        // What the page itself carries cut (200 of 5,000 elements) counts all that is not shown.
        #expect(line(.list([Self.number(0), Self.number(1)], count: 5_000)) == "[0, 1, … +4,998]")
        // Inside: the inner list is cut and closed, then the outer one.
        let lists = Self.list((0..<50).map { _ in Self.list((0..<50).map(Self.number)) })
        #expect(line(lists, 36) == "[[0, 1, 2, 3, 4, 5, … +44], … +49]")
        // A struct says that there is more; a long text is cut inside, as a cell's text is.
        let wide = Self.fields((0..<40).map { ("field\($0)", Self.number($0)) })
        #expect(line(wide, 44) == "{field0: 0, field1: 1, field2: 2, …}")
        #expect(line(Self.list([Self.text(String(repeating: "x", count: 5_000))]), 20) == "[xxxxxxxxxxxxxxxxx…]")
        #expect(line(.map((0..<9).map { NestedEntry(key: Self.text("k\($0)"), value: Self.number($0)) }, count: 9), 24) == "{k0=0, k1=1, k2=2, … +6}")
        #expect(line(.truncated) == "…" && line(.null) == "NULL")
        // Costs what is written: a list of a million elements, a leaf of 64 MB.
        let large = Self.list((0..<1_000_000).map(Self.number)), huge = Self.list([Self.text(String(repeating: "0123456789abcdef", count: 4 << 20))])
        let began = Date()
        for _ in 0..<1_000 { #expect(line(large, 60).count <= 62 && line(huge, 60).count <= 62) }
        #expect(Date().timeIntervalSince(began) < TestTiming.bound(1))
    }
}

@Suite struct TheInspectorsOutline {
    typealias V = NestedValuesOnOneLine

    @Test func levelsWithOneChildAreFoldedAndEveryRowHasItsPath() {
        // {outer: {inner: {x: 1, y: [1, 2]}}, s: text, "two words": [{a: 1}]}
        let value = V.fields([("outer", V.fields([("inner", V.fields([("x", V.number(1)), ("y", V.list([V.number(1), V.number(2)]))]))])), ("s", V.text("it's")),
                              ("two words", V.list([V.fields([("a", V.number(1)), ("b", .null)])]))])
        let rows = NestedOutline.rows(column: "nested", value: value)
        #expect(rows.map(\.label.plainText) == ["outer.inner", "s", "two words[1]"])
        #expect(rows.map(\.path) == ["nested.\"outer\".\"inner\"", "nested.s", "nested.\"two words\"[1]"].map { $0.replacingOccurrences(of: "\"outer\".\"inner\"", with: "\"outer\".\"inner\"") })
        #expect(rows[0].children.map(\.label.plainText) == ["x", "y"] && rows[0].children[1].children.map(\.path) == ["nested.\"outer\".\"inner\".y[1]", "nested.\"outer\".\"inner\".y[2]"])
        #expect(rows[2].children.map(\.label.plainText) == ["a", "b"] && !rows[1].isContainer && rows[1].children.isEmpty)
        // Copying: a leaf's own text, a nested value in SQL.
        #expect(rows[1].copyText == "it's" && rows[2].copyText == "{'a': 1, 'b': NULL}" && rows[0].copyText == "{'x': 1, 'y': [1, 2]}")
        #expect(NestedOutline.rowCount(rows, limit: 100) == 9 && NestedOutline.rowCount(rows, limit: 4) == 5)
    }

    @Test func jsonBranchesPreserveTheirOrderIndexesAndSourceText() throws {
        let document = #" { "z": [{"a/b~'":1.234567890123456789e-123},null], "":{}, "escaped\u0022key":"x\\" } "#
        let rows = NestedOutline.rows(column: "My JSON", value: .scalar(text: document, kind: .json))
        try #require(rows.count == 3)
        #expect(rows.map(\.label.plainText) == ["z", "\"\"", "escaped\"key"])
        let array = try #require(rows.first)
        #expect(array.children.map(\.label.plainText) == ["0", "1"])
        #expect(array.copyText == #"[{"a/b~'":1.234567890123456789e-123},null]"#)
        let number = try #require(array.children.first?.children.first)
        #expect(number.copyText == "1.234567890123456789e-123")
        #expect(number.path == #"json_extract(json_extract(json_extract("My JSON", '/z'), '/0'), '/a~1b~0''')"#)
        #expect(array.children.last?.preview == [NestedRun("null", .null)])
        #expect(!rows[1].isContainer && rows[1].copyText == "{}")
        #expect(rows[2].copyText == #""x\\""#)
    }

    @Test func unicodeKeysAndValuesCanStartWithACombiningMark() throws {
        let mark = "\u{301}"
        let text = "{\"\(mark)é😀\":[\"\(mark)x\", \"🔎\"]}"
        let key = try #require(NestedOutline.rows(column: "j", value: .scalar(text: text, kind: .json)).first)
        #expect(key.label.plainText == "\(mark)é😀")
        #expect(key.children.map(\.copyText) == ["\"\(mark)x\"", "\"🔎\""])
    }

    @Test func variantInsideANativeArrayUsesDuckDBIndexesAndQuotedKeys() throws {
        let value = V.list([.scalar(text: #"{ "it's": [NaN, Infinity, -Infinity] }"#, kind: .variant)])
        let root = try #require(NestedOutline.rows(column: "val", value: value).first)
        let list = try #require(root.children.first)
        #expect(list.children.map(\.path) == ["val[1]['it''s'][1]", "val[1]['it''s'][2]", "val[1]['it''s'][3]"])
        #expect(list.children.map(\.copyText) == ["NaN", "Infinity", "-Infinity"])
    }

    @Test func emptyScalarCutAndWideJSONValuesHaveBoundedOutlines() {
        for text in ["{ }", "[ ]", "null", "false", #""[1,2]""#, "{\"a\":[1…"] {
            #expect(NestedOutline.rows(column: "j", value: .scalar(text: text, kind: .json)).isEmpty)
        }
        #expect(NestedOutline.rows(column: "s", value: V.text("[1]")).isEmpty)
        let rows = NestedOutline.rows(column: "j", value: .scalar(text: "[1, 2, 3, 4]", kind: .json), childLimit: 2)
        #expect(rows.map(\.label.plainText) == ["0", "1", "… more"] && rows.last?.isNote == true)
    }

    @Test func mapsUnionsAndLongListsHaveTheirRows() {
        let map = NestedValue.map([NestedEntry(key: V.text("k'1"), value: V.list([V.number(1)])), NestedEntry(key: V.number(2), value: .null)], count: 2)
        let rows = NestedOutline.rows(column: "Map Col", value: map)
        #expect(rows.map(\.label.plainText) == ["'k''1'", "2"] && rows.map(\.path) == ["\"Map Col\"['k''1']", "\"Map Col\"[2]"])
        #expect(rows[0].label.first?.role == .mapKey)
        let union = NestedOutline.rows(column: "u", value: .union(tag: "num", value: V.number(2)))
        #expect(union.map(\.path) == ["u.num"] && union[0].copyText == "2")
        // A list of 100,000: the first thousand rows and a note, built when asked for; what a
        // cell's bounds left out is counted too.
        let long = NestedOutline.rows(column: "l", value: V.list((0..<100_000).map(V.number)))
        #expect(long.count == 1_001 && long[999].path == "l[1000]" && long[1_000].isNote && long[1_000].label.plainText == "… 99,000 more")
        let cut = NestedOutline.rows(column: "l", value: .list([V.number(1)], count: 3))
        #expect(cut.map(\.label.plainText) == ["1", "… 2 more"])
    }
}

@Suite @MainActor struct NestedValuesInTheGrid {
    @Test func theTallestOpenCellSetsTheHeightOfItsResultRow() async throws {
        let engine = MockEngine()
        let instance = try await engine.open(.memory, options: InstanceOptions())
        let session = try instance.newSession()
        guard case .result(let result) = await session.run("SELECT * FROM events", onProgress: nil).status else {
            Issue.record("Expected a result")
            return
        }
        let grid = InlineNestedGrid(handle: result)
        let first = GridCell(row: 2, column: 0), beside = GridCell(row: 2, column: 1), later = GridCell(row: 5, column: 0)
        let value = NestedValuesOnOneLine.fields([("items", NestedValuesOnOneLine.list([.structure([NestedField(name: "id", value: .null)])]))])
        grid.toggleRoot(later, value: value, isPartial: false)
        grid.toggleRoot(first, value: value, isPartial: false)
        grid.toggleRoot(beside, value: .scalar(text: "[1, 2]", kind: .json), isPartial: false)
        #expect(grid.lines(first).map(\.label.plainText) == ["items"])
        #expect(grid.lines(beside).map(\.label.plainText) == ["0", "1"])
        grid.toggleChild(first, at: 0)
        grid.toggleChild(first, at: 1)
        #expect(grid.lines(first).map(\.depth) == [0, 1, 2])
        #expect(grid.lines(first).map(\.label.plainText) == ["items", "1", "id"])
        #expect(grid.lineCount(row: 2) == 3 && grid.extraLineCount == 4)
        #expect(grid.lineCount(row: 5) == 1 && grid.lineCount(row: 1_000_000) == 0)
        #expect(grid.header(first) == "{1 field}")
        #expect(grid.lines(first).first?.text.plainText == "items: [1 item]")
        grid.toggleChild(first, at: 0)
        #expect(grid.lineCount(row: 2) == 2)
        #expect(grid.lines(first).count == 1)
        grid.toggleRoot(beside, value: .null, isPartial: false)
        #expect(grid.lineCount(row: 2) == 1 && grid.extraLineCount == 2)
        await instance.close()
    }

    @Test func whatIsExpandedStaysWithItsRowInAnotherOrder() async throws {
        let engine = MockEngine()
        let instance = try await engine.open(.memory, options: InstanceOptions())
        let session = try instance.newSession()
        guard case .result(let result) = await session.run("SELECT * FROM events", onProgress: nil).status else {
            Issue.record("Expected a result")
            return
        }
        let grid = InlineNestedGrid(handle: result)
        let value = NestedValuesOnOneLine.fields([("a", .null), ("b", .null)])
        grid.toggleRoot(GridCell(row: 2, column: 0), value: value, isPartial: false)
        #expect(grid.lineCount(row: 2) == 2 && grid.extraLineCount == 2)
        // The rows the other way round, as far as their pages are there: row 2 of the result now lies at place 7.
        var known = [7: 2, 2: 7]
        grid.rowID = { known[$0] }
        grid.show(result)
        #expect(grid.isExpanded(GridCell(row: 7, column: 0)) && !grid.isExpanded(GridCell(row: 2, column: 0)))
        #expect(grid.lineCount(row: 7) == 2 && grid.lineCount(row: 2) == 0 && grid.lineCount(row: 3) == 0 && grid.extraLineCount == 2)
        #expect(grid.lines(GridCell(row: 7, column: 0)).map(\.label.plainText) == ["a", "b"])
        // A row whose page is not there cannot be expanded: it is not known which row it is.
        grid.toggleRoot(GridCell(row: 4, column: 0), value: value, isPartial: false)
        #expect(grid.extraLineCount == 2)
        known[4] = 5
        var changes: [GridCell?] = []
        grid.onChange = { changes.append($0) }
        grid.toggleRoot(GridCell(row: 7, column: 0), value: value, isPartial: false)
        #expect(grid.extraLineCount == 0 && changes == [GridCell(row: 7, column: 0)])
        await instance.close()
    }

    @Test func aLongValueShowsItsFirstMembersAndMoreWhenAsked() async throws {
        let engine = MockEngine()
        let instance = try await engine.open(.memory, options: InstanceOptions())
        guard case .result(let result) = await (try instance.newSession()).run("SELECT * FROM events", onProgress: nil).status else {
            Issue.record("Expected a result")
            return
        }
        let grid = InlineNestedGrid(handle: result)
        let cell = GridCell(row: 0, column: 0), beside = GridCell(row: 0, column: 1)
        grid.toggleRoot(cell, value: .list((0..<700).map(NestedValuesOnOneLine.number), count: 700), isPartial: false)
        var lines = grid.lines(cell)
        #expect(lines.count == InlineNestedGrid.firstItems + 1 && grid.header(cell) == "[700 items]")
        #expect(lines.last?.isMore == true && lines.last?.hasChildren == false && lines.last?.text.plainText == "… 650 more")
        grid.toggleChild(cell, at: InlineNestedGrid.firstItems)
        lines = grid.lines(cell)
        #expect(lines.count == InlineNestedGrid.firstItems + InlineNestedGrid.moreItems + 1 && grid.lineCount(row: 0) == lines.count)
        #expect(lines[50].text.plainText == "[51]  50" && lines.last?.text.plainText == "… 450 more")
        // A document: its members are counted as they are read; the last step leaves no line that offers more.
        grid.toggleRoot(beside, value: .scalar(text: "{\"a\": [" + (0..<60).map(String.init).joined(separator: ",") + "]}", kind: .json), isPartial: false)
        grid.toggleChild(beside, at: 0)
        #expect(grid.lines(beside).count == 52 && grid.lines(beside).last?.text.plainText == "… 10 more" && grid.lines(beside).last?.depth == 1)
        grid.toggleChild(beside, at: 51)
        #expect(grid.lines(beside).count == 61 && grid.lines(beside).last?.text.plainText == "[59]  59")
        // Collapsing the level takes the line that offers more with it.
        grid.toggleRoot(cell, value: .null, isPartial: false)
        grid.toggleRoot(beside, value: .null, isPartial: false)
        #expect(grid.extraLineCount == 0)
        await instance.close()
    }

    @Test func everyLevelIsExpandedAtOnceWhenAsked() async throws {
        let engine = MockEngine()
        let instance = try await engine.open(.memory, options: InstanceOptions())
        guard case .result(let result) = await (try instance.newSession()).run("SELECT * FROM events", onProgress: nil).status else {
            Issue.record("Expected a result")
            return
        }
        let grid = InlineNestedGrid(handle: result)
        let cell = GridCell(row: 0, column: 0)
        let value = NestedValuesOnOneLine.fields([("a", NestedValuesOnOneLine.fields([("b", NestedValuesOnOneLine.list([NestedValuesOnOneLine.number(1), NestedValuesOnOneLine.number(2)]))])), ("c", NestedValuesOnOneLine.number(3))])
        grid.toggleRoot(cell, value: value, isPartial: false, all: true)
        #expect(grid.lines(cell).map(\.depth) == [0, 1, 2, 2, 0] && grid.lines(cell).map(\.isExpanded) == [true, true, false, false, false])
        #expect(grid.lines(cell)[1].text.plainText == "b: [2 items]")
        // One level collapsed, and everything again: the cell stays expanded, a line too.
        grid.toggleChild(cell, at: 0)
        #expect(grid.lines(cell).count == 2)
        grid.toggleRoot(cell, value: value, isPartial: false, all: true)
        #expect(grid.lines(cell).count == 5)
        grid.toggleChild(cell, at: 0, all: true)
        #expect(grid.lines(cell).count == 5 && grid.lineCount(row: 0) == 5)
        // A very large value stops opening levels at the limit, and still lists what it had begun.
        let wide = NestedValuesOnOneLine.list((0..<40).map { _ in NestedValuesOnOneLine.list((0..<40).map { _ in NestedValuesOnOneLine.list([NestedValuesOnOneLine.number(1)]) }) })
        grid.toggleRoot(GridCell(row: 1, column: 0), value: wide, isPartial: false, all: true)
        #expect(grid.lineCount(row: 1) < InlineNestedGrid.expandAllLimit + 100)
        grid.toggleRoot(cell, value: value, isPartial: false)
        #expect(!grid.isExpanded(cell))
        await instance.close()
    }

    @Test func copiedPathsReadTheSelectedJSONAndVariantMembers() async throws {
        let scratch = try QAScratch()
        let window = try await scratch.window()
        let session = try #require(window.selectedTab?.session)
        let source = #"FROM (SELECT '{"a/b~''":[3],"a/b~''":[9]}'::JSON AS j, '{"":[4,5]}'::JSON::VARIANT AS v)"#
        guard case .result(let input) = await session.run("SELECT * " + source, onProgress: nil).status else {
            Issue.record("missing input")
            await window.close()
            return
        }
        defer { input.dispose() }
        let json = NestedOutline.rows(column: "j", value: try await input.inspectedCell(row: 0, column: 0))
        let variant = NestedOutline.rows(column: "v", value: try await input.inspectedCell(row: 0, column: 1))
        let paths = (json + variant).flatMap(\.children).map(\.path)
        #expect(paths.count == 4)
        guard case .result(let extracted) = await session.run("SELECT " + paths.joined(separator: ", ") + " " + source, onProgress: nil).status else {
            Issue.record("could not evaluate copied paths")
            await window.close()
            return
        }
        defer { extracted.dispose() }
        #expect(Array(try await extracted.page(offset: 0, count: 1).row(0)) == ["3", "9", "4", "5"])
        await window.close()
    }

    @Test func pagesComeWithStructureOnlyForResultsWithNestedColumns() async throws {
        let engine = MockEngine(); engine.latency = 0
        let instance = try await engine.open(.memory, options: InstanceOptions())
        let session = try instance.newSession()
        guard case .result(let events) = await session.run("SELECT * FROM events", onProgress: nil).status,
              case .result(let orders) = await session.run("SELECT country, count(*) AS n FROM customers GROUP BY ALL", onProgress: nil).status else { Issue.record("no result"); return }
        let tags = try #require(events.columns.firstIndex { $0.name == "tags" }), address = try #require(events.columns.firstIndex { $0.name == "address" })
        let nested = ResultPageCache(handle: events), flat = ResultPageCache(handle: orders)
        #expect(nested.structured && !flat.structured)
        nested.want(rows: 0..<10)
        flat.want(rows: 0..<10)
        try await waitUntil("the pages") { nested.isLoaded(row: 0) && flat.isLoaded(row: 0) }
        #expect(nested.nested(row: 3, column: tags).map { NestedFormatter.standard.oneLine($0).plainText } == "[tag_3, tag_3]")
        #expect(nested.nested(row: 3, column: address).map { NestedFormatter.standard.oneLine($0).plainText } == "{city: Amsterdam, zip: '1003'}")
        #expect(nested.nested(row: 3, column: 0) == nil && flat.nested(row: 3, column: 0) == nil && nested.nested(row: 5_000, column: tags) == nil)
        // Copying: the plain formats give DuckDB's own text, the SQL formats the value in SQL.
        let cells = GridSelection(anchor: GridCell(row: 3, column: tags), focus: GridCell(row: 3, column: address))
        let plain = try #require(try await events.page(offset: 3, count: 1).text(row: 0, column: tags))
        guard case .text(let tsv) = await ResultExport.copy(cells, of: events, as: .tsv, includeHeader: false) else { Issue.record("no text"); return }
        #expect(tsv.hasPrefix(plain + "\t"))
        #expect(await ResultExport.copy(cells, of: events, as: .sqlInsert, includeHeader: false)
                == .text("INSERT INTO table_name (tags, address) VALUES\n  (['tag_3', 'tag_3'], {'city': 'Amsterdam', 'zip': '1003'});"))
        await instance.close()
    }

    /// A list longer than a cell is read at: SQL that holds a part of it and looks whole is not what was asked for.
    @Test func aListTooLongToReadWholeIsNotCopiedAsAPartOfItself() async throws {
        let scratch = try QAScratch()
        let window = try await scratch.window()
        let session = try #require(window.selectedTab?.session)
        let longer = NestedBounds.cell.elementsPerList + 50_000
        guard case .result(let handle) = await session.run("SELECT range(\(longer)) AS l, range(3) AS s", onProgress: nil).status else { Issue.record("no result"); return }
        defer { handle.dispose() }
        let long = await ResultExport.copy(GridSelection(anchor: GridCell(row: 0, column: 0)), of: handle, as: .sqlInsert, includeHeader: false)
        guard case .failed(let why) = long else { Issue.record("copied: \(String(describing: long).prefix(80))"); await window.close(); return }
        #expect(why.contains("too large") && why.contains("“l”"))
        #expect(await ResultExport.copy(GridSelection(anchor: GridCell(row: 0, column: 1)), of: handle, as: .sqlInsert, includeHeader: false) == .text("INSERT INTO table_name (s) VALUES\n  ([0, 1, 2]);"))
        await window.close()
    }

    @Test func aLongTextInsideAListIsCopiedWholeAsSQL() async throws {
        let scratch = try QAScratch()
        let window = try await scratch.window()
        let session = try #require(window.selectedTab?.session)
        guard case .result(let handle) = await session.run("SELECT [repeat('x', 10000)] AS v, {'a': repeat('y', 5000)} AS s", onProgress: nil).status else { Issue.record("no result"); return }
        defer { handle.dispose() }
        // The page carries the beginning of each text; what is copied is all of it, and no sign of a cut.
        let page = try await handle.page(offset: 0, count: 1, structured: true)
        #expect(page.nested(row: 0, column: 0)?.isCut(at: .page) == true && page.nested(row: 0, column: 0)?.isTruncated == false)
        let whole = try #require(try await handle.cell(row: 0, column: 0))
        #expect(!whole.isCut(at: .cell) && !NestedValue.scalar(text: "short", kind: .string).isCut(at: .page))
        let copied = await ResultExport.copy(GridSelection(anchor: GridCell(row: 0, column: 0), focus: GridCell(row: 0, column: 1)), of: handle, as: .sqlInsert, includeHeader: false)
        #expect(copied == .text("INSERT INTO table_name (v, s) VALUES\n  (['" + String(repeating: "x", count: 10000) + "'], {'a': '" + String(repeating: "y", count: 5000) + "'});"))
        await window.close()
    }
}
