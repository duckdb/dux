// The core of dux for Windows without its window: the commands the window sends, and the events and the state it
// gets back, against the real engine. One core for all of them, as a process has one; so they run one after another.
#if os(Windows)
import Assistant
import Foundation
import Geometry
import Testing
@testable import DuxCore
import Workbench

nonisolated(unsafe) private var events: [[String: Any]] = []

@MainActor
enum Fixture {
    static var core: Core?
    static let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dux-core-tests-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)

    static func started() throws -> Core {
        if let core { return core }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // (The settings the tests set are kept under a name of their own, not among the account's.)
        _putenv_s("DUX_SETTINGS", "org.duckdb.dux.tests")
        // (And what a window keeps between launches is kept in the tests' folder, not in the account's.)
        _putenv_s("DUX_SESSION", folder.appendingPathComponent("kept").path)
        UserDefaults.standard.removePersistentDomain(forName: "org.duckdb.dux.tests")
        // (As the window does: the app's version among the arguments, for DuckDB's user agent.)
        let made = try Core(arguments: ["--dux-version=9.8.7"], callback: { text in
            guard let text, let object = try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as? [String: Any] else { return }
            events.append(object)
        })
        core = made
        return made
    }

    /// Waits (letting the main actor do its work) until the state, or an event, is as wanted.
    static func wait(_ what: String, seconds: Double = 30, until done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while !done() {
            if Date() > end { Issue.record("waited \(seconds) s for: \(what)"); return }
            try await Task.sleep(nanoseconds: 20_000_000)
            core?.flush()
        }
    }

    static func sawEvent(_ matches: ([String: Any]) -> Bool) -> Bool { events.contains(where: matches) }

    static func sql(_ core: Core) -> [String: Any] { core.state()["sql"] as? [String: Any] ?? [:] }

    static func run(_ core: Core, _ text: String) async throws {
        _ = core.call(["cmd": "setText", "text": text])
        _ = core.call(["cmd": "run"])
        try await wait("the run of \(text)") { (sql(core)["running"] as? Bool) == false && (sql(core)["body"] as? String) != "running" && (sql(core)["status"] as? String ?? "").hasPrefix("Run") }
    }
}

