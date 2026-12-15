// What a window that is not made of the Mac's views shows (DUX for Windows): the conversation, the sidebar and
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
    AskOutline.conversation(ask, chips: AskChipDetails(), appName: "DUX") { slot in ["key": "k", "rowCount": slot.current.rowCount] }
}

private func list(_ value: Any?) -> [[String: Any]] { value as? [[String: Any]] ?? [] }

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
        #expect(AskOutline.queue(of: ask, appName: "DUX") == nil)
        ask.ask("first")
        ask.ask("and then by month")
        var queue = try #require(outline(ask)["queue"] as? [String: Any])
        #expect(queue["title"] as? String == "Next, when DUX is ready" && queue["held"] as? Bool == false)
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
        await model.close()
    }
}
