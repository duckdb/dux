// What a window that is not made of the Mac's views shows (dux for Windows): the conversation, the sidebar and
// the summary of a table as plain values (AskOutline, SidebarOutline, SummaryOutline), with the Mac views' rules
// and words. Against the scripted assistant, on the mock engine.
import Assistant
import DuckDBEngine
import DuckDBEngineMock
import Foundation
import Testing
@testable import Workbench

@MainActor
private func scripted(_ model: DatabaseWindowModel, _ script: MockScript) -> AskConversationModel {
    let ask = model.ask
    ask.assistant = MockAssistant(library: MockModelLibrary(physicalMemory: 16 << 30, ready: ["slide-rule-12b"]), fallback: script)
    ask.knowledge = InMemoryKnowledgeSource()
    ask.usesToolSession = true
    ask.model = { MockModelLibrary.catalogue[1] }
    return ask
}

@MainActor
private func outline(_ ask: AskConversationModel) -> [String: Any] {
    AskOutline.conversation(ask, chips: AskChipDetails(), appName: "dux") { slot in ["key": "k", "rowCount": slot.current.rowCount] }
}

private func list(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

@Suite @MainActor struct TheSourcesOfAnAnswer {
    /// A source of an answer opens its passage of the documentation: the heading, the text as prose, and where
    /// it is from. A source that names no passage, or one without documentation, opens nothing.
    @Test func aSourceOpensItsPassage() async throws {
        let knowledge = InMemoryKnowledgeSource()
        let options = try #require(await AskOutline.passage("csv/options", in: knowledge))
        #expect(options["heading"] as? String == "Reading CSV Files › Options")
        #expect(options["source"] as? String == "DuckDB 2.0.1 documentation, on this Mac · Sample texts, part of the app's sources.")
        let blocks = list(options["blocks"])
        #expect(blocks.first?["kind"] as? String == "p")
        let words = (blocks.first?["runs"] as? [[String: Any]] ?? []).compactMap { $0["s"] as? String }.joined()
        #expect(words.hasPrefix("Options of read_csv are given by name: delim = ';' sets the delimiter"))
        // Another source is another passage; a page's opening has the page's name alone.
        let overview = try #require(await AskOutline.passage("csv/overview", in: knowledge))
        #expect(overview["heading"] as? String == "Reading CSV Files" && list(overview["blocks"]).count >= 1)
        #expect(await AskOutline.passage("csv/none", in: knowledge) == nil)
        #expect(await AskOutline.passage("csv/options", in: nil) == nil)
        // Text with what a page of the documentation has: a heading's words, code, a list.
        let page = DocPassage(id: "p", title: "Page", section: "Part", text: "Read a file:\n\n```sql\nFROM 'a.csv';\n```\n\n- one\n- two")
        let shown = AskOutline.passage(page, info: nil)
        #expect(list(shown["blocks"]).map { $0["kind"] as? String } == ["p", "code", "list"] && list(shown["blocks"])[1]["sql"] as? Bool == true)
        #expect(shown["heading"] as? String == "Page › Part" && shown["source"] as? String == "DuckDB  documentation, on this Mac")
    }

    /// The sources of a turn are listed with the passage each names, numbered as the answer cites them.
    @Test func aTurnListsItsSourcesWithThePassagesTheyName() async throws {
        let (_, window) = try await mockWindow()
        let ask = scripted(window, MockScript([.call(ToolName.readDocumentation, ["id": "csv/options"]), .call(ToolName.readDocumentation, ["id": "csv/overview"]),
                                               .say("Name the delimiter {{doc:csv/options}}. Mostly it is found {{doc:csv/overview}}.")]))
        ask.ask("How do I read a CSV file that uses semicolons?")
        await ask.waitUntilIdle()
        let turn = try #require(list(outline(ask)["turns"]).first)
        let sources = list(turn["sources"])
        #expect(sources.map { $0["id"] as? String } == ["csv/options", "csv/overview"])
        #expect(sources.map { $0["title"] as? String } == ["1  Reading CSV Files › Options", "2  Reading CSV Files"])
    }
}

@Suite struct NumbersInAnAnswer {
    /// A sum of amounts is shown as the amount it is, not with what binary arithmetic left over; a number that
    /// needs no more than fifteen digits is shown as the engine writes it.
    @Test func aDoubleIsShownWithoutWhatArithmeticLeftOver() {
        #expect(AskCharts.shownDouble("91900.26999999999") == "91900.27")
        #expect(AskCharts.shownDouble("0.30000000000000004") == "0.3")
        #expect(AskCharts.shownDouble("54.989999999999995") == "54.99")
        #expect(AskCharts.shownDouble("-1234567.8900000001") == "-1234567.89")
        #expect(AskCharts.shownDouble("5076.0") == "5076.0")
        #expect(AskCharts.shownDouble("3700.662251655629") == "3700.66225165563")
        #expect(AskCharts.shownDouble("2999999999999999.8") == "3e+15" || AskCharts.shownDouble("2999999999999999.8") == "2999999999999999.8")
        #expect(AskCharts.shownDouble("1.7976931348623157e308") == "1.7976931348623157e308")
        #expect(AskCharts.shownDouble("nan") == "nan" && AskCharts.shownDouble("inf") == "inf" && AskCharts.shownDouble("") == "")
        #expect(AskCharts.shownDouble("12345678901234567890") == "12345678901234567890")
        #expect(AskCharts.shownDouble("100000000000000000000.0") == "100000000000000000000.0")
    }
}

@Suite @MainActor struct TheConversationAsValues {
    @Test func theStartPageOffersTheSampleOnlyWithoutData() {
        let sample = AskSample(name: "the Palmer penguins", about: "344 penguins", files: [], questions: AskSample.penguinQuestions)
        let empty = AskOutline.start(hasData: false, sample: sample)
        #expect(empty["heading"] as? String == "Tell me about my data" && empty["open"] as? String == "Open…")
        #expect(empty["drop"] as? String == "Drop files or folders here" && empty["kinds"] as? String == "CSV, Parquet, JSON, Excel, archives, DuckDB databases")
        #expect((empty["sample"] as? [String: Any])?["title"] as? String == "Try it with the Palmer penguins")
        #expect(empty["questions"] as? [String] == ["How do I read a CSV file that uses semicolons?", "What changed in DuckDB 2.0?"])
        let full = AskOutline.start(hasData: true, sample: sample)
        #expect(full["sample"] == nil && full["questions"] as? [String] == ["What is in here?", "Anything odd in this data?", "How do these tables relate?"])
        // Without the sample in the app there is no line for it.
        #expect(AskOutline.start(hasData: false, sample: nil)["sample"] == nil)
    }

    @Test func anAnswerHasItsLogItsProseAndItsResultWithTheStatementOneClickAway() async throws {
        let (_, window) = try await mockWindow()
        let ask = scripted(window, DemoScripts.revenueByCountry)
        let id = try #require(ask.ask("What is the revenue per country?"))
        await ask.waitUntilIdle()
        let turn = try #require(list(outline(ask)["turns"]).first)
        #expect(turn["question"] as? String == "What is the revenue per country?" && turn["state"] as? String == "finished" && turn["editable"] as? Bool == true)
        // The query log is open, each statement that ran is in it.
        let trace = try #require(turn["trace"] as? [String: Any])
        #expect(trace["expanded"] as? Bool == true && (trace["title"] as? String ?? "").contains("ran"))
        let steps = list(turn["steps"])
        #expect(!steps.isEmpty && steps.contains { ($0["kind"] as? String) == "query" && ($0["sql"] as? String ?? "").contains("SELECT") })
        // The answer: prose, and the result where the model put it.
        let blocks = list(turn["blocks"])
        #expect(blocks.contains { $0["kind"] as? String == "prose" && !list($0["blocks"]).isEmpty })
        func table(_ blocks: [[String: Any]]) -> [String: Any]? { blocks.first { $0["kind"] as? String == "data" && $0["style"] as? String == "table" } }
        let data = try #require(table(blocks))
        let result = try #require(data["result"] as? [String: Any])
        let block = try #require(ask.turns[0].dataBlocks.first { $0.id == data["id"] as? String })
        #expect(result["target"] as? String == "ask:" + block.id && data["grid"] as? Bool == true && data["rerunOffered"] as? Bool == false)
        #expect(data["caption"] as? String == "\(block.isComplete ? "" : "first ")\(Words.count(block.rowCount)) rows")
        // Its rows are kept: "Columns" is offered, in the Column Explorer's own words. A single value has none.
        #expect(data["columnsOffered"] as? Bool == true && data["columnsTitle"] as? String == ExplorerOutline.answerButton && data["columnsTip"] as? String == ExplorerOutline.answerTip)
        for value in blocks where value["style"] as? String == "value" { #expect(value["columnsOffered"] as? Bool == false && value["columnsTitle"] == nil) }
        // The statement is the log's last one and the log is open: folded, one click away. Folding the log shows it; the person's word stays.
        #expect(data["showsSQL"] as? Bool == false && data["sql"] as? String == block.sql)
        ask.setTraceExpanded(false, for: id)
        var again = try #require(list(outline(ask)["turns"]).first)
        #expect(list(again["steps"]).isEmpty && (again["trace"] as? [String: Any])?["expanded"] as? Bool == false)
        #expect(table(list(again["blocks"]))?["showsSQL"] as? Bool == true)
        ask.setStatementShown(false, of: try #require(data["place"] as? String), in: id)
        again = try #require(list(outline(ask)["turns"]).first)
        #expect(table(list(again["blocks"]))?["showsSQL"] as? Bool == false)
        // The chart's switch: kept with the result, the chart then stands over its rows.
        if data["chartOffered"] as? Bool == true {
            ask.setChart(AskChart(spec: "auto", isShown: true), for: block.id)
            again = try #require(list(outline(ask)["turns"]).first)
            let charted = try #require(table(list(again["blocks"])))
            #expect(charted["chart"] as? Bool == true && charted["grid"] as? Bool == true)
        }
        await window.close()
    }

    @Test func aProposalSaysWhatItIsInEachState() async throws {
        let (_, window) = try await mockWindow()
        let ask = scripted(window, DemoScripts.proposedWrite)
        ask.ask("Remove the customers that are not active")
        await ask.waitUntilIdle()
        func proposal() throws -> [String: Any] { try #require(list(list(outline(ask)["turns"]).first?["blocks"]).first { $0["kind"] as? String == "proposal" }) }
        let pending = try proposal()
        #expect(pending["run"] as? String == "Run This" && pending["dismiss"] as? String == "Dismiss" && pending["state"] as? String == "pending")
        #expect((pending["sql"] as? String ?? "").uppercased().contains("DELETE"))
        ask.dismissProposal(try #require(pending["id"] as? String))
        let dismissed = try proposal()
        #expect(dismissed["status"] as? String == "Dismissed. It was not run." && dismissed["run"] as? String == "")
        await window.close()
    }

    @Test func whatWaitsIsHeadedAsOnTheMac() async throws {
        let (_, window) = try await mockWindow()
        let ask = scripted(window, MockScript([.wait(0.3), .say("Done.")]))
        #expect(AskOutline.queue(of: ask, appName: "dux") == nil)
        ask.ask("first")
        ask.ask("and then by month")
        var queue = try #require(outline(ask)["queue"] as? [String: Any])
        #expect(queue["title"] as? String == "Next, when dux is ready" && queue["held"] as? Bool == false)
        #expect(list(queue["items"]).map { $0["words"] as? String } == ["and then by month"])
        // Stop sends nothing: the queue is held until the person sends it.
        ask.cancel()
        await ask.waitUntilIdle()
        queue = try #require(outline(ask)["queue"] as? [String: Any])
        #expect(queue["title"] as? String == "Not sent" && queue["held"] as? Bool == true)
        #expect(list(outline(ask)["turns"]).first?["note"] as? String == "Cancelled.")
        ask.removeQueued(try #require(UUID(uuidString: list(queue["items"])[0]["id"] as? String ?? "")))
        #expect(outline(ask)["queue"] == nil)
        await window.close()
    }

    @Test func proseKeepsItsParts() {
        let blocks = AskOutline.prose("Revenue is **high** in `orders`.\n\n- one\n- two\n\n```sql\nSELECT 1\n```")
        #expect(blocks.map { $0["kind"] as? String } == ["p", "list", "code"])
        #expect(list(blocks[0]["runs"]).map { $0["k"] as? String } == ["text", "bold", "text", "code", "text"])
        #expect((blocks[1]["items"] as? [[[String: Any]]])?.count == 2 && blocks[2]["text"] as? String == "SELECT 1")
        // A block of code is coloured as SQL unless the model said it is plain text or a shell's.
        #expect(blocks[2]["sql"] as? Bool == true)
        #expect(AskOutline.prose("```sh\nduckdb shop.db\n```").first?["sql"] as? Bool == false)
    }
}

@Suite @MainActor struct TheSidebarAsValues {
    @Test func theFirstCatalogOpensItsDatabasesAndSchemasAndTheRowsSayWhatTheyAre() async throws {
        let (engine, model) = try await mockWindow()
        await model.waitForCatalog()
        var outline = SidebarOutline()
        var roots = outline.roots(of: model.catalog, current: nil)
        var rows = outline.rows(roots)
        let database = try #require(list(rows["nodes"]).first)
        #expect(database["kind"] as? String == "database" && database["name"] as? String == "memory" && database["expanded"] as? Bool == true)
        let schemas = list(database["children"])
        #expect(schemas.map { $0["name"] as? String } == ["analytics", "main", "sales"] && schemas.allSatisfy { $0["expanded"] as? Bool == true })
        let main = schemas[1]
        #expect(main["label"] as? String == "Schema main, 4")
        // A table is shut, and what is shut is not sent; opened, its columns come with their types.
        var events = try #require(list(main["children"]).first { $0["name"] as? String == "events" })
        #expect(events["kind"] as? String == "table" && events["detail"] as? String == "60M" && events["expanded"] as? Bool == false)
        #expect(list(events["children"]).isEmpty && events["hasChildren"] as? Bool == true && events["label"] as? String == "Table events, 60M")
        #expect(events["tooltip"] as? String == "memory.main.events")
        outline.setExpanded(true, try #require(outline.node(at: ["memory", "main", "events"], in: roots)))
        roots = outline.roots(of: model.catalog, current: nil)
        let node = try #require(outline.node(at: ["memory", "main", "events"], in: roots))
        rows = outline.rows(roots)
        events = try #require(list(list(list(rows["nodes"])[0]["children"])[1]["children"]).first { $0["name"] as? String == "events" })
        #expect(events["expanded"] as? Bool == true && list(events["children"]).count == 15)
        #expect(list(events["children"]).allSatisfy { $0["kind"] as? String == "column" && !($0["detail"] as? String ?? "").isEmpty && $0["class"] != nil })

        // The menu of a table, of a column, of the empty space; and what the items write.
        #expect(SidebarOutline.menu(of: node).map { $0["title"] as? String } ==
            ["Query in New Tab", "Preview Data", "Summarize", "", "Insert Name into Editor", "Copy Name", "Copy SELECT Statement", "Show Definition", "", "Attach Database…"])
        #expect(SidebarOutline.menu(of: node.children[0]).map { $0["title"] as? String } == ["Insert Name into Editor", "Copy Name", "", "Attach Database…"])
        #expect(SidebarOutline.menu(of: nil).map { $0["id"] as? String } == ["attach"])
        #expect(SidebarOutline.name(of: node, syntax: engine.syntax, current: nil) == "events")
        #expect(SidebarOutline.summarize(node, syntax: engine.syntax, current: nil) == ("SUMMARIZE events;", "Summary of events"))
        let select = try #require(SidebarOutline.select(of: node, syntax: engine.syntax, current: nil))
        #expect(select.hasPrefix("SELECT\n") && select.hasSuffix("FROM events;"))
        await model.close()
    }

    @Test func aFilterOpensWhatLeadsToAMatchAndGivesBackWhatWasOpenBefore() async throws {
        let (_, model) = try await mockWindow()
        await model.waitForCatalog()
        var outline = SidebarOutline()
        _ = outline.roots(of: model.catalog, current: nil)
        let before = outline.expanded
        outline.setFilter(" SIGNUP ")
        var roots = outline.roots(of: model.catalog, current: nil)
        let rows = outline.rows(roots)
        // A column that matches brings its table, opened, with only that column.
        let customers = try #require(list(list(list(rows["nodes"])[0]["children"])[0]["children"]).first)
        #expect(customers["name"] as? String == "customers" && customers["expanded"] as? Bool == true)
        #expect(list(customers["children"]).map { $0["name"] as? String } == ["signup_date"])
        outline.setFilter("zzz")
        roots = outline.roots(of: model.catalog, current: nil)
        #expect(outline.rows(roots)["notice"] as? String == "No table or column matches “zzz”.")
        outline.setFilter("")
        _ = outline.roots(of: model.catalog, current: nil)
        #expect(outline.expanded == before)
        await model.close()
    }

    /// Go to Definition from the editor: the table's row is the one to select, what it stands in is opened, and a
    /// filter that hides it is cleared (one that shows it stays).
    @Test func aTableAskedForFromTheEditorIsOpenedToAndSelected() async throws {
        let (_, model) = try await mockWindow()
        await model.waitForCatalog()
        var outline = SidebarOutline()
        var roots = outline.roots(of: model.catalog, current: nil)
        #expect(outline.rows(roots)["select"] == nil)
        // The person had shut the schema: it is opened again for the table.
        outline.setExpanded(false, try #require(outline.node(at: ["memory", "sales"], in: roots)))
        #expect(!outline.expanded.contains(["memory", "sales"]))
        let found = outline.reveal(["memory", "sales", "orders"], in: model.catalog, current: nil)
        #expect(found)
        roots = outline.roots(of: model.catalog, current: nil)
        var rows = outline.rows(roots)
        var select = try #require(rows["select"] as? [String: Any])
        #expect(select["path"] as? [String] == ["memory", "sales", "orders"] && select["count"] as? Int == 1)
        let sales = try #require(list(list(rows["nodes"])[0]["children"]).first { $0["name"] as? String == "sales" })
        #expect(sales["expanded"] as? Bool == true && list(sales["children"]).contains { $0["name"] as? String == "orders" })
        // A filter that shows the table stays; one that hides it is cleared; asking again counts on.
        outline.setFilter("order")
        let shown = outline.reveal(["memory", "sales", "orders"], in: model.catalog, current: nil)
        #expect(shown && outline.filter == "order")
        outline.setFilter("signup")
        let cleared = outline.reveal(["memory", "sales", "orders"], in: model.catalog, current: nil)
        #expect(cleared && outline.filter.isEmpty)
        roots = outline.roots(of: model.catalog, current: nil)
        rows = outline.rows(roots)
        select = try #require(rows["select"] as? [String: Any])
        #expect(select["count"] as? Int == 3 && rows["filter"] as? String == "" && outline.node(at: ["memory", "sales", "orders"], in: roots) != nil)
        // What the catalog does not have changes nothing; neither does a column or a schema.
        let unknown = outline.reveal(["memory", "sales", "nothing"], in: model.catalog, current: nil)
        let schema = outline.reveal(["memory", "sales"], in: model.catalog, current: nil)
        #expect(!unknown && !schema)
        #expect((outline.rows(roots)["select"] as? [String: Any])?["count"] as? Int == 3)
        await model.close()
    }

    @Test func theSummaryOfATableSaysWhatTheMacsDoes() async throws {
        let (_, model) = try await mockWindow()
        await model.waitForCatalog()
        #expect(SummaryOutline.summary(model.summary, selected: false) { _ in [:] } == nil)
        #expect(model.showSummary(of: ["memory", "main", "customers"]))
        await model.summary.waitUntilLoaded()
        let summary = try #require(SummaryOutline.summary(model.summary, selected: model.isSummarySelected) { slot in ["rowCount": slot.current.rowCount] })
        #expect(summary["title"] as? String == "main.customers" && summary["kind"] as? String == "table" && summary["selected"] as? Bool == true)
        #expect((summary["facts"] as? String ?? "").hasPrefix("Table · ") && (summary["facts"] as? String ?? "").contains("columns"))
        let columns = list(summary["columns"])
        #expect(columns.count == model.summary.target?.columns.count && columns.allSatisfy { !($0["type"] as? String ?? "").isEmpty })
        #expect((summary["captions"] as? [String])?.prefix(2) == ["Name", "Type"])
        #expect(summary["rowsState"] as? String == "ready" && (summary["result"] as? [String: Any])?["target"] as? String == "summary")
        #expect((summary["rowsTitle"] as? String ?? "").hasSuffix("rows") && summary["definition"] != nil && summary["definitionOpen"] as? Bool == false)
        // At the end of each line, how the column's values are spread, where the profile says.
        #expect((summary["captions"] as? [String])?.last == "Distribution")
        for (column, card) in zip(columns, model.summary.statistics.cards) {
            let spread = ColumnSpread(card)
            #expect(column["spread"] as? String == spread?.spoken)
            switch spread?.kind {
            case .bars(let bars): #expect(column["bars"] as? [Double] == bars && column["shares"] == nil)
            case .shares(let shares): #expect(column["shares"] as? [Double] == shares && column["bars"] == nil)
            case nil: #expect(column["bars"] == nil && column["shares"] == nil)
            }
        }
        await model.close()
    }

    /// The drawing at the end of a column's line: the histogram of a number or a date, the most frequent values of
    /// anything else where some value occurs more than once, and nothing where there is nothing to say.
    @Test func howAColumnsValuesAreSpread() {
        func summary(_ rows: Int) -> ColumnSummary { ColumnSummary(column: 0, rowCount: rows, nullCount: 0, approximateDistinctCount: 4, minimum: "1", maximum: "9") }
        let number = ResultColumn(name: "n", typeName: "BIGINT", typeClass: .number), text = ResultColumn(name: "t", typeName: "VARCHAR", typeClass: .text)
        // Not profiled yet: nothing.
        #expect(ColumnSpread(ColumnCard(index: 0, column: number)) == nil)
        var card = ColumnCard(index: 0, column: number, summary: summary(10))
        #expect(ColumnSpread(card) == nil)
        // A number: its bins, 1 for the fullest; the words name the ends and where most values are.
        card.histogram = ColumnHistogram(column: 0, bins: [.init(upperBound: 3, label: "3", count: 2), .init(upperBound: 6, label: "6", count: 8), .init(upperBound: 9, label: "9", count: 0)])
        #expect(ColumnSpread(card)?.kind == .bars([0.25, 1, 0]))
        #expect(ColumnSpread(card)?.spoken == "Histogram from 1 to 9; most values in bin 2 of 3")
        // The most frequent values of a number say nothing here (the Mac's rule): it has its histogram or nothing.
        card.histogram = nil
        card.topValues = ColumnTopValues(column: 0, entries: [.init(value: "1", count: 6), .init(value: "2", count: 4)], otherCount: 0)
        #expect(ColumnSpread(card) == nil)
        // A text: the five most frequent values as shares of the rows; NULL is one of them.
        var words = ColumnCard(index: 0, column: text, summary: summary(20))
        words.topValues = ColumnTopValues(column: 0, entries: [("a", 8), ("b", 4), (nil, 2), ("d", 2), ("e", 1), ("f", 1)].map { .init(value: $0.0, count: $0.1) }, otherCount: 2)
        #expect(ColumnSpread(words)?.kind == .shares([0.4, 0.2, 0.1, 0.1, 0.05]))
        #expect(ColumnSpread(words)?.spoken == "Most frequent: a 40%, b 20%, NULL 10%, d 10%, e 5.0%")
        // Every value once: nothing to say.
        words.topValues = ColumnTopValues(column: 0, entries: [.init(value: "a", count: 1), .init(value: "b", count: 1)], otherCount: 18)
        #expect(ColumnSpread(words) == nil)
    }
}