@MainActor
@Suite(.serialized)
struct CoreTests {
    /// Lists, structs and maps (and what is nested in them) come to the grid as the text DuckDB writes for them:
    /// one cell each, not taken apart.
    @Test func nestedValuesArriveAsText() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        try await Fixture.run(core, "SELECT [1, 2, 3] AS list, {'a': 1, 'b': ['x', NULL]} AS struct, MAP {'k': [{'n': 1}]} AS map, [[1, 2], [3]] AS deep, NULL::INTEGER[] AS none, union_value(num := 2) AS choice, range(2000) AS long;")
        let sql = Fixture.sql(core)
        #expect(sql["body"] as? String == "grid")
        let result = try #require(sql["result"] as? [String: Any])
        #expect(result["rowCount"] as? Int == 1)
        #expect((result["columns"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["list", "struct", "map", "deep", "none", "choice", "long"])
        let key = try #require(result["key"] as? String)
        events.removeAll()
        _ = core.call(["cmd": "rows", "target": "sql", "key": key, "offset": 0, "count": 10])
        try await Fixture.wait("the rows") { events.contains { $0["event"] as? String == "rows" } }
        let page = try #require(events.first { $0["event"] as? String == "rows" })
        let row = try #require((page["rows"] as? [[Any]])?.first)
        #expect(row.count == 7)
        #expect(row[0] as? String == "[1, 2, 3]")
        #expect(row[1] as? String == "{'a': 1, 'b': [x, NULL]}")
        #expect(row[2] as? String == "{k=[{'n': 1}]}")
        #expect(row[3] as? String == "[[1, 2], [3]]")
        #expect(row[4] is NSNull)
        #expect(row[5] as? String == "2")
        #expect((row[6] as? String)?.hasPrefix("[0, 1, 2, ") == true)
    }

    @Test func aStatementRunsAndItsRowsArrive() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        try await Fixture.run(core, "SELECT i AS n, 'row ' || i AS name FROM range(1000) t(i);")
        let sql = Fixture.sql(core)
        #expect(sql["body"] as? String == "grid")
        let result = try #require(sql["result"] as? [String: Any])
        #expect(result["rowCount"] as? Int == 1000)
        #expect((result["columns"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["n", "name"])
        let key = try #require(result["key"] as? String)
        events.removeAll()
        _ = core.call(["cmd": "rows", "target": "sql", "key": key, "offset": 400, "count": 3])
        try await Fixture.wait("the rows") { events.contains { $0["event"] as? String == "rows" } }
        let page = try #require(events.first { $0["event"] as? String == "rows" })
        #expect(page["offset"] as? Int == 400)
        #expect((page["rows"] as? [[Any]])?.map { $0.map { "\($0)" } } == [["400", "row 400"], ["401", "row 401"], ["402", "row 402"]])
    }

    /// The window says the app's version when it starts the core, and every database is opened with it: DuckDB's
    /// user agent ends in the app's name and that version.
    @Test func theUserAgentCarriesTheAppsVersion() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        try await Fixture.run(core, "PRAGMA user_agent;")
        let result = try #require(Fixture.sql(core)["result"] as? [String: Any])
        let key = try #require(result["key"] as? String)
        events.removeAll()
        _ = core.call(["cmd": "rows", "target": "sql", "key": key, "offset": 0, "count": 1])
        try await Fixture.wait("the rows") { events.contains { $0["event"] as? String == "rows" } }
        let page = try #require(events.first { $0["event"] as? String == "rows" })
        let agent = (page["rows"] as? [[Any]])?.first?.first.map { "\($0)" } ?? ""
        #expect(agent.hasPrefix("duckdb/") && agent.hasSuffix(" dux/9.8.7"), "\(agent)")
    }

    /// The sidebar's tree is the catalog as the core has it: a table that a statement makes appears with its
    /// columns and their types, the filter narrows it, and a click on the table (the command of it) shows its summary.
    @Test func theSidebarListsWhatIsThereAndSummarizesATable() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        try await Fixture.run(core, "CREATE OR REPLACE TABLE sidebar_birds AS SELECT i AS id, 'bird ' || i AS name, i * 1.5 AS weight FROM range(40) t(i);")
        func nodes(_ list: Any?) -> [[String: Any]] {
            (list as? [[String: Any]] ?? []).flatMap { [$0] + nodes($0["children"]) }
        }
        func sidebar() -> [String: Any] { core.state()["sidebar"] as? [String: Any] ?? [:] }
        func table() -> [String: Any]? { nodes(sidebar()["nodes"]).first { $0["kind"] as? String == "table" && $0["name"] as? String == "sidebar_birds" } }
        try await Fixture.wait("the table in the sidebar") { table() != nil }
        let found = try #require(table())
        let path = try #require(found["path"] as? [String])
        #expect(path.last == "sidebar_birds" && found["detail"] as? String == "40")
        #expect(sidebar()["shown"] as? Bool == true && sidebar()["allowed"] as? Bool == true)

        // Opened, it lists its columns with their types.
        _ = core.call(["cmd": "sidebarExpand", "path": path, "open": true])
        let columns = (table()?["children"] as? [[String: Any]] ?? []).map { "\($0["name"] as? String ?? "") \($0["detail"] as? String ?? "")" }
        #expect(columns == ["id BIGINT", "name VARCHAR", "weight DECIMAL(21,1)"] || columns == ["id BIGINT", "name VARCHAR", "weight DOUBLE"], "\(columns)")

        // The filter leaves what matches, and what leads to it.
        _ = core.call(["cmd": "sidebarFilter", "text": "weigh"])
        let matched = nodes(sidebar()["nodes"]).filter { $0["kind"] as? String == "column" }.compactMap { $0["name"] as? String }
        #expect(matched == ["weight"], "\(matched)")
        _ = core.call(["cmd": "sidebarFilter", "text": ""])

        // A click: the summary of the table, with its columns and, once counted, its rows.
        _ = core.call(["cmd": "sidebarSelect", "path": path])
        func summary() -> [String: Any] { core.state()["summary"] as? [String: Any] ?? [:] }
        try await Fixture.wait("the summary") { (summary()["facts"] as? String ?? "").contains("40 rows") }
        #expect(summary()["title"] as? String == "main.sidebar_birds" && summary()["selected"] as? Bool == true)
        #expect((summary()["columns"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["id", "name", "weight"])
        #expect((summary()["facts"] as? String ?? "").hasPrefix("Table") && (summary()["facts"] as? String ?? "").contains("3 columns"), "\(summary()["facts"] ?? "")")
        // At the end of a number's line, how its values are spread, once the profile has it.
        func id() -> [String: Any] { (summary()["columns"] as? [[String: Any]])?.first ?? [:] }
        try await Fixture.wait("the histogram of a number") { (id()["bars"] as? [Double])?.contains(1) == true }
        let spread = id()["spread"] as? String ?? ""
        #expect(spread.hasPrefix("Histogram from "), "\(spread)")
        #expect((summary()["captions"] as? [String])?.last == "Distribution")
        _ = core.call(["cmd": "summaryClose"])
        #expect(core.state()["summary"] is NSNull)

        // The person hides the sidebar: it stays hidden, and says that it was decided.
        _ = core.call(["cmd": "sidebarToggle"])
        #expect(sidebar()["shown"] as? Bool == false && sidebar()["decided"] as? Bool == true)
        _ = core.call(["cmd": "sidebarToggle"])
        #expect(sidebar()["shown"] as? Bool == true)
    }

    /// Before a model is there, Ask says what is missing; the start page's words are the shared ones.
    @Test func askSaysItsStateAndTheStartPageIsTheSharedOne() async throws {
        let core = try Fixture.started()
        let ask = core.state()["ask"] as? [String: Any] ?? [:]
        #expect(ask["turns"] as? [Any] != nil && ask["running"] as? Bool == false)
        #expect((ask["conversations"] as? [[String: Any]])?.count == 1)
        let page = AskOutline.start(hasData: false, sample: nil)
        #expect(page["heading"] as? String == "Tell me about my data" && page["open"] as? String == "Open…")
        #expect((page["questions"] as? [String])?.first == "How do I read a CSV file that uses semicolons?")
    }

    @Test func aMistakeIsSaidWithItsKind() async throws {
        let core = try Fixture.started()
        try await Fixture.run(core, "SELECT * FROM no_such_table;")
        let sql = Fixture.sql(core)
        #expect(sql["body"] as? String == "error")
        #expect(sql["errorTitle"] as? String == "Catalog Error")
        #expect((sql["message"] as? String ?? "").contains("no_such_table"))
    }

    @Test func aResultIsDrawnAsAChart() async throws {
        let core = try Fixture.started()
        try await Fixture.run(core, "SELECT * FROM (VALUES ('a', 3), ('b', 5), ('c', 2)) t(letter, amount);")
        for dark in [false, true] {
            events.removeAll()
            _ = core.call(["cmd": "chart", "target": "sql", "width": 600, "height": 300, "scale": 1.5, "dark": dark])
            try await Fixture.wait("the chart") { events.contains { $0["event"] as? String == "chart" } }
            let chart = try #require(events.first { $0["event"] as? String == "chart" })
            let file = try #require(chart["file"] as? String, "\(chart["note"] ?? "")")
            let picture = try Data(contentsOf: URL(fileURLWithPath: file))
            #expect(picture.prefix(8) == Data([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]))
            #expect((chart["summary"] as? String ?? "").contains("bar, x = letter, y = amount, 3 marks"))
            #expect((chart["width"] as? Double ?? 0) <= 600)
        }
        // One row of one number: no chart, and that is said.
        try await Fixture.run(core, "SELECT 42 AS answer;")
        events.removeAll()
        _ = core.call(["cmd": "chart", "target": "sql", "width": 600, "height": 300, "scale": 1, "dark": false])
        try await Fixture.wait("the note") { events.contains { $0["event"] as? String == "chart" } }
        let note = events.first { $0["event"] as? String == "chart" }?["note"] as? String
        #expect(note?.hasPrefix("There is no chart for this result") == true)
    }

    @Test func aDataFileOpensInATabOfItsOwnAndIsRun() async throws {
        let core = try Fixture.started()
        let file = Fixture.folder.appendingPathComponent("towns.csv")
        try "town,people\nDelft,104000\nGouda,74000\n".write(to: file, atomically: true, encoding: .utf8)
        let before = (core.state()["tabs"] as? [[String: Any]])?.count ?? 0
        _ = core.call(["cmd": "open", "paths": [file.path]])
        try await Fixture.wait("the file's tab") { ((core.state()["tabs"] as? [[String: Any]])?.count ?? 0) == before + 1 && (Fixture.sql(core)["body"] as? String) == "grid" }
        let state = core.state()
        #expect((state["tabs"] as? [[String: Any]])?.last?["title"] as? String == "towns.csv")
        #expect((state["text"] as? String ?? "").hasPrefix("FROM '"))
        #expect((Fixture.sql(core)["result"] as? [String: Any])?["rowCount"] as? Int == 2)
        // Tabs: a new one is selected, and closing it gives the one before back.
        _ = core.call(["cmd": "newTab"])
        #expect((core.state()["tabs"] as? [[String: Any]])?.count == before + 2)
        _ = core.call(["cmd": "closeTab"])
        #expect((core.state()["tabs"] as? [[String: Any]])?.count == before + 1)
    }

    /// The editor's commands, as the window's text box sends them: the colours of the tokens on screen, Run for the
    /// statement of the cursor and Run All, the marks of what was run, the place of an error, formatting, a bracket's partner.
    @Test func theEditorColoursRunsMarksAndFormats() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab"])
        _ = core.call(["cmd": "editorSet", "autoFormat": "never", "formatOnPaste": false, "livePreview": false])
        defer {
            _ = core.call(["cmd": "editorSet", "autoFormat": "asYouType", "formatOnPaste": true, "livePreview": true])
            _ = core.call(["cmd": "closeTab"])
        }
        // (The box has one character for a line break, a carriage return; the core's text has a line feed.)
        let text = "create or replace table letters as select 'a' as letter;\rselect count(*) as n from letters;\rselect nothing from letters;"
        #expect(core.call(["cmd": "edit", "text": text, "start": 0, "length": 0]).isEmpty)
        #expect(core.state()["text"] as? String == text.replacingOccurrences(of: "\r", with: "\n"))
        func view() -> [String: Any] { core.call(["cmd": "editorView", "from": 0, "count": text.utf16.count, "start": 60, "length": 0]) }
        #expect(Array((view()["runs"] as? [Int] ?? []).prefix(6)) == [0, 6, 1, 7, 2, 1])
        #expect(view()["marks"] as? [Int] == [0, 0, 0])
        #expect(view()["statement"] as? [Int] == [57, 33])

        // Run runs the statement the cursor is in, and that one is then marked as run.
        #expect(core.call(["cmd": "runScope", "scope": "statement", "start": 3, "length": 0])["count"] as? Int == 1)
        try await Fixture.wait("the first statement") { (Fixture.sql(core)["running"] as? Bool) == false && (view()["marks"] as? [Int]) == [0, 1, 0] }
        // Run All runs all three; the third is wrong, and the mark is under the name DuckDB does not know.
        #expect(core.call(["cmd": "runScope", "scope": "all", "start": 0, "length": 0])["count"] as? Int == 3)
        try await Fixture.wait("the error") { (Fixture.sql(core)["running"] as? Bool) == false && (Fixture.sql(core)["body"] as? String) == "error" && view()["errors"] != nil }
        let error = try #require((view()["errors"] as? [[String: Any]])?.first)
        #expect(error["start"] as? Int == (text as NSString).range(of: "nothing").location)
        #expect(error["length"] as? Int == 7)
        #expect((error["beside"] as? String ?? "").contains("nothing"))
        // Typing in the marked place takes the mark away.
        let fixed = text.replacingOccurrences(of: "nothing", with: "letter")
        // (As the window tells it: what replaced which characters, and how long the text is then; when that does not fit, it asks for all of it.)
        let place = (text as NSString).range(of: "nothing").location
        #expect(core.call(["cmd": "edit", "at": place, "removed": 7, "inserted": "letter", "size": 5, "start": 90, "length": 0])["resend"] as? Bool == true)
        #expect(core.call(["cmd": "edit", "at": place, "removed": 7, "inserted": "letter", "size": fixed.utf16.count, "start": 90, "length": 0])["resend"] == nil)
        #expect(core.state()["text"] as? String == fixed.replacingOccurrences(of: "\r", with: "\n"))
        #expect(core.call(["cmd": "editorView", "from": 0, "count": 200, "start": 0, "length": 0])["errors"] == nil)

        // Format All SQL: DuckDB's layout, as one change for the box to make.
        let formatted = try #require(core.call(["cmd": "format", "all": true, "start": 0, "length": 0])["edit"] as? [String: Any])
        let whole = (fixed.replacingOccurrences(of: "\r", with: "\n") as NSString).replacingCharacters(in: NSRange(location: formatted["start"] as? Int ?? 0, length: formatted["length"] as? Int ?? 0), with: formatted["text"] as? String ?? "")
        #expect(whole.hasPrefix("CREATE OR REPLACE TABLE letters AS"))
        #expect(whole.hasSuffix("SELECT 'a' AS letter;\nSELECT count(*) AS n\nFROM letters;\nSELECT letter\nFROM letters;"))
        // A bracket brings its partner; Return keeps the indent; the colours are the design manual's.
        #expect((core.call(["cmd": "pair", "typed": "(", "start": fixed.utf16.count, "length": 0])["edit"] as? [String: Any])?["text"] as? String == "()")
        #expect((core.call(["cmd": "editorKey", "key": "newline", "start": 0, "length": 0])["edit"] as? [String: Any])?["text"] as? String == "\n")
        #expect((core.call(["cmd": "editorPalette", "dark": true])["roles"] as? [String])?[1] == "#5FAFFF")
        #expect((core.call(["cmd": "editorPalette", "dark": false])["roles"] as? [String])?[1] == "#005FFF")
        #expect((core.state()["editor"] as? [String: Any])?["autoFormat"] as? String == "never")
    }

    /// A bracket typed over a selection goes around it. The window's text box has replaced the selection with the
    /// bracket when it says so: the core answers with what was selected, between the bracket and its partner.
    @Test func aBracketTypedOverASelectionGoesAroundIt() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab"])
        _ = core.call(["cmd": "editorSet", "autoFormat": "never", "livePreview": false])
        defer {
            _ = core.call(["cmd": "editorSet", "autoFormat": "asYouType", "livePreview": true])
            _ = core.call(["cmd": "closeTab"])
        }
        let before = "select name from ships"
        _ = core.call(["cmd": "edit", "text": before, "start": 7, "length": 4])
        // "name" is selected and "(" is typed: the box has "select ( from ships", its cursor after the bracket.
        let answer = core.call(["cmd": "edit", "at": 7, "removed": 4, "inserted": "(", "size": before.utf16.count - 3, "start": 8, "length": 0])
        let edit = try #require(answer["edit"] as? [String: Any])
        #expect(answer["as"] as? String == "typed")
        #expect(edit["start"] as? Int == 7 && edit["length"] as? Int == 1 && edit["text"] as? String == "(name)")
        #expect(edit["selStart"] as? Int == 8 && edit["selLength"] as? Int == 4)
        // A letter over a selection is a letter.
        _ = core.call(["cmd": "edit", "text": before, "start": 7, "length": 4])
        #expect(core.call(["cmd": "edit", "at": 7, "removed": 4, "inserted": "x", "size": before.utf16.count - 3, "start": 8, "length": 0])["edit"] == nil)
    }

    /// What stands beside the text, as the window asks for it: the list of suggestions while a word is typed and
    /// the keys that work it, the signature of a call, the card of a name, the live preview and its error with
    /// the fix DuckDB proposes, the statements a preview waits for, and the cursor's ways through the text.
    @Test func theEditorSuggestsExplainsAndPreviews() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab"])
        _ = core.call(["cmd": "editorSet", "autoFormat": "never", "formatOnPaste": false, "livePreview": true])
        defer {
            _ = core.call(["cmd": "editorSet", "autoFormat": "asYouType", "formatOnPaste": true])
            _ = core.call(["cmd": "closeTab"])
        }
        // The window's text box: its text (line breaks as line feeds here) and its cursor. What the core answers
        // with is made in it, as the window does.
        var text = "", cursor = 0
        var length: Int { text.utf16.count }
        func put(_ answer: [String: Any], origin: String) {
            guard let edit = answer["edit"] as? [String: Any], let start = edit["start"] as? Int, let count = edit["length"] as? Int, let new = edit["text"] as? String else { return }
            text = (text as NSString).replacingCharacters(in: NSRange(location: start, length: count), with: new)
            cursor = edit["selStart"] as? Int ?? start + new.utf16.count
            _ = core.call(["cmd": "edit", "at": start, "removed": count, "inserted": new, "size": length, "start": cursor, "length": 0, "origin": origin])
        }
        /// One character where the cursor is. (A bracket or a quote brings its partner, a chosen suggestion is taken by
        /// a comma: the core says so in its answer, and the change is made as a typed one.)
        func strike(_ character: String) -> [String: Any] {
            // (The window says what changed by comparing the texts: a bracket typed before a bracket is, to it, one after it.)
            var at = cursor
            while at < length, (text as NSString).substring(with: NSRange(location: at, length: 1)) == character { at += 1 }
            text = (text as NSString).replacingCharacters(in: NSRange(location: cursor, length: 0), with: character)
            cursor += character.utf16.count
            let answer = core.call(["cmd": "edit", "at": at, "removed": 0, "inserted": character, "size": length, "start": cursor, "length": 0])
            if answer["as"] as? String == "typed" { put(answer, origin: "typed") }
            _ = core.call(["cmd": "caret", "start": cursor, "length": 0])
            return answer
        }
        func type(_ typed: String) { for character in typed { _ = strike(String(character)) } }
        func set(_ whole: String, caret: Int? = nil) {
            text = whole
            cursor = caret ?? length
            _ = core.call(["cmd": "edit", "text": whole, "start": cursor, "length": 0])
            _ = core.call(["cmd": "caret", "start": cursor, "length": 0])
        }
        func assist() -> [String: Any] { core.call(["cmd": "editorAssist"]) }
        func labels() -> [String] { ((assist()["completion"] as? [String: Any])?["items"] as? [[String: Any]] ?? []).compactMap { $0["label"] as? String } }
        func view() -> [String: Any] { core.call(["cmd": "editorView", "from": 0, "count": length, "start": length, "length": 0]) }

        set("create or replace table ships (name varchar, tonnage integer);")
        #expect(core.call(["cmd": "runScope", "scope": "all", "start": 0, "length": 0])["count"] as? Int == 1)
        try await Fixture.wait("the table") { (Fixture.sql(core)["running"] as? Bool) == false && (view()["marks"] as? [Int]) == [0, 1, 0] }

        // A word is typed: the list comes by itself, the window is told, and Tab takes the first row.
        events.removeAll()
        type("\nfrom sh")
        try await Fixture.wait("the list") { labels().contains("ships") }
        #expect(events.contains { $0["event"] as? String == "editor" })
        let completion = try #require(assist()["completion"] as? [String: Any])
        #expect(completion["anchor"] as? Int == cursor - 2)
        #expect(((completion["items"] as? [[String: Any]])?.first { $0["label"] as? String == "ships" })?["kind"] as? String == "table")
        // (Without a list the arrows are the text's.)
        #expect(core.call(["cmd": "completionKey", "key": "down", "start": cursor, "length": 0])["handled"] as? Bool == true)
        _ = core.call(["cmd": "completionSelect", "index": labels().firstIndex(of: "ships") ?? 0])
        put(core.call(["cmd": "completionKey", "key": "accept", "start": cursor, "length": 0]), origin: "command")
        #expect(text.hasSuffix("from ships") || text.hasSuffix("from ships "))
        #expect(assist()["completion"] == nil)
        #expect(core.call(["cmd": "completionKey", "key": "down", "start": cursor, "length": 0])["handled"] as? Bool == false)

        // A row that was chosen with the arrows is taken by the character that ends the word.
        type(" s select s.")
        try await Fixture.wait("the columns") { labels().first == "name" }
        _ = core.call(["cmd": "completionKey", "key": "down", "start": cursor, "length": 0])
        // (The window's text box has the comma already when it says so.)
        let taken = strike(",")
        #expect((taken["edit"] as? [String: Any])?["text"] as? String == "tonnage," && taken["as"] as? String == "typed")
        #expect(text.hasSuffix("select s.tonnage,") && cursor == length)
        set("create or replace table ships (name varchar, tonnage integer);\nfrom ships")

        // What is typed is previewed by itself: the result is the pane's, and the state does not carry the text again.
        try await Fixture.wait("the preview") { ((Fixture.sql(core)["result"] as? [String: Any])?["columns"] as? [[String: Any]])?.compactMap { $0["name"] as? String } == ["name", "tonnage"] }
        let have = try #require(core.state()["textId"] as? String)
        #expect(core.state(textHave: have)["text"] == nil)
        #expect(core.state(textHave: "another")["text"] as? String == text)

        // The signature of the call the cursor is in; Esc takes it away.
        type(" where length(")
        try await Fixture.wait("the signature") { (assist()["signature"] as? [String: Any])?["name"] as? String == "length" }
        let signature = try #require(assist()["signature"] as? [String: Any])
        #expect((signature["text"] as? String ?? "").hasPrefix("length(") && (signature["strongLength"] as? Int ?? 0) > 0)
        #expect(core.call(["cmd": "escape"])["handled"] as? Bool == true)
        #expect(assist()["signature"] == nil)

        // What a name is: the table under the pointer, when the pointer asks.
        let table = (text as NSString).range(of: "ships", options: .backwards).location
        #expect(core.call(["cmd": "hoverSubject", "at": table + 1])["start"] as? Int == table)
        #expect(core.call(["cmd": "hover", "at": table + 1, "asked": true])["shown"] as? Bool == true)
        let documented = (assist()["documentation"] as? [String: Any])?["signature"] as? String
        #expect(documented?.contains("ships") == true)
        _ = core.call(["cmd": "hoverHide"])
        #expect(assist()["documentation"] == nil)

        // Go to Definition on that table: no place in the text, the sidebar shows the table. It comes for it when it
        // was hidden, opens what the table stands in and clears a filter that hid it. A column leads nowhere.
        func sidebar() -> [String: Any] { core.state()["sidebar"] as? [String: Any] ?? [:] }
        func rows(_ value: Any?) -> [[String: Any]] { (value as? [[String: Any]] ?? []).flatMap { [$0] + rows($0["children"]) } }
        try await Fixture.wait("the table in the sidebar") { rows(sidebar()["nodes"]).contains { $0["name"] as? String == "ships" } }
        if sidebar()["shown"] as? Bool == true { _ = core.call(["cmd": "sidebarToggle"]) }
        _ = core.call(["cmd": "sidebarFilter", "text": "zzz"])
        #expect(sidebar()["shown"] as? Bool == false && rows(sidebar()["nodes"]).isEmpty)
        let before = (sidebar()["select"] as? [String: Any])?["count"] as? Int ?? 0
        let led = core.call(["cmd": "definition", "start": table + 1, "length": 0])
        #expect(led["start"] == nil && (led["sidebar"] as? [String])?.last == "ships")
        let chosen = try #require(sidebar()["select"] as? [String: Any])
        #expect(chosen["path"] as? [String] == led["sidebar"] as? [String] && chosen["count"] as? Int == before + 1)
        #expect(sidebar()["shown"] as? Bool == true && sidebar()["filter"] as? String == "")
        let shown = rows(sidebar()["nodes"]).contains(where: { $0["path"] as? [String] == chosen["path"] as? [String] })
        #expect(shown)
        #expect((core.state()["summary"] as? [String: Any])?["selected"] as? Bool != true)
        // (A function is neither a place in the statement nor a table: nothing happens.)
        #expect(core.call(["cmd": "definition", "start": (text as NSString).range(of: "length").location + 1, "length": 0]).isEmpty)
        #expect((sidebar()["select"] as? [String: Any])?["count"] as? Int == before + 1)

        // A part of a statement is previewed alone. The crumbs say what the preview is of: the whole query, and the
        // CTE the cursor is in. One step in: the CTE's rows, the pane says so, the part is marked in the text.
        set("with heavy as (select name from ships where tonnage > 100) select count(*) as n from heavy", caret: 25)
        func preview() -> [String: Any]? { Fixture.sql(core)["preview"] as? [String: Any] }
        func crumbs() -> [String] { (preview()?["crumbs"] as? [[String: Any]] ?? []).map { ($0["current"] as? Bool == true ? ">" : "") + ($0["title"] as? String ?? "") } }
        func previewed() -> [String] { ((Fixture.sql(core)["result"] as? [String: Any])?["columns"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? [] }
        try await Fixture.wait("the whole query's rows") { previewed() == ["n"] && crumbs() == [">whole query", "heavy"] }
        #expect(preview()?["lead"] as? String == "Preview of" && preview()?["narrowed"] as? Bool == false && view()["part"] == nil)
        #expect(core.call(["cmd": "previewStep", "inwards": true, "start": 25, "length": 0])["handled"] as? Bool == true)
        try await Fixture.wait("the part's rows") { previewed() == ["name"] && crumbs() == ["whole query", ">heavy"] }
        let narrowed = Fixture.sql(core)["status"] as? String ?? ""
        #expect(narrowed.hasPrefix("Preview of CTE heavy"))
        #expect(preview()?["narrowed"] as? Bool == true && preview()?["part"] as? [Int] == [15, 42] && view()["part"] as? [Int] == [15, 42])
        let help = (preview()?["crumbs"] as? [[String: Any]])?.first?["help"] as? String ?? ""
        #expect(help.contains("Ctrl+Shift+Down"))
        // (Nothing further in.) Esc: the whole statement again. A crumb and a click with Ctrl choose the part too.
        #expect(core.call(["cmd": "previewStep", "inwards": true, "start": 25, "length": 0])["handled"] as? Bool == false)
        #expect(core.call(["cmd": "escape"])["handled"] as? Bool == true)
        try await Fixture.wait("the whole query's rows again") { previewed() == ["n"] && preview()?["narrowed"] as? Bool == false }
        _ = core.call(["cmd": "previewCrumb", "index": 1])
        try await Fixture.wait("the part by its crumb") { previewed() == ["name"] }
        #expect(core.call(["cmd": "previewStep", "inwards": false, "start": 25, "length": 0])["handled"] as? Bool == true)
        try await Fixture.wait("a step out") { previewed() == ["n"] }
        #expect(core.call(["cmd": "previewAt", "at": 30])["handled"] as? Bool == true)
        try await Fixture.wait("the part by a click") { previewed() == ["name"] && crumbs() == ["whole query", ">heavy"] }
        // A statement without parts has no crumbs.
        set("from ships")
        try await Fixture.wait("no crumbs") { preview() == nil && previewed() == ["name", "tonnage"] }

        // A name DuckDB does not know is marked while it is written, with the fix DuckDB proposes.
        set("select nme from ships", caret: 10)
        try await Fixture.wait("the live error") { ((view()["errors"] as? [[String: Any]])?.first?["fix"] as? String) == "Change to name" }
        #expect((view()["errors"] as? [[String: Any]])?.first?["start"] as? Int == 7)
        #expect(core.call(["cmd": "fix", "start": 10, "length": 0])["title"] as? String == "Change to name")
        put(core.call(["cmd": "fix", "start": 10, "length": 0, "apply": true]), origin: "command")
        #expect(text == "select name from ships")
        #expect(view()["errors"] == nil)

        // The cursor's ways: a bracket's partner, the selection by structure, a name's definition, Rename, a dropped file.
        set("with big as (select 1 as n) select b.n from big b", caret: 0)
        #expect(core.call(["cmd": "bracket", "start": 12, "length": 0])["at"] as? Int == 27)
        #expect(core.call(["cmd": "expand", "start": 20, "length": 0])["length"] as? Int == 1)
        #expect(core.call(["cmd": "expand", "start": 20, "length": 1, "shrink": true])["length"] as? Int == 0)
        #expect(core.call(["cmd": "definition", "start": 45, "length": 0])["start"] as? Int == 5)
        #expect(core.call(["cmd": "renameName", "start": 45, "length": 0])["name"] as? String == "big")
        put(core.call(["cmd": "rename", "start": 45, "length": 0, "name": "large"]), origin: "command")
        #expect(text == "with large as (select 1 as n) select b.n from large b")
        set("", caret: 0)
        put(core.call(["cmd": "drop", "paths": ["C:\\data\\ships.parquet"], "at": 0]), origin: "command")
        #expect(text == "FROM 'C:/data/ships.parquet'")

        // Inside a quoted path: the files of the folder (a path as Windows writes it, with a drive, and with forward slashes).
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dux-paths-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try "city\nLyon\n".write(to: folder.appendingPathComponent("cities.csv"), atomically: true, encoding: .utf8)
        let slashed = folder.path.replacingOccurrences(of: "\\", with: "/")
        set("")
        type("from '\(slashed)/ci")
        try await Fixture.wait("the files") { labels().contains { $0.hasPrefix("cities.csv") } }

        // A bracket that reaches the text box as text (not as a key the window can ask about first) still brings its partner.
        set("select ")
        type("(")
        #expect(text == "select ()" && cursor == 8)
        // ... and the closing one that is typed where it stands steps over it.
        type(")")
        #expect(text == "select ()" && cursor == 9)

        // A statement outside the editor (in an answer) gets the editor's colours: the keyword and the number here.
        #expect(core.call(["cmd": "sqlColours", "text": "select 42"])["runs"] as? [Int] == [0, 6, Int(SyntaxRole.keyword.rawValue), 7, 2, Int(SyntaxRole.number.rawValue)])

        // A query on a table that a statement above makes, which was not run: not an error, but said, and marked.
        let script = "create table boats as select 'Aurora' as name;\nfrom boats"
        set(script, caret: script.utf16.count)
        try await Fixture.wait("what it waits for") { Fixture.sql(core)["pendingRun"] as? String == "Run statements above" }
        #expect(view()["marks"] as? [Int] == [0, 0, 1])
        #expect(view()["errors"] == nil)
        let status = Fixture.sql(core)["status"] as? String ?? ""
        #expect(status.hasPrefix("Depends on") && status.contains("Ctrl+Shift+Enter") && !status.contains("⌘"))
        #expect(core.call(["cmd": "runPending"])["count"] as? Int == 1)
        try await Fixture.wait("the statement above") { (Fixture.sql(core)["running"] as? Bool) == false && (view()["marks"] as? [Int]) == [0, 1, 0] }
        try await Fixture.wait("the preview of the query") { (Fixture.sql(core)["result"] as? [String: Any])?["rowCount"] as? Int == 1 && Fixture.sql(core)["pendingRun"] == nil }
    }

    /// An answer with a map: the model's `map` tool draws the rows, the state says that the map stands for them,
    /// and the window gets a panel of the map's side for it (the same that shows a grid's geometries) with the
    /// shapes' names; the same shapes go into a window of their own. With the switch off the rows are there and
    /// the panel is given back; a result with nothing to place is its rows.
    @Test func theMapOfAnAnswerIsAPanelOfTheMapsSide() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        #expect(core.model.conversations.allSatisfy { $0.drawsMaps })
        let conversation = core.model.newConversation()
        defer { _ = core.model.closeConversation(at: core.model.selectedConversation) }
        conversation.assistant = MockAssistant(library: MockModelLibrary(ready: ["slide-rule-12b"]), fallback: MockScript([
            .call(ToolName.map, ["sql": "SELECT * FROM (VALUES ('Amsterdam', 4.90, 52.37, 192), ('Milan', 9.19, 45.46, 187)) t(name, lon, lat, passengers)", "size": "passengers"]),
            .call(ToolName.map, ["sql": "SELECT 'DE' AS country, 3 AS customers"]),
            .say("{{result:$1}}\n\n{{result:$2}}"),
        ]))
        conversation.knowledge = InMemoryKnowledgeSource()
        conversation.usesToolSession = true
        conversation.model = { MockModelLibrary.catalogue[1] }
        conversation.ask("Where are the stations, and who buys?")
        await conversation.waitUntilIdle()
        func blocks() -> [[String: Any]] {
            let turns = (core.state()["ask"] as? [String: Any])?["turns"] as? [[String: Any]] ?? []
            return (turns.last?["blocks"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "data" }
        }
        try await Fixture.wait("the map of the answer") { blocks().first?["map"] as? Bool == true }
        let first = try #require(blocks().first), second = try #require(blocks().last)
        let id = try #require(first["id"] as? String), other = try #require(second["id"] as? String)
        #expect(first["grid"] as? Bool == false && first["mapOffered"] as? Bool == true)
        #expect(first["mapColumns"] as? [String: String] == ["lon": "lon", "lat": "lat", "label": "name", "size": "passengers"])
        // What cannot be placed is its rows, without a switch.
        #expect(second["map"] as? Bool == false && second["grid"] as? Bool == true && second["mapOffered"] as? Bool == false)
        #expect(core.call(["cmd": "askMapPanel", "id": other])["none"] as? Bool == true)
        // The panel: announced when the rows are read, and the same one when it is asked for again.
        events.removeAll()
        let asked = core.call(["cmd": "askMapPanel", "id": id])
        let panel = try #require(asked["panel"] as? String)
        #expect(asked["reading"] as? Bool == true)
        try await Fixture.wait("the panel") { events.contains { $0["event"] as? String == "askMapPanel" } }
        let made = try #require(events.first { $0["event"] as? String == "askMapPanel" })
        #expect(made["id"] as? String == id && made["panel"] as? String == panel && made["problem"] == nil)
        #expect(made["summary"] as? String == "2 points at lon, lat, named by name, sized by passengers" && made["title"] as? String == "Map: 2 points at lon, lat, named by name, sized by passengers")
        #expect((made["notes"] as? [String])?.isEmpty == true)
        let again = core.call(["cmd": "askMapPanel", "id": id])
        #expect(again["panel"] as? String == panel && again["known"] as? Bool == true)
        // It is a panel like a grid's: the shapes with their names and sizes, a picture, the name under the pointer.
        let session = try #require(core.maps.session(id: panel))
        #expect(session.items.map(\.label) == ["Amsterdam", "Milan"] && session.items.allSatisfy { $0.colorIndex == 0 } && session.placement.isWorld)
        #expect(session.items[0].radius == AskMaps.radii.upperBound && (session.items[1].radius ?? 0) < AskMaps.radii.upperBound)
        events.removeAll()
        #expect(core.call(["cmd": "mapView", "id": panel, "width": 600, "height": 320, "scale": 1, "dark": false, "op": "show"])["seq"] as? Int == 1)
        try await Fixture.wait("the picture") { events.contains { $0["event"] as? String == "map" && $0["id"] as? String == panel } }
        let picture = try #require(events.first { $0["event"] as? String == "map" })
        #expect(FileManager.default.fileExists(atPath: picture["file"] as? String ?? "") && picture["title"] as? String == made["title"] as? String)
        let anchor = try #require(core.maps.session(id: panel)?.labelAnchor(of: 0))
        #expect((core.call(["cmd": "mapReadout", "id": panel, "x": anchor.x, "y": anchor.y])["text"] as? String ?? "").hasPrefix("Amsterdam  ·  52.37"))
        // In a window of its own: the same shapes, as another panel that the window closes.
        events.removeAll()
        _ = core.call(["cmd": "askMapWindow", "id": id])
        try await Fixture.wait("the window's panel") { events.contains { $0["event"] as? String == "mapWindow" } }
        let window = try #require(events.first { $0["event"] as? String == "mapWindow" })
        let large = try #require(window["id"] as? String)
        #expect(large != panel && window["title"] as? String == made["title"] as? String && core.maps.session(id: large)?.items.count == 2)
        #expect(core.call(["cmd": "mapClose", "id": large])["done"] as? Bool == true)
        // The switch off: the rows, and the panel is given back with the next state.
        _ = core.call(["cmd": "askMap", "id": id, "on": false])
        try await Fixture.wait("the rows alone") { blocks().first?["map"] as? Bool == false }
        #expect(blocks().first?["grid"] as? Bool == true && blocks().first?["mapOffered"] as? Bool == true)
        #expect(core.maps.session(id: panel) == nil && core.call(["cmd": "mapView", "id": panel, "op": "show"])["gone"] as? Bool == true)
        #expect(core.call(["cmd": "askMapPanel", "id": id])["none"] as? Bool == true)
        // On again: a new panel.
        _ = core.call(["cmd": "askMap", "id": id, "on": true])
        try await Fixture.wait("the map again") { blocks().first?["map"] as? Bool == true }
        let next = try #require(core.call(["cmd": "askMapPanel", "id": id])["panel"] as? String)
        #expect(next != panel)
    }

    /// The "Map" switch of a result of an answer: the state says that the map is shown and what it is drawn from, the
    /// scene comes in words for the view that has it, and a result without positions says why in one sentence.
    @Test func theMapSwitchOfAnAnswersResult() async throws {
        let core = try Fixture.started()
        let conversation = core.model.ask
        conversation.assistant = MockAssistant(library: MockModelLibrary(ready: ["slide-rule-12b"]), fallback: MockScript([
            .call(ToolName.runQuery, ["sql": "SELECT * FROM (VALUES ('Amsterdam', 4.90, 52.37), ('Milan', 9.19, 45.46)) t(name, lon, lat)"]),
            .call(ToolName.runQuery, ["sql": "SELECT 'DE' AS country, 3 AS customers"]),
            .say("{{result:$1}}\n\n{{result:$2}}"),
        ]))
        conversation.knowledge = InMemoryKnowledgeSource()
        conversation.usesToolSession = true
        conversation.model = { MockModelLibrary.catalogue[1] }
        conversation.ask("Where are the stations, and who buys?")
        await conversation.waitUntilIdle()
        func blocks() -> [[String: Any]] {
            let turns = (core.state()["ask"] as? [String: Any])?["turns"] as? [[String: Any]] ?? []
            return (turns.last?["blocks"] as? [[String: Any]] ?? []).filter { $0["kind"] as? String == "data" }
        }
        let first = try #require(blocks().first), second = try #require(blocks().last)
        let id = try #require(first["id"] as? String), other = try #require(second["id"] as? String)
        #expect(first["mapOffered"] as? Bool == true && first["map"] as? Bool == false && second["mapOffered"] as? Bool == false)
        // On: the map is decided on from the columns' names and kept with the result.
        events.removeAll()
        _ = core.call(["cmd": "askMap", "id": id, "on": true])
        try await Fixture.wait("the map of the result") { blocks().first?["map"] as? Bool == true }
        #expect(blocks().first?["mapColumns"] as? [String: String] == ["lon": "lon", "lat": "lat", "label": "name"] && blocks().first?["grid"] as? Bool == true)
        #expect(!events.contains { $0["event"] as? String == "askMap" })
        _ = core.call(["cmd": "askMapScene", "id": id])
        try await Fixture.wait("the scene") { events.contains { $0["event"] as? String == "askMapScene" } }
        let scene = try #require(events.first { $0["event"] as? String == "askMapScene" })
        #expect(scene["id"] as? String == id && scene["summary"] as? String == "2 points at lon, lat, named by name" && scene["title"] as? String == "Map: 2 points at lon, lat, named by name")
        #expect(scene["shapes"] as? Int == 2 && scene["labels"] as? Int == 2 && scene["world"] as? Bool == true && (scene["notes"] as? [String])?.isEmpty == true && scene["problem"] == nil)
        // Off: the switch stays, the map goes.
        _ = core.call(["cmd": "askMap", "id": id, "on": false])
        try await Fixture.wait("the rows alone") { blocks().first?["map"] as? Bool == false }
        #expect(blocks().first?["mapOffered"] as? Bool == true)
        // A result without positions: one sentence, and no map.
        events.removeAll()
        _ = core.call(["cmd": "askMap", "id": other, "on": true])
        try await Fixture.wait("the sentence") { events.contains { $0["event"] as? String == "askMap" } }
        let problem = try #require(events.first { $0["event"] as? String == "askMap" })
        #expect(problem["id"] as? String == other && problem["problem"] as? String == "No map was drawn: the result has no GEOMETRY column and no longitude and latitude columns.")
        #expect(blocks().last?["map"] as? Bool == false)
    }

    /// A source of an answer is opened by its passage's id: the passage comes as an event, in the words of the
    /// shared outline, with "this computer" where the Mac says "this Mac"; an id the documentation does not
    /// have says so, and nothing opens.
    @Test func aSourceOfAnAnswerOpensItsPassage() async throws {
        let core = try Fixture.started()
        let conversation = core.model.ask
        let before = conversation.knowledge
        defer { conversation.knowledge = before }
        conversation.knowledge = InMemoryKnowledgeSource()
        events.removeAll()
        #expect(core.call(["cmd": "askSource", "id": "csv/options", "turn": "t1"]).isEmpty)
        try await Fixture.wait("the passage") { events.contains { $0["event"] as? String == "askSource" } }
        let passage = try #require(events.first { $0["event"] as? String == "askSource" })
        #expect(passage["id"] as? String == "csv/options" && passage["turn"] as? String == "t1" && passage["missing"] == nil)
        #expect(passage["heading"] as? String == "Reading CSV Files › Options")
        #expect(passage["source"] as? String == "DuckDB 2.0.1 documentation, on this computer · Sample texts, part of the app's sources.")
        let runs = ((passage["blocks"] as? [[String: Any]])?.first?["runs"] as? [[String: Any]] ?? []).compactMap { $0["s"] as? String }.joined()
        #expect(runs.hasPrefix("Options of read_csv are given by name"))
        events.removeAll()
        _ = core.call(["cmd": "askSource", "id": "no/such", "turn": "t1"])
        try await Fixture.wait("the answer about a passage that is not there") { events.contains { $0["event"] as? String == "askSource" } }
        let none = try #require(events.first { $0["event"] as? String == "askSource" })
        #expect(none["missing"] as? Bool == true && none["heading"] == nil)
    }

    /// The window's list of conversations: the one in front is named and moved by commands, the menu says what
    /// is possible, and with Ask in front "Rename Query Tab…" is "Rename Conversation…" and names the conversation.
    @Test func aConversationIsRenamedAndMovedInTheList() async throws {
        let core = try Fixture.started()
        func ask() -> [String: Any] { core.state()["ask"] as? [String: Any] ?? [:] }
        func titles() -> [String] { (ask()["conversations"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String } }
        func front() -> Int { (ask()["conversations"] as? [[String: Any]] ?? []).firstIndex { $0["current"] as? Bool == true } ?? -1 }
        func offered() -> [String] { (ask()["conversationMenu"] as? [[String: Any]] ?? []).filter { $0["enabled"] as? Bool == true }.compactMap { $0["id"] as? String } }
        let before = core.model.conversations.count, was = core.model.selectedConversation, mode = core.mode
        defer {
            // (The one core is every test's: the conversations made here go again.)
            while core.model.conversations.count > before { _ = core.model.closeConversation(at: core.model.conversations.count - 1) }
            core.model.selectConversation(was)
            _ = core.call(["cmd": "switchMode", "to": mode])
        }
        core.model.selectConversation(before - 1)
        _ = core.model.newConversation()
        let last = core.model.newConversation()
        #expect(titles().count == before + 2 && front() == before + 1 && ask()["renameTitle"] as? String == "Rename Conversation")
        #expect(offered() == ["rename", "moveUp", "close"])
        // A name; a place up, and it is still the one in front; down again, and no further.
        _ = core.call(["cmd": "askRename", "title": "  Towns "])
        #expect(titles().last == "Towns" && last.customTitle == "Towns")
        #expect(core.call(["cmd": "askMove", "by": -1])["moved"] == nil)
        #expect(front() == before && titles()[before] == "Towns" && core.model.ask === last && offered() == ["rename", "moveUp", "moveDown", "close"])
        #expect(core.call(["cmd": "askMove", "by": 1])["moved"] == nil && front() == before + 1)
        #expect(core.call(["cmd": "askMove", "by": 1])["moved"] as? Bool == false && front() == before + 1 && titles().last == "Towns")
        // An empty name is the conversation's own again.
        _ = core.call(["cmd": "askRename", "title": ""])
        #expect(titles().last == "New Conversation" && last.customTitle == nil)
        // The menu's command, by what is in front.
        _ = core.call(["cmd": "switchMode", "to": "ask"])
        var menu = core.call(["cmd": "menu"])
        #expect((menu["titles"] as? [String: String])?["query.renameTab"] == "Rename Conversation…" && (menu["disabled"] as? [String])?.contains("query.renameTab") == false)
        #expect(core.call(["cmd": "command", "id": "query.renameTab", "title": "Rivers"])["done"] as? Bool == true)
        #expect(titles().last == "Rivers")
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        menu = core.call(["cmd": "menu"])
        #expect((menu["titles"] as? [String: String])?["query.renameTab"] == nil && (menu["disabled"] as? [String])?.contains("query.renameTab") == false)
    }

    /// What is typed is written to the window's folder of the session soon after, so that a process that is ended
    /// from outside loses nothing; and a window without a file says that it is one.
    @Test func whatIsTypedIsKeptForTheNextLaunch() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        #expect((core.state()["files"] as? [String: Any])?["isScratch"] as? Bool == true)
        #expect((core.state()["subtitle"] as? String ?? "").hasPrefix("Unsaved database"))
        _ = core.call(["cmd": "newTab"])
        _ = core.call(["cmd": "setText", "text": "SELECT 'kept for the next launch';"])
        let sessions = Fixture.folder.appendingPathComponent("kept").appendingPathComponent("Session")
        func isKept() -> Bool {
            let folders = (try? FileManager.default.contentsOfDirectory(at: sessions, includingPropertiesForKeys: nil)) ?? []
            return folders.contains { folder in
                let text = try? String(contentsOf: folder.appendingPathComponent(SessionStore.fileName), encoding: .utf8)
                return text?.contains("kept for the next launch") == true
            }
        }
        try await Fixture.wait("the text in the session's folder", seconds: 10) { isKept() }
        _ = core.call(["cmd": "closeTab"])
    }
    /// With "Preview remote files while typing" at "Ask first", a query on a remote file is not previewed: the
    /// state has the question for the bar. "Not Now" leaves the statement alone until it is edited; "Allow" holds
    /// for the window, whatever the setting says. (The address is this computer's, and nothing listens there.)
    @Test func aRemoteFileIsPreviewedOnlyAfterTheBarWasAnswered() async throws {
        let core = try Fixture.started()
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        _ = core.call(["cmd": "newTab"])
        defer { _ = core.call(["cmd": "closeTab"]) }
        #expect(core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.remotePreviews, "value": "ask"])["done"] as? Bool == true)
        defer { _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.remotePreviews, "value": "on"]) }
        func consent() -> String? { Fixture.sql(core)["consent"] as? String }
        func status() -> String { Fixture.sql(core)["status"] as? String ?? "" }
        func write(_ text: String) {
            _ = core.call(["cmd": "edit", "text": text, "start": (text as NSString).length, "length": 0])
            _ = core.call(["cmd": "caret", "start": (text as NSString).length, "length": 0])
        }
        write("FROM 'http://127.0.0.1:9/none.csv'")
        try await Fixture.wait("the question") { consent() == "Preview reads from http://…" }
        #expect(status().hasPrefix("Not previewed yet: reads from http://") && status().contains("Ctrl+Enter"))
        // Not Now: the bar goes, the line says why there is no preview; an edit asks again.
        _ = core.call(["cmd": "remoteConsent", "allow": false])
        #expect(consent() == nil)
        #expect(status().hasPrefix("Not previewed: reads from http://, and remote previews ask first"))
        write("FROM 'http://127.0.0.1:9/nothing.csv'")
        try await Fixture.wait("the question again") { consent() != nil }
        // Allow: remote files are previewed in this window from now on. (This one is not there: the preview fails.)
        _ = core.call(["cmd": "remoteConsent", "allow": true])
        try await Fixture.wait("the answer") { consent() == nil && !status().hasPrefix("Not previewed yet") }
        write("FROM 'http://127.0.0.1:9/other.csv'")
        try await Fixture.wait("no question for another remote file", seconds: 5) { !status().isEmpty }
        #expect(consent() == nil && !status().hasPrefix("Not previewed yet"))
    }
}
#endif
