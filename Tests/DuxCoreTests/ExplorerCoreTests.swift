// The Column Explorer's side of the core: the cards of a result with the engine's numbers, as the window gets
// them; when it is in sight (wanted, room, a result with rows); its switch, which is the setting; and the
// command a chosen card sends to the grid. Against the real engine, without a window.
#if os(Windows)
import Assistant
import Foundation
import Testing
@testable import DuxCore
import Workbench

// (A part of the one suite that has the core: its tests run one after another.)
extension CoreTests {
    private static func explorerPart(_ core: Core) -> [String: Any] { core.state()["explorer"] as? [String: Any] ?? [:] }
    private static func explorerCards(_ core: Core) -> [[String: Any]] { core.call(["cmd": "explorer"])["cards"] as? [[String: Any]] ?? [] }

    @Test func theCardsOfAResultAreDescribedSwitchedAndChosen() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.showColumnExplorer, "value": "true"])
        _ = core.call(["cmd": "explorerArea", "width": 500])
        try await Fixture.run(core, "SELECT i AS id, 'duck ' || (i % 7) AS kind, DATE '2024-01-01' + (i % 365)::INTEGER AS day, CASE WHEN i % 4 = 0 THEN NULL ELSE i * 0.5 END AS weight FROM range(5000) t(i);")

        // Wanted, but the window's place for a result is narrow: not in sight, and nothing is computed.
        var state = Self.explorerPart(core)
        #expect(state["wanted"] as? Bool == true && state["shown"] as? Bool == false && state["width"] as? Double == 264 && state["tip"] as? String == "Hide the Column Explorer (Ctrl+I)")
        #expect(core.explorer.model.phase == .idle && !core.explorer.model.hasSummaries)
        var answer = core.call(["cmd": "explorer"])
        #expect((answer["cards"] as? [[String: Any]])?.count == 4 && (answer["cards"] as? [[String: Any]])?.allSatisfy { $0["waiting"] as? Bool == true } == true)

        // With room it is in sight, the window hears of it, and the numbers arrive as events.
        _ = core.call(["cmd": "explorerArea", "width": 900])
        #expect(Self.explorerPart(core)["shown"] as? Bool == true)
        try await Fixture.wait("the statistics") { core.explorer.model.phase == .complete }
        #expect(Fixture.sawEvent { $0["event"] as? String == "explorer" })
        // Beside the Execution side there is no explorer, as on the Mac; back at the rows it is there again.
        _ = core.call(["cmd": "executionShow", "shown": true])
        #expect(Self.explorerPart(core)["shown"] as? Bool == false)
        _ = core.call(["cmd": "executionShow", "shown": false])
        #expect(Self.explorerPart(core)["shown"] as? Bool == true)
        answer = core.call(["cmd": "explorer"])
        #expect(answer["title"] as? String == "Columns" && answer["basis"] as? String == "exact, 5,000 rows" && answer["loading"] as? Bool == false && answer["showsCards"] as? Bool == true)
        #expect(answer["notice"] == nil && answer["canRetry"] as? Bool == false && answer["revision"] as? Int == Self.explorerPart(core)["revision"] as? Int)
        let cards = Self.explorerCards(core)
        // A number: every value another one, the mean, a histogram of 24 bins with the range under its ends.
        #expect(cards[0]["name"] as? String == "id" && cards[0]["badge"] as? String == "BIGINT" && cards[0]["nulls"] as? String == "no NULLs" && cards[0]["hasNulls"] as? Bool == false)
        #expect(cards[0]["distinct"] as? String == "5K distinct" && cards[0]["mean"] as? String == "mean 2,500" && cards[0]["range"] == nil && cards[0]["present"] as? Double == 1)
        #expect((cards[0]["bars"] as? [Double])?.count == StatisticsModel.binCount && (cards[0]["bars"] as? [Double])?.max() == 1 && cards[0]["low"] as? String == "0" && cards[0]["high"] as? String == "4,999")
        #expect(cards[0]["spoken"] as? String == "id, BIGINT; 0% NULL, 5,000 distinct values; from 0 – 4,999")
        // A text: its most frequent values and the rest, each with its share of the longest bar.
        let values = cards[1]["values"] as? [[String: Any]] ?? []
        #expect(cards[1]["distinct"] as? String == "7 distinct" && cards[1]["bars"] == nil && cards[1]["range"] as? String == "duck 0 – duck 6" && values.count == 6)
        #expect(["duck 0", "duck 1"].contains(values.first?["label"] as? String ?? "") && values.first?["count"] as? String == "715" && values.first?["muted"] as? Bool == false)
        #expect(values.last?["label"] as? String == "other values" && values.last?["count"] as? String == "1.4K" && values.last?["fraction"] as? Double == 1 && values.last?["muted"] as? Bool == true)
        // A date: its range on a line, and a histogram. A column with NULLs: their share.
        #expect(cards[2]["range"] as? String == "2024-01-01 – 2024-12-30" && cards[2]["mean"] == nil && (cards[2]["bars"] as? [Double])?.count == StatisticsModel.binCount)
        #expect(cards[3]["nulls"] as? String == "25% NULL" && cards[3]["hasNulls"] as? Bool == true && cards[3]["present"] as? Double == 0.75 && cards[3]["distinct"] as? String == "3.8K distinct")

        // A card that is chosen selects its column in the grid.
        let grid = core.call(["cmd": "gridSelectColumn", "target": "sql", "column": 3])
        let selection = grid["selection"] as? [String: Any]
        #expect(selection?["ac"] as? Int == 3 && selection?["fc"] as? Int == 3 && Set([selection?["ar"] as? Int, selection?["fr"] as? Int]) == Set([0, 4999]) && grid["oneColumn"] as? Bool == true)

        // Sorted, the result is the same rows: the numbers and what they are computed over stay.
        let before = Self.explorerPart(core)["revision"] as? Int
        _ = core.call(["cmd": "sort", "target": "sql", "column": 3])
        try await Fixture.wait("the order") { ((core.call(["cmd": "gridState", "target": "sql"])["columns"] as? [[String: Any]])?[3]["sort"] as? String) == "ascending" }
        #expect(Self.explorerPart(core)["revision"] as? Int == before && core.call(["cmd": "explorer"])["basis"] as? String == "exact, 5,000 rows" && Self.explorerCards(core)[3]["nulls"] as? String == "25% NULL")

        // The switch is the setting: off, the explorer goes and computes nothing; the menu's command says what it would do.
        state = core.call(["cmd": "explorerToggle"])
        #expect(state["wanted"] as? Bool == false && state["shown"] as? Bool == false && !Core.outline.workbench.showColumnExplorer && !core.explorer.model.isActive)
        var titles = core.call(["cmd": "menu"])["titles"] as? [String: String] ?? [:]
        #expect(titles["view.columnExplorer"] == "Show Column Explorer")
        let data = (core.call(["cmd": "settings"])["panes"] as? [[String: Any]])?.last?["rows"] as? [[String: Any]] ?? []
        // (Among the lines of Data, after those of the databases.)
        #expect(data.first { $0["key"] as? String == "ShowColumnExplorer" }?["value"] as? String == "false")
        // Switched on in Settings, it is back with its numbers.
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.showColumnExplorer, "value": "true"])
        state = Self.explorerPart(core)
        #expect(state["wanted"] as? Bool == true && state["shown"] as? Bool == true)
        titles = core.call(["cmd": "menu"])["titles"] as? [String: String] ?? [:]
        #expect(titles["view.columnExplorer"] == "Hide Column Explorer")
        try await Fixture.wait("the statistics again") { core.explorer.model.phase == .complete }
        #expect(Self.explorerCards(core)[0]["distinct"] as? String == "5K distinct")

        // A statement that says something has nothing to explain: no explorer beside it, the wish is kept.
        try await Fixture.run(core, "CREATE OR REPLACE TABLE explorer_ducks (id INTEGER);")
        state = Self.explorerPart(core)
        #expect(state["wanted"] as? Bool == true && state["shown"] as? Bool == false && Self.explorerCards(core).isEmpty)
        #expect(core.call(["cmd": "explorer"])["notice"] as? String == "The columns of a result appear here.")
        // In another mode there is no result in sight, and the command of the menu is grey.
        try await Fixture.run(core, "SELECT 'a' AS letter FROM range(3);")
        #expect(Self.explorerPart(core)["shown"] as? Bool == true && Self.explorerCards(core).count == 1)
        _ = core.call(["cmd": "switchMode", "to": "ask"])
        #expect(Self.explorerPart(core)["shown"] as? Bool == false && (core.call(["cmd": "menu"])["disabled"] as? [String] ?? []).contains("view.columnExplorer"))
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        #expect(Self.explorerPart(core)["shown"] as? Bool == true)
    }

    /// "Columns" under a result of an answer: the same cards, for that result, computed while its explorer is open;
    /// one at a time; a result whose rows are not kept has none.
    @Test func theColumnExplorerOfAnAnswersResult() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        let conversation = core.model.ask
        conversation.assistant = MockAssistant(library: MockModelLibrary(ready: ["slide-rule-12b"]), fallback: MockScript([
            .call(ToolName.runQuery, ["sql": "SELECT i AS id, 'duck ' || (i % 5) AS kind, CASE WHEN i % 2 = 0 THEN NULL ELSE i END AS odd FROM range(1000) t(i)"]),
            .call(ToolName.runQuery, ["sql": "SELECT 'DE' AS country, 3 AS customers"]),
            .say("{{result:$1}}\n\n{{result:$2}}"),
        ]))
        conversation.knowledge = InMemoryKnowledgeSource()
        conversation.usesToolSession = true
        conversation.model = { MockModelLibrary.catalogue[1] }
        conversation.ask("Which ducks are there, and who buys?")
        await conversation.waitUntilIdle()
        let turns = (core.state()["ask"] as? [String: Any])?["turns"] as? [[String: Any]] ?? []
        let blocks = (turns.last?["blocks"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "data" }
        let first = try #require(blocks.first), second = try #require(blocks.last)
        #expect(first["columnsOffered"] as? Bool == true && first["columnsTitle"] as? String == "Columns" && first["columnsTip"] as? String == "Show the Column Explorer of this result")
        let target = "ask:" + (try #require(first["id"] as? String)), other = "ask:" + (try #require(second["id"] as? String))
        let model = core.explorer.answerModel
        #expect(!model.isActive && core.explorer.answerTarget == nil)

        // Opened: the cards of that result, waiting, in the popover's measures; the numbers come as events that name the result.
        var opened = core.call(["cmd": "explorerOpen", "target": target])
        #expect(opened["target"] as? String == target && opened["width"] as? Double == 290 && opened["height"] as? Double == 460 && opened["title"] as? String == "Columns")
        #expect((opened["cards"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["id", "kind", "odd"])
        #expect(model.isActive && core.explorer.answerTarget == target)
        try await Fixture.wait("the statistics of the answer's result") { model.phase == .complete }
        #expect(Fixture.sawEvent { $0["event"] as? String == "explorer" && $0["target"] as? String == target })
        var answer = core.call(["cmd": "explorer", "target": target])
        var cards = answer["cards"] as? [[String: Any]] ?? []
        #expect((answer["basis"] as? String)?.hasPrefix("exact, 1,000 ") == true && answer["revision"] as? Int ?? 0 > 0 && answer["gone"] == nil)
        #expect(cards.count == 3 && cards[0]["distinct"] as? String == "1K distinct" && cards[1]["distinct"] as? String == "5 distinct" && cards[2]["nulls"] as? String == "50% NULL")
        #expect((cards[0]["bars"] as? [Double])?.count == StatisticsModel.binCount)
        // (The explorer beside the editor's result is another one: asked without a target, it says its own.)
        #expect(core.call(["cmd": "explorer"])["target"] == nil)

        // Another result's "Columns": the explorer is about that one, and the first one's commands say so.
        opened = core.call(["cmd": "explorerOpen", "target": other])
        #expect((opened["cards"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["country", "customers"] && opened["height"] as? Double == 350)
        #expect(core.explorer.answerTarget == other && core.call(["cmd": "explorer", "target": target])["gone"] as? Bool == true)
        try await Fixture.wait("the statistics of the other result") { model.phase == .complete }
        answer = core.call(["cmd": "explorer", "target": other])
        cards = answer["cards"] as? [[String: Any]] ?? []
        #expect(cards.count == 2 && cards[0]["distinct"] as? String == "1 distinct" && (answer["basis"] as? String)?.hasPrefix("exact, 1 ") == true)

        // Closed: nothing is computed any more, and nothing is left of it.
        #expect(core.call(["cmd": "explorerClose", "target": other]).isEmpty)
        #expect(!model.isActive && model.cards.isEmpty && core.explorer.answerTarget == nil)
        #expect(core.call(["cmd": "explorer", "target": other])["gone"] as? Bool == true)
        // A result that the conversation does not have: nothing opens.
        #expect(core.call(["cmd": "explorerOpen", "target": "ask:r999"])["gone"] as? Bool == true && !model.isActive)
    }

    /// A result with many columns: histograms are computed for the cards in sight, and for others when they come into sight.
    @Test func histogramsAreComputedForTheCardsInSight() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.showColumnExplorer, "value": "true"])
        _ = core.call(["cmd": "explorerArea", "width": 900])
        try await Fixture.run(core, "SELECT COLUMNS(*) FROM (SELECT " + (0..<200).map { "i + \($0) AS c\($0)" }.joined(separator: ", ") + " FROM range(1000) t(i));")
        #expect(Self.explorerPart(core)["shown"] as? Bool == true)
        try await Fixture.wait("the statistics of 200 columns") { core.explorer.model.phase == .complete }
        var cards = Self.explorerCards(core)
        #expect(cards.count == 200 && cards[0]["bars"] != nil && cards[150]["bars"] == nil && cards[150]["distinct"] as? String == "1K distinct")
        #expect(core.explorer.model.histogramColumns.count == StatisticsModel.initialCardCount)
        _ = core.call(["cmd": "explorerVisible", "first": 148, "count": 5])
        try await Fixture.wait("the histograms of the cards that came into sight") { Self.explorerCards(core)[150]["bars"] != nil }
        cards = Self.explorerCards(core)
        #expect(cards[145]["bars"] != nil && cards[155]["bars"] != nil && cards[100]["bars"] == nil)
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.showColumnExplorer, "value": "true"])
    }
}
#endif
