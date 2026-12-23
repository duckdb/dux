// The earlier results of a tab, as the core describes them for the strip over the result: every run leaves a
// card, a card shows its result again, and what a card's menu does.
#if os(Windows)
import Foundation
import Testing
@testable import DuxCore
import Workbench

// (In the suite that has the one core of the tests: its tests run one after another.)
extension CoreTests {
@MainActor
struct HistoryCoreTests {
    static func strip(_ core: Core, width: Double = 1200) -> [String: Any] { core.call(["cmd": "history", "width": width]) }
    static func entries(_ core: Core) -> [[String: Any]] { strip(core)["entries"] as? [[String: Any]] ?? [] }

    @Test func everyRunLeavesACardThatShowsItsResultAgain() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab", "text": ""])
        // A tab that has run nothing has no strip, and nothing to step through.
        #expect(Self.strip(core)["none"] as? Bool == true)
        var disabled = core.call(["cmd": "menu"])["disabled"] as? [String] ?? []
        #expect(disabled.contains("query.older") && disabled.contains("query.latest"))

        try await Fixture.run(core, "SELECT i AS id FROM range(3) t(i);")
        try await Fixture.run(core, "SELECT i * 2 AS twice FROM range(10) t(i);")
        var cards = Self.entries(core)
        #expect(cards.count == 2 && cards[0]["title"] as? String == "SELECT range" && (cards[0]["detail"] as? String ?? "").hasPrefix("10 rows · "))
        #expect(cards[1]["mark"] as? String == "rows" && cards[1]["viewed"] as? Bool == false && Self.strip(core)["viewed"] as? Int == -1)
        #expect((cards[0]["actions"] as? [[String: Any]])?.map { $0["title"] as? String } == ["Run Again", "Copy SQL", "Insert SQL into Editor", "Pin", "Remove"])

        // The older one again: the grid is its rows, and the status says of when it is.
        #expect(core.call(["cmd": "historyView", "index": 1])["done"] as? Bool == true)
        #expect((Fixture.sql(core)["result"] as? [String: Any])?["rowCount"] as? Int == 3)
        #expect((Fixture.sql(core)["status"] as? String ?? "").contains("1 result ago"))
        #expect(Self.strip(core)["viewed"] as? Int == 1)
        disabled = core.call(["cmd": "menu"])["disabled"] as? [String] ?? []
        #expect(disabled.contains("query.older") && !disabled.contains("query.newer") && !disabled.contains("query.latest"))
        // The menu's commands step through them.
        #expect(core.call(["cmd": "command", "id": "query.newer"])["done"] as? Bool == true && Self.strip(core)["viewed"] as? Int == 0)
        #expect(core.call(["cmd": "command", "id": "query.latest"])["done"] as? Bool == true && Self.strip(core)["viewed"] as? Int == -1)
        #expect(core.call(["cmd": "command", "id": "query.newer"])["done"] as? Bool == false)
        #expect(core.call(["cmd": "command", "id": "query.older"])["done"] as? Bool == true && Self.strip(core)["viewed"] as? Int == 0)
        _ = core.call(["cmd": "historyView", "index": -1])

        // A card's menu: its SQL to the clipboard and into the editor (on a line of its own), a pin, and again.
        var copied: [String] = []
        let put = Clipboard.put
        Clipboard.put = { copied.append($0); return true }
        defer { Clipboard.put = put }
        _ = core.call(["cmd": "historyAction", "index": 1, "action": "copySQL"])
        // (The statement as it was run, without the mark that ends it; "Insert" ends it.)
        #expect(copied.last == "SELECT i AS id FROM range(3) t(i)", "\(copied)")
        let text = core.state()["text"] as? String ?? ""
        let inserted = core.call(["cmd": "historyAction", "index": 1, "action": "insertSQL", "start": (text as NSString).length, "length": 0])
        #expect(inserted["insert"] as? String == "\nSELECT i AS id FROM range(3) t(i);")
        #expect(core.call(["cmd": "historyAction", "index": 1, "action": "insertSQL", "start": 0, "length": 0])["insert"] as? String == "SELECT i AS id FROM range(3) t(i);")
        _ = core.call(["cmd": "historyAction", "index": 1, "action": "togglePin"])
        cards = Self.entries(core)
        #expect(cards[1]["pinned"] as? Bool == true && (cards[1]["actions"] as? [[String: Any]])?[3]["title"] as? String == "Unpin")
        _ = core.call(["cmd": "historyAction", "index": 1, "action": "rerun"])
        try await Fixture.wait("the statement run again") { Self.entries(core).count == 3 }
        try await Fixture.wait("its rows") { (Fixture.sql(core)["result"] as? [String: Any])?["rowCount"] as? Int == 3 }

