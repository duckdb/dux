// What is around the three modes, through the core's commands as the window sends them: the settings, the menu,
// the built-in help with its search, About, the list of models, and the question before closing. (The values
// themselves are tested without a core, on both platforms: Tests/WorkbenchTests/AroundTheModesTests.swift.)
#if os(Windows)
import AppBasics
import Foundation
import Testing
@testable import DuxCore
import Workbench

extension CoreTests {
    @Test func theSettingsAreReadAndSetThroughTheCore() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        let settings = core.call(["cmd": "settings"])
        let panes = try #require(settings["panes"] as? [[String: Any]])
        #expect(panes.map { $0["title"] as? String } == ["General", "Ask", "SQL Editor", "Data"] && settings["title"] as? String == "Settings")
        #expect((settings["version"] as? String)?.contains("9.8.7") == true)
        func value(_ key: String) -> String? {
            let rows = (core.call(["cmd": "settings"])["panes"] as? [[String: Any]] ?? []).flatMap { $0["rows"] as? [[String: Any]] ?? [] }
            return rows.first { $0["key"] as? String == key }?["value"] as? String
        }
        // The appearance: set, it is in the state every part of the window follows, and in the menu's tick.
        #expect(core.call(["cmd": "settingSet", "key": "Appearance", "value": "dark"])["done"] as? Bool == true)
        #expect((core.state()["around"] as? [String: Any])?["appearance"] as? String == "dark" && value("Appearance") == "dark")
        #expect((core.call(["cmd": "menu"])["checked"] as? [String])?.contains("view.appearance.dark") == true)
        #expect(core.call(["cmd": "settingSet", "key": "Appearance", "value": "purple"])["done"] as? Bool == false)
        #expect(core.call(["cmd": "settingSet", "key": "Appearance", "value": "system"])["done"] as? Bool == true)
        // The editor's settings are the same ones its Format menu sets.
        #expect(core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.autoFormat, "value": "onRun"])["done"] as? Bool == true)
        #expect((core.state()["editor"] as? [String: Any])?["autoFormat"] as? String == "onRun")
        _ = core.call(["cmd": "editorSet", "autoFormat": "never"])
        #expect(value(WorkbenchSettings.Key.autoFormat) == "never")
        // The text size is the editor's.
        #expect(core.call(["cmd": "settingSet", "key": AppSettings.Key.fontSize, "value": "17"])["done"] as? Bool == true)
        #expect((core.state()["editor"] as? [String: Any])?["fontSize"] as? Int == 17)
        #expect(core.call(["cmd": "settingSet", "key": AppSettings.Key.fontSize, "value": String(Int(AppSettings.defaultFontSize))])["done"] as? Bool == true)
        // Nothing of this went to the account's own preferences.
        #expect(UserDefaults.standard.object(forKey: "Appearance") == nil)
    }

    @Test func theMenuFollowsTheWindow() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "switchMode", "to": "sql"])
        var menu = core.call(["cmd": "menu"])
        #expect((menu["menus"] as? [[String: Any]])?.map { $0["title"] as? String } == ["dux", "File", "Edit", "Query", "View", "DuckDB", "Help"])
        #expect((menu["checked"] as? [String])?.contains("view.editor") == true)
        #expect((menu["titles"] as? [String: String])?["file.newTab"] == "New Query Tab" && (menu["titles"] as? [String: String])?["duckdb.version"] == "DuckDB " + (core.engine.libraryVersion.hasPrefix("v") ? String(core.engine.libraryVersion.dropFirst()) : core.engine.libraryVersion))
        #expect((menu["disabled"] as? [String])?.contains("query.run") == false)
        // Live Preview is the editor's own switch: the menu's command, the editor's state, the line of Settings.
        func ticked() -> Bool { (core.call(["cmd": "menu"])["checked"] as? [String])?.contains("query.livePreview") == true }
        func live() -> Bool { (core.state()["editor"] as? [String: Any])?["livePreview"] as? Bool == true }
        func line() -> String? {
            let panes = core.call(["cmd": "settings"])["panes"] as? [[String: Any]] ?? []
            let rows = panes.flatMap { $0["rows"] as? [[String: Any]] ?? [] }
            return rows.first { $0["key"] as? String == WorkbenchSettings.Key.livePreview }?["value"] as? String
        }
        let was = live()
        #expect(ticked() == was && line() == (was ? "true" : "false"))
        #expect(core.call(["cmd": "command", "id": "query.livePreview"])["done"] as? Bool == true)
        #expect(live() == !was && ticked() == !was && line() == (was ? "false" : "true"))
        _ = core.call(["cmd": "editorSet", "livePreview": was])
        #expect(live() == was && ticked() == was)
        #expect(core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.livePreview, "value": was ? "false" : "true"])["done"] as? Bool == true)
        #expect(live() == !was && ticked() == !was)
        _ = core.call(["cmd": "settingSet", "key": WorkbenchSettings.Key.livePreview, "value": was ? "true" : "false"])
        #expect((menu["disabled"] as? [String])?.contains("query.rename") == false && (menu["disabled"] as? [String])?.contains("query.livePreview") == false)
        // A new tab, the next tab, a name for it, and closing it brings "Reopen Closed Query Tab".
        let before = (core.state()["tabs"] as? [[String: Any]])?.count ?? 0
        #expect(core.call(["cmd": "command", "id": "file.newTab"])["done"] as? Bool == true)
        #expect((core.state()["tabs"] as? [[String: Any]])?.count == before + 1)
        #expect(core.call(["cmd": "command", "id": "query.renameTab", "title": "Towns"])["done"] as? Bool == true)
        let selected = core.state()["selected"] as? Int ?? -1
        #expect((core.state()["tabs"] as? [[String: Any]])?[selected]["title"] as? String == "Towns")
        #expect(core.call(["cmd": "command", "id": "query.previousTab"])["done"] as? Bool == true)
        #expect(core.state()["selected"] as? Int != selected)
        #expect(core.call(["cmd": "command", "id": "query.nextTab"])["done"] as? Bool == true)
        #expect(core.state()["selected"] as? Int == selected)
        // (A tab without text is not kept when it is closed: this one has some.)
        _ = core.call(["cmd": "setText", "text": "select 2"])
        _ = core.call(["cmd": "closeTab"])
        #expect((core.call(["cmd": "menu"])["disabled"] as? [String])?.contains("file.reopenTab") == false)
        #expect(core.call(["cmd": "command", "id": "file.reopenTab"])["done"] as? Bool == true)
        #expect((core.state()["tabs"] as? [[String: Any]])?.count == before + 1)
        _ = core.call(["cmd": "closeTab"])
        // The query log's switch is the setting.
        #expect(core.call(["cmd": "command", "id": "view.hideQueryLog"])["done"] as? Bool == true)
        menu = core.call(["cmd": "menu"])
        #expect((menu["checked"] as? [String])?.contains("view.hideQueryLog") == true)
        #expect(core.call(["cmd": "command", "id": "view.hideQueryLog"])["done"] as? Bool == true)
        #expect(core.call(["cmd": "command", "id": "no.such"])["done"] as? Bool == false)
    }

    @Test func theHelpIsReadWithTheCoresOwnFigures() async throws {
        let core = try Fixture.started()
        let pages = core.helpDocuments()
        for topic in HelpTopic.onWindows {
            #expect(pages[topic]?.problems.isEmpty == true, "\(topic.rawValue): \(pages[topic]?.problems ?? [])")
        }
        for (name, value) in WindowsHelp.figures(home: core.home, environment: core.environment, duckdb: core.engine.libraryVersion) { #expect(!value.isEmpty, "\(name) is empty") }
        #expect(WindowsHelp.figures(home: "C:\\Users\\someone", environment: ["LOCALAPPDATA": "C:\\Users\\someone\\AppData\\Local"], duckdb: "2.0.1")["model.folder"] == "%LOCALAPPDATA%\\DuckDB\\Models")
        let help = core.call(["cmd": "help", "topic": "privacy"])
        #expect((help["topics"] as? [[String: Any]])?.count == HelpTopic.onWindows.count && help["title"] as? String == "dux Help")
        #expect((help["page"] as? [String: Any])?["title"] as? String == "Privacy and security")
        // A place: the page and the piece of its heading.
        let place = core.call(["cmd": "help", "link": "help:settings#data"])
        #expect((place["page"] as? [String: Any])?["id"] as? String == "settings" && place["piece"] as? Int == pages[.settings]?.anchors["data"])
        // The search, and where a link leads.
        let found = core.call(["cmd": "helpSearch", "query": "telemetry"])
        #expect(((found["hits"] as? [[String: Any]])?.first)?["topic"] as? String == "privacy")
        #expect(core.call(["cmd": "helpLink", "to": "help:model#download"])["topic"] as? String == "model")
        #expect(core.call(["cmd": "helpLink", "to": "file:///C:/Windows/System32/calc.exe"]).isEmpty)
        // The shortcuts page lists the keys of this window's menu.
        let shortcuts = pages[.shortcuts]?.plainText ?? ""
        #expect(shortcuts.contains("Ctrl+,") && shortcuts.contains("F1") && shortcuts.contains("Ctrl+Shift+T") && !shortcuts.contains("⌘"))
    }

    @Test func aboutTheModelsAndTheQuestionBeforeClosing() async throws {
        let core = try Fixture.started()
        let about = core.call(["cmd": "about"])
        #expect(about["name"] as? String == "dux" && (about["version"] as? String)?.contains("9.8.7") == true)
        #expect((about["credits"] as? String)?.contains("With DuckDB") == true && (about["parts"] as? [[String: Any]])?.count == AboutOutline.windowsParts.count)
        // The list of models: the shared one, in this computer's words; or why there is none.
        let models = core.call(["cmd": "models"])
        if models["unavailable"] == nil {
            #expect(models["title"] as? String == "Models" && models["import"] as? String == "Import a Model File…")
            #expect((models["about"] as? String)?.contains("this computer") == true && (models["about"] as? String)?.contains("Mac") == false)
        } else {
            #expect((models["unavailable"] as? String)?.isEmpty == false)
        }
        // No client runs in the terminal: nothing to ask before closing.
        #expect(core.call(["cmd": "closeQuestion"]).isEmpty)
    }

    /// The last window, with tables that are in memory, asks before it closes. "Close" is the answer for this
    /// closing: the question does not come again. Cancel and Save Database As… take the closing back.
    @Test func theQuestionAboutTablesInMemoryIsAskedOnceForAClosing() async throws {
        let core = try Fixture.started()
        try await Fixture.wait("the database to open") { (core.state()["phase"] as? String) == "open" }
        _ = core.call(["cmd": "newTab"])
        try await Fixture.run(core, "CREATE TABLE asked_once AS SELECT 1 AS n;")
        func kind() -> String? { core.call(["cmd": "closeQuestion"])["kind"] as? String }
        func answer(_ answer: String) { _ = core.call(["cmd": "closeAnswered", "kind": "tables", "answer": answer, "doNotAskAgain": false]) }
        try await Fixture.wait("the question about the tables") { kind() == "tables" }
        let question = core.call(["cmd": "closeQuestion"])
        #expect(question["title"] as? String == FileWords.tablesInMemoryTitle(names: [core.model.title]))
        #expect(question["confirm"] as? String == "Close" && question["saveAs"] as? String == FileWords.saveAs && question["doNotAsk"] as? String == FileWords.doNotAskAgain)
        // Cancel: the window stays, and the next closing asks again. The same while the database is being saved.
        answer("cancel")
        #expect(kind() == "tables")
        answer("saveAs")
        #expect(kind() == "tables")
        // Close: nothing is left to ask, however often the window asks the core.
        answer("go")
        #expect(core.call(["cmd": "closeQuestion"]).isEmpty && core.call(["cmd": "closeQuestion"]).isEmpty)
        // (It was an answer for that closing, not "Don't ask again": a closing that is taken back asks the next time.)
        answer("cancel")
        #expect(kind() == "tables" && Core.outline.workbench.confirmLosingTables)
        try await Fixture.run(core, "DROP TABLE asked_once;")
        try await Fixture.wait("the question to go with the table") { kind() == nil }
        _ = core.call(["cmd": "closeTab"])
    }
}
#endif
