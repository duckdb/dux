import Assistant
import DuckDBEngine
import Foundation
import Testing
import TerminalKit
import Workbench
@testable import DuxTerminal

/// The panels over a window (help, Settings, the models, the extensions, About), drawn
/// without a terminal and driven by keys: what they show and what they change.
extension TerminalInterfaceTests {
@MainActor
@Suite(.serialized) struct PanelsTests {
    /// A program without a terminal, with settings of its own, the canned engine and the
    /// scripted model, and the help's files from this checkout.
    private func make(columns: Int = 120, rows: Int = 40, menus: [Menu] = []) throws -> (tui: TUI, environment: AppEnvironment) {
        var options = AppEnvironment.Options()
        options.ephemeral = true
        options.mockEngine = true
        options.mockAssistant = true
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<3 { root.deleteLastPathComponent() }
        options.environment["DUX_RESOURCES"] = root.appendingPathComponent("Resources").path
        let environment = try AppEnvironment(options: options)
        environment.menusProvider = { menus }
        let tui = TUI(device: nil, columns: columns, rows: rows)
        return (tui, environment)
    }

    /// The frame as text. (Another suite may have made a program of its own meanwhile: this one is put back first.)
    private func frame(_ tui: TUI) -> String {
        TUI.shared = tui
        return tui.makeFrame().text
    }

    private func send(_ tui: TUI, _ keys: KeyEvent...) {
        TUI.shared = tui
        for key in keys { tui.send(key) }
    }

    private func type(_ tui: TUI, _ text: String) {
        TUI.shared = tui
        for character in text { tui.send(KeyEvent(.character(character))) }
    }

    private func wait(_ tui: TUI, _ seconds: Double = 10, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(nanoseconds: 20_000_000)
            TUI.shared = tui
        }
        return true
    }

    // MARK: About