        // A strip that is too narrow for all cards says how many have none; the one on screen keeps its card.
        _ = core.call(["cmd": "historyView", "index": 2])
        let narrow = Self.strip(core, width: 330)
        #expect(narrow["hidden"] as? Int == 2 && narrow["shown"] as? [Int] == [2] && (narrow["list"] as? [String: Any])?["button"] as? String == "+2")
        #expect(Self.strip(core, width: 150)["viewedIsHidden"] as? Bool == true)

        // Clearing leaves what is pinned; with the pinned ones too, there is no strip.
        _ = core.call(["cmd": "historyAction", "index": 0, "action": "remove"])
        #expect(Self.entries(core).count == 2)
        _ = core.call(["cmd": "command", "id": "query.clearResults"])
        cards = Self.entries(core)
        #expect(cards.count == 1 && cards[0]["pinned"] as? Bool == true)
        _ = core.call(["cmd": "historyClear", "all": true])
        #expect(Self.strip(core)["none"] as? Bool == true)
    }

    /// The size Settings allows for kept results is the tab's budget.
    /// A live preview leaves no card by itself. Query > Keep Result keeps the one on screen, pinned, under the
    /// statement the cursor is in; it stays when the text goes on, and the same preview is not kept twice.
    @Test func aLivePreviewIsKeptOnPurpose() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab", "text": ""])
        _ = core.call(["cmd": "editorSet", "autoFormat": "never", "formatOnPaste": false, "livePreview": true])
        defer {
            _ = core.call(["cmd": "historyClear", "all": true])
            _ = core.call(["cmd": "editorSet", "autoFormat": "asYouType", "formatOnPaste": true])
            _ = core.call(["cmd": "closeTab"])
        }
        func disabled() -> [String] { core.call(["cmd": "menu"])["disabled"] as? [String] ?? [] }
        func write(_ text: String) {
            _ = core.call(["cmd": "edit", "text": text, "start": text.utf16.count, "length": 0])
            _ = core.call(["cmd": "caret", "start": text.utf16.count, "length": 0])
        }
        func previewed(_ column: String) -> Bool {
            (Fixture.sql(core)["status"] as? String ?? "").hasPrefix("Preview") &&
                ((Fixture.sql(core)["result"] as? [String: Any])?["columns"] as? [[String: Any]])?.first?["name"] as? String == column
        }
        // Nothing to keep: the command rests.
        #expect(disabled().contains("query.keep"))
        #expect(core.call(["cmd": "command", "id": "query.keep"])["done"] as? Bool == false)
        write("select 42 as answer")
        try await Fixture.wait("the preview") { previewed("answer") }
        #expect(Self.strip(core)["none"] as? Bool == true && !disabled().contains("query.keep"))
        #expect(core.call(["cmd": "command", "id": "query.keep"])["done"] as? Bool == true)
        var cards = Self.entries(core)
        #expect(cards.count == 1 && cards[0]["pinned"] as? Bool == true && (cards[0]["sql"] as? String ?? "").hasPrefix("select 42 as answer"), "\(cards)")
        #expect(disabled().contains("query.keep"))
        // The text goes on: another preview, which can be kept too; the first is still there, and shows its rows again.
        write("select 43 as other")
        try await Fixture.wait("the next preview") { previewed("other") }
        cards = Self.entries(core)
        #expect(cards.count == 1 && !disabled().contains("query.keep"))
        #expect(core.call(["cmd": "historyView", "index": 0])["done"] as? Bool == true)
        #expect(((Fixture.sql(core)["result"] as? [String: Any])?["columns"] as? [[String: Any]])?.first?["name"] as? String == "answer")
        _ = core.call(["cmd": "historyView", "index": -1])
        // Clear Results leaves it, as every pinned result.
        _ = core.call(["cmd": "command", "id": "query.clearResults"])
        #expect(Self.entries(core).count == 1)
    }

    @Test func theSizeForKeptResultsIsTheOneOfSettings() async throws {
        let core = try Fixture.started()
        #expect(core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.resultCacheMegabytes, "value": "256"])["done"] as? Bool == true)
        #expect(core.model.resultBudget.limit == 256 << 20)
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.resultCacheMegabytes, "value": "0"])
        #expect(core.model.resultBudget.limit == nil)
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.resultCacheMegabytes, "value": "1024"])
    }
}
}
#endif