    @Test func aboutSaysWhatThisIs() throws {
        let (tui, environment) = try make()
        tui.present(AboutPanel(environment: environment))
        let text = frame(tui)
        #expect(text.contains("dux"))
        #expect(!text.contains("DUX"))
        #expect(text.contains("Version \(AppEnvironment.version)"))
        #expect(text.contains("Everything runs on this computer. No telemetry."))
        #expect(text.contains("terminal interface of the Mac app"))
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.isEmpty)
    }

    // MARK: the help

    @Test func theHelpOpensAtItsFirstTopicAndTheArrowsChooseAnother() throws {
        let (tui, environment) = try make()
        let panel = HelpPanel(environment: environment)
        tui.present(panel)
        var text = frame(tui)
        #expect(text.contains("dux Help"))
        for topic in HelpTopic.allCases { #expect(text.contains(topic.title)) }
        #expect(text.contains("Three ways to work"))
        send(tui, KeyEvent(.down))
        #expect(panel.topic == .asking)
        text = frame(tui)
        #expect(text.contains("How a question is answered"))
        // Esc closes when nothing is searched for.
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.isEmpty)
    }

    @Test func everyFigureOfThePagesIsFilled() throws {
        let (_, environment) = try make()
        let documents = HelpFacts.documents(environment)
        #expect(documents.count == HelpTopic.allCases.count)
        for (topic, document) in documents {
            // (Without a menu bar the commands the pages name are not there; everything else must be.)
            let others = document.problems.filter { !$0.contains("menu bar") && !$0.hasSuffix("has no key") }
            #expect(others.isEmpty, "\(topic.rawValue): \(others)")
            #expect(!document.plainText.contains("{{"), "\(topic.rawValue) has an unfilled brace")
            #expect(!document.plainText.contains("⌘"), "\(topic.rawValue) names a key of the Mac")
            #expect(!document.plainText.contains("DUX"), "\(topic.rawValue) writes the name as the Mac app does")
        }
    }

    @Test func theKeysOfTheCommandsComeFromTheMenus() throws {
        let menus = [Menu("File", [MenuItem("Open…", shortcut: "Ctrl+O") {}, .separator,
                                   MenuItem("Open Recent", submenu: [MenuItem("a.duckdb") {}]),
                                   MenuItem("Find", submenu: [MenuItem("Find…", shortcut: "Ctrl+F") {}])]),
                     Menu("Query", [MenuItem("Run", shortcut: "Ctrl+R") {}, MenuItem("Clear Results") {}])]
        let menu = HelpFacts.menu(menus)
        #expect(menu.item("File > Open…")?.keys == "Ctrl+O")
        #expect(menu.item("File > Find > Find…")?.keys == "Ctrl+F")
        #expect(menu.item("Query > Clear Results") != nil)
        #expect(menu.item("Query > Clear Results")?.keys == nil)
        #expect(menu.item("File > Open Recent > a.duckdb") == nil)
        let (tui, environment) = try make(menus: menus)
        tui.present(HelpPanel(environment: environment, link: HelpLink(.shortcuts)))
        let text = frame(tui)
        #expect(text.contains("The File menu"))
        #expect(text.contains("Ctrl+O"))
        #expect(text.contains("Ctrl+R"))
    }

    @Test func aLinkOfThePageGoesToItsPlaceAndBackspaceGoesBack() throws {
        let (tui, environment) = try make()
        let panel = HelpPanel(environment: environment)
        tui.present(panel)
        _ = frame(tui)
        panel.open("help:settings#data")
        #expect(panel.topic == .settings)
        let text = frame(tui)
        #expect(text.contains("Reattach databases from the last session"))
        // The page is scrolled to the heading: the first pane's lines are above it.
        #expect(panel.firstVisibleLine > 0)
        #expect(!text.contains("Check for updates automatically"))
        send(tui, KeyEvent(.backspace))
        #expect(panel.topic == .gettingStarted)
        // A web address is not opened: it is copied.
        panel.open("https://duckdb.org/docs")
        #expect(tui.clipboard == "https://duckdb.org/docs")
        #expect(frame(tui).contains("Copied the address"))
    }

    @Test func aPressOnALinkFollowsIt() throws {
        let (tui, environment) = try make()
        let panel = HelpPanel(environment: environment)
        tui.present(panel)
        let surface = { () -> Surface in TUI.shared = tui; return tui.makeFrame() }()
        // "Asking questions" as a link of the first page (not the topic of that name in the list at the left).
        var place: Point?
        for row in 0..<surface.height {
            let text = surface.text(row: row)
            guard let range = text.range(of: "See Asking questions") else { continue }
            // (No wide characters before it on that row: columns are characters.)
            place = Point(text.distance(from: text.startIndex, to: range.lowerBound) + 6, row)
        }
        let at = try #require(place)
        tui.send(MouseEvent(.down(.left), at: at))
        #expect(panel.topic == .asking)
    }

    @Test func typingSearchesAndEscClearsTheSearchFirst() throws {
        let (tui, environment) = try make()
        let panel = HelpPanel(environment: environment)
        tui.present(panel)
        _ = frame(tui)
        type(tui, "unpacked archives")
        let text = frame(tui)
        #expect(panel.topic == .files || panel.topic == .settings || panel.topic == .privacy)
        #expect(text.contains("Esc clears the search"))
        send(tui, KeyEvent(.enter))
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.count == 1)
        #expect(frame(tui).contains("Type to search"))
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.isEmpty)
        // A search that finds nothing says so.
        tui.present(HelpPanel(environment: environment))
        type(tui, "zzzzqqq")
        #expect(frame(tui).contains("Nothing has every word"))
    }

    // MARK: Settings

    @Test func theFirstRowOfTheFileDialogIsTheFolderAbove() throws {
        let (tui, _) = try make()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dux-dialog-\(UUID().uuidString)")
        let inner = root.appendingPathComponent("inner")
        try FileManager.default.createDirectory(at: inner, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("a\n1\n".utf8).write(to: inner.appendingPathComponent("ducks.csv"))
        try Data().write(to: root.appendingPathComponent("birds.duckdb"))

        var chosen: [URL]?
        let dialog = FileDialog(title: "Open", mode: .open(multiple: true, folders: true), start: inner.path, home: "/nowhere") { files, _ in chosen = files }
        TUI.shared = tui
        tui.present(dialog)
        var text = frame(tui)
        #expect(text.contains("../"))
        #expect(text.contains("the folder above"))
        #expect(text.contains("ducks.csv"))

        // Up before anything is chosen chooses nothing (not the last row). The first row down
        // from the field is "../", Up stays on it, and Return goes up.
        send(tui, KeyEvent(.up))
        send(tui, KeyEvent(.down), KeyEvent(.up), KeyEvent(.up), KeyEvent(.enter))
        #expect(chosen == nil)
        #expect(dialog.typedPath.hasSuffix("/" + root.lastPathComponent + "/"))
        text = frame(tui)
        #expect(text.contains("inner/"))
        #expect(text.contains("birds.duckdb"))
        #expect(!text.contains("ducks.csv"))

        // Into the folder again (the row under "../"), and up with Tab on "../".
        send(tui, KeyEvent(.down), KeyEvent(.down), KeyEvent(.enter))
        #expect(dialog.typedPath.hasSuffix("/inner/"))
        send(tui, KeyEvent(.down), KeyEvent(.tab))
        #expect(dialog.typedPath.hasSuffix("/" + root.lastPathComponent + "/"))

        // It cannot be ticked, and it is not there while a name is typed.
        send(tui, KeyEvent(.down), KeyEvent(.character(" "), .ctrl))
        #expect(!frame(tui).contains("✓"))
        send(tui, KeyEvent(.character("b")))
        text = frame(tui)
        #expect(!text.contains("the folder above"))
        #expect(text.contains("birds.duckdb"))
        // Typing ".." brings it back, chosen: Return goes up from here too.
        send(tui, KeyEvent(.backspace), KeyEvent(.character(".")), KeyEvent(.character(".")), KeyEvent(.enter))
        #expect(!dialog.typedPath.contains(root.lastPathComponent))

        // A file is still what Return answers with.
        send(tui, KeyEvent(.escape))
        #expect(chosen == [])
        let second = FileDialog(title: "Open", mode: .open(multiple: false, folders: false), start: root.path, home: "/nowhere") { files, _ in chosen = files }
        tui.present(second)
        for character in "bir" { send(tui, KeyEvent(.character(character))) }
        send(tui, KeyEvent(.enter))
        #expect(chosen?.map(\.lastPathComponent) == ["birds.duckdb"])

        // At the top there is no folder above.
        let top = FileDialog(title: "Open", mode: .open(multiple: false, folders: false), start: "/", home: "/nowhere") { _, _ in }
        tui.present(top)
        #expect(!frame(tui).contains("the folder above"))
        send(tui, KeyEvent(.escape))
    }

    @Test func aTickBoxOfSettingsChangesTheSettingAtOnce() throws {
        let (tui, environment) = try make()
        let panel = SettingsPanel(environment: environment, pane: .editor)
        tui.present(panel)
        let text = frame(tui)
        for title in SettingsPane.allCases.map(\.title) { #expect(text.contains(title)) }
        #expect(text.contains("[✓] Preview queries while typing"))
        #expect(text.contains("Preview remote files while typing:"))
        #expect(text.contains("Close brackets and quotes automatically"))
        #expect(environment.settings.livePreview)
        send(tui, KeyEvent(.character(" ")))
        #expect(!environment.settings.livePreview)
        #expect(frame(tui).contains("[ ] Preview queries while typing"))
        // The next line is a choice: → takes the one after.
        send(tui, KeyEvent(.down), KeyEvent(.right))
        #expect(environment.settings.previewRowLimit == 10_000)
        #expect(frame(tui).contains("10,000 rows"))
    }

    @Test func thePanesAreChosenByNumberAndByTabAndRemembered() throws {
        let (tui, environment) = try make()
        let panel = SettingsPanel(environment: environment, pane: .general)
        tui.present(panel)
        var text = frame(tui)
        #expect(text.contains("Appearance:"))
        #expect(text.contains("Confirm before closing a running session"))
        // The appearance is the first line: → goes from Terminal to Light.
        #expect(environment.appearance == .system)
        send(tui, KeyEvent(.right))
        #expect(environment.appearance == .light)
        send(tui, KeyEvent(.character("4")))
        #expect(panel.pane == .data)
        text = frame(tui)
        #expect(text.contains("Reattach databases from the last session"))
        #expect(text.contains("Keep previous results up to"))
        #expect(text.contains("Install core extensions automatically when a query needs them"))
        send(tui, KeyEvent(.enter))
        #expect(!environment.settings.reattachDatabases)
        send(tui, KeyEvent(.tab))
        #expect(panel.pane == .general)
        send(tui, KeyEvent(.tab, .shift))
        #expect(panel.pane == .data)
        #expect(SettingsPane.remembered(in: environment.defaults) == .data)
        send(tui, KeyEvent(.escape))
        // The next time it opens where it was.
        let again = SettingsPanel(environment: environment)
        #expect(again.pane == .data)
    }

    @Test func aChoiceOpensItsListAndTheHelpOpensAtThePane() throws {
        let (tui, environment) = try make()
        tui.present(SettingsPanel(environment: environment, pane: .editor))
        _ = frame(tui)
        // Format SQL is the sixth line of the pane.
        send(tui, KeyEvent(.down), KeyEvent(.down), KeyEvent(.down), KeyEvent(.down), KeyEvent(.down), KeyEvent(.enter))
        #expect(tui.modals.count == 2)
        let text = frame(tui)
        #expect(text.contains("When a statement ends (;)"))
        #expect(text.contains("Only with Format SQL"))
        send(tui, KeyEvent(.down), KeyEvent(.down), KeyEvent(.enter))
        #expect(tui.modals.count == 1)
        #expect(environment.settings.autoFormat == .onStatementEnd)
        send(tui, KeyEvent(.character("?")))
        #expect(tui.modals.count == 2)
        let help = try #require(tui.topModal as? HelpPanel)
        #expect(help.topic == .settings)
        #expect(frame(tui).contains("Preview queries while typing"))
    }

    @Test func theAskPaneHasTheModelsAndTheQueryLog() async throws {
        let (tui, environment) = try make()
        tui.present(SettingsPanel(environment: environment, pane: .ask))
        #expect(await wait(tui) { frame(tui).contains("Slide Rule 12B") })
        let text = frame(tui)
        #expect(text.contains("Hide the query log in Ask"))
        #expect(text.contains("Clear Unpacked Files"))
        #expect(text.contains("In use"))
        // Under the list of models: ↓ leaves it at its end.
        send(tui, KeyEvent(.down), KeyEvent(.down), KeyEvent(.down), KeyEvent(.character(" ")))
        #expect(environment.askSettings.hidesQueryLog)
    }

    // MARK: the models

    @Test func theListOfModelsSaysWhereEachIsAndUsesAnother() async throws {
        let (tui, environment) = try make()
        tui.present(ModelsPanel(environment: environment))
        #expect(await wait(tui) { frame(tui).contains("Slide Rule 12B") })
        var text = frame(tui)
        #expect(text.contains("Models"))
        #expect(text.contains("Abacus 4B"))
        #expect(text.contains("Recommended for this computer"))
        #expect(text.contains("In use"))
        #expect(text.contains("Below the recommended minimum: expect wrong answers"))
        #expect(text.contains("This computer has 16 GB of memory."))
        #expect(!text.contains("this Mac"))
        #expect(text.contains("Return: Download"))
        // The first model is not here: Return downloads it, and Return again uses it.
        let setup = try #require(environment.modelSetup)
        send(tui, KeyEvent(.enter))
        #expect(await wait(tui) { setup.rows.first?.state.isReady == true })
        text = frame(tui)
        #expect(text.contains("Return: Use"))
        send(tui, KeyEvent(.enter))
        #expect(environment.askSettings.chosenModel == "abacus-4b")
        // Delete asks first.
        send(tui, KeyEvent(.delete))
        #expect(tui.topModal is AlertModal)
        #expect(frame(tui).contains("Delete the model “Abacus 4B”?"))
        // Return presses Cancel there: the model stays.
        send(tui, KeyEvent(.enter))
        #expect(tui.topModal is ModelsPanel)
        #expect(setup.rows.first?.state.isReady == true)
        // Delete, and saying so, removes its file: it can be downloaded again.
        send(tui, KeyEvent(.delete), KeyEvent(.left), KeyEvent(.enter))
        #expect(await wait(tui) { setup.rows.first?.state == .notDownloaded })
        #expect(frame(tui).contains("Return: Download"))
        send(tui, KeyEvent(.character("?")))
        #expect((tui.topModal as? HelpPanel)?.topic == .model)
        send(tui, KeyEvent(.escape), KeyEvent(.escape))
        #expect(tui.modals.isEmpty)
    }

    // MARK: the extensions

    @Test func theExtensionsAreListedSearchedAndInstalled() async throws {
        let (tui, environment) = try make()
        let instance = try await environment.engine.open(.memory, options: InstanceOptions())
        TUI.shared = tui
        tui.present(ExtensionsPanel(environment: environment, instance: instance, databaseName: "memory"))
        #expect(await wait(tui) { frame(tui).contains("httpfs") })
        var text = frame(tui)
        #expect(text.contains("Extensions — memory"))
        #expect(text.contains("Built-in"))
        #expect(text.contains("Not installed"))
        type(tui, "excel")
        text = frame(tui)
        #expect(text.contains("excel"))
        #expect(!text.contains("httpfs"))
        #expect(text.contains("Return: Install"))
        send(tui, KeyEvent(.enter))
        #expect(await wait(tui) { frame(tui).contains("Loaded") })
        // Esc clears the search first, then closes.
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.count == 1)
        #expect(frame(tui).contains("httpfs"))
        send(tui, KeyEvent(.escape))
        #expect(tui.modals.isEmpty)
        await instance.close()
    }

    @Test func anExtensionThatAnErrorNamedIsOffered() async throws {
        let (tui, environment) = try make()
        let instance = try await environment.engine.open(.memory, options: InstanceOptions())
        TUI.shared = tui
        tui.present(ExtensionsPanel(environment: environment, instance: instance, databaseName: "memory", install: "inet"))
        #expect(await wait(tui) { tui.topModal is AlertModal })
        #expect(frame(tui).contains("Install the extension “inet”?"))
        send(tui, KeyEvent(.enter))
        #expect(await wait(tui) {
            let text = frame(tui)
            return text.split(separator: "\n").contains { $0.contains("inet") && $0.contains("Loaded") }
        })
        send(tui, KeyEvent(.escape))
        await instance.close()
    }
}
}
