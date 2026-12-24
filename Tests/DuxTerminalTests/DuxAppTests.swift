// The application without a terminal: frames are made and keys are sent, against the real
// engine, and what is on the frame is read as text.
import DuckDBEngine
import Foundation
import TerminalKit
import Testing
import Workbench
@testable import DuxTerminal

/// Every test that puts something on a screen: one after the other, because the screen
/// (`TUI.shared`) is one.
@MainActor
@Suite(.serialized) struct TerminalInterfaceTests {}

@MainActor
func eventually(_ what: String, seconds: Double = 10, _ condition: @MainActor () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while !condition() {
        if Date() > deadline {
            Issue.record("did not happen in \(seconds) s: \(what)")
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
}

extension TerminalInterfaceTests {
    @MainActor
    @Suite(.serialized) struct DuxAppTests {
        private func make(columns: Int = 140, rows: Int = 40) async throws -> (TUI, DuxApp) {
            var options = AppEnvironment.Options()
            options.ephemeral = true
            options.environment["DUX_RESOURCES"] = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Resources").path
            // (No model's helper: the window is the SQL editor, and nothing is looked for under the home folder.)
            options.environment["DUCKDB_APP_LLAMA_SERVER"] = "/nonexistent/llama-server"
            let environment = try AppEnvironment(options: options)
            let tui = TUI(device: nil, columns: columns, rows: rows)
            let app = DuxApp(environment: environment)
            tui.screen = app
            await app.launch(opening: [])
            try await eventually("the database opens") { app.window?.model.phase == .open }
            // (With a model on this machine a new window asks; these tests are about the SQL editor.)
            app.window?.show(.sql)
            return (tui, app)
        }

        private func type(_ text: String, into tui: TUI) {
            for character in text { tui.send(KeyEvent(.character(character))) }
        }

        private func finish(_ app: DuxApp) async {
            for window in app.windows { await window.close() }
        }

        @Test func theWindowHasItsMenusItsToolbarAndTheKeysAtTheBottom() async throws {
            let (tui, app) = try await make()
            let frame = tui.makeFrame().text
            #expect(frame.contains("dux  File  Edit  Query  View  DuckDB  Window  Help"))
            #expect(frame.contains("Scratch 1"))
            #expect(frame.contains("SQL  Terminal"))
            #expect(frame.contains("Ctrl+R Run"))
            #expect(frame.contains("Type a query"))
            await finish(app)
        }

        @Test func aQueryIsPreviewedWhileItIsTypedAndRunByItsKey() async throws {
            let (tui, app) = try await make()
            type("select 42 as answer, 'duck' as bird", into: tui)
            // Laid out while it was typed: the keywords in upper case.
            #expect(app.window?.editor?.text.hasPrefix("SELECT 42 AS answer") == true)
            try await eventually("the live preview") { tui.makeFrame().text.contains("Live preview") }
            var frame = tui.makeFrame().text
            #expect(frame.contains("answer"))
            #expect(frame.contains("duck"))
            #expect(frame.contains("Preview · 1 row · 2 columns"))
            tui.send(KeyEvent(.character("r"), .ctrl))
            try await eventually("the run") { tui.makeFrame().text.contains("Result of the run") }
            frame = tui.makeFrame().text
            #expect(frame.contains("Run · 1 row · 2 columns"))
            await finish(app)
        }

        @Test func aTableThatIsMadeAppearsInTheSidebarAndItsSummaryOpens() async throws {
            let (tui, app) = try await make()
            type("create table ducks as select range as id from range(7);", into: tui)
            tui.send(KeyEvent(.character("r"), .ctrl))
            try await eventually("the table in the sidebar") { tui.makeFrame().text.contains("▦ ducks") }
            app.window?.sidebar(app.window!.sidebar, summarize: ["memory", "main", "ducks"])
            try await eventually("the summary") { tui.makeFrame().text.contains("main.ducks") && tui.makeFrame().text.contains("7 rows") }
            await finish(app)
        }

        @Test func anErrorOfARunIsSaidInThePaneAndBesideItsLine() async throws {
            let (tui, app) = try await make()
            type("select * from nowhere", into: tui)
            tui.send(KeyEvent(.character("r"), .ctrl))
            // (No results area opens for an error alone, as in the Mac app: it is said by the statement.)
            try await eventually("the error") { tui.makeFrame().text.contains("Catalog Error") }
            let frame = tui.makeFrame().text
            #expect(frame.contains("✗ Catalog Error: Table with name nowhere does not exist!"))
            #expect(frame.contains("← Table with name nowhere does not exist!"))
            await finish(app)
        }

        @Test func theMenuBarOpensByItsKeyAndItsCommandsWork() async throws {
            let (tui, app) = try await make()
            tui.send(KeyEvent(.function(10)))
            var frame = tui.makeFrame().text
            #expect(frame.contains("New Database Window"))
            #expect(frame.contains("Ctrl+O"))
            tui.send(KeyEvent(.escape))
            #expect(tui.modals.isEmpty)
            // Ctrl+T: a second query tab.
            tui.send(KeyEvent(.character("t"), .ctrl))
            #expect(app.window?.model.tabs.count == 2)
            frame = tui.makeFrame().text
            #expect(frame.contains("Query 2"))
            await finish(app)
        }

        @Test func aClickOnAColumnsHeaderSortsTheResult() async throws {
            let (tui, app) = try await make()
            type("select * from (values (2, 'b'), (3, 'c'), (1, 'a')) t(n, s)", into: tui)
            try await eventually("the preview") { tui.makeFrame().text.contains("Live preview") }
            let surface = tui.makeFrame()
            // The header of the first column: the cell that holds "n" in the header row.
            var header: Point?
            for y in 0..<surface.height where header == nil {
                let row = surface.text(row: y)
                if row.contains("integer") || row.contains("int32") {
                    let above = Array(surface.text(row: y - 1))
                    if let x = above.firstIndex(of: "n") { header = Point(x, y - 1) }
                }
            }
            let point = try #require(header)
            tui.send(MouseEvent(.down(.left), at: point))
            tui.send(MouseEvent(.up(.left), at: point))
            try await eventually("the sorted rows") {
                let text = tui.makeFrame().text
                guard let a = text.range(of: "  a "), let c = text.range(of: "  c ") else { return false }
                return text.contains("▲") && a.lowerBound < c.lowerBound
            }
            await finish(app)
        }

        @Test func aClickOnADatabasesArrowClosesItAndAnotherOpensItAgain() async throws {
            let (tui, app) = try await make()
            type("create table ducks (a integer)", into: tui)
            tui.send(KeyEvent(.character("r"), .ctrl))
            try await eventually("the table in the sidebar") { tui.makeFrame().text.contains("▦ ducks") }
            // The arrow of the database's row (which stands for its only schema too).
            func arrow(_ symbol: Character) -> Point? {
                let surface = tui.makeFrame()
                for y in 0..<surface.height {
                    if let x = Array(surface.text(row: y)).firstIndex(of: symbol), x < 6 { return Point(x, y) }
                }
                return nil
            }
            let open = try #require(arrow("▾"))
            tui.send(MouseEvent(.down(.left), at: open))
            tui.send(MouseEvent(.up(.left), at: open))
            #expect(!tui.makeFrame().text.contains("▦ ducks"))
            let closed = try #require(arrow("▸"))
            #expect(closed == open)
            tui.send(MouseEvent(.down(.left), at: closed))
            tui.send(MouseEvent(.up(.left), at: closed))
            #expect(tui.makeFrame().text.contains("▦ ducks"))
            await finish(app)
        }

        @Test func theSummaryOfATableHasTheButtonsOfTheMacs() async throws {
            let (tui, app) = try await make()
            let window = try #require(app.window)
            type("create table ducks (name varchar, wingspan integer)", into: tui)
            tui.send(KeyEvent(.character("r"), .ctrl))
            try await eventually("the table in the sidebar") { tui.makeFrame().text.contains("▦ ducks") }
            /// Presses what is drawn with this text (the first place it is, from the top).
            func press(_ text: String, at offset: Int = 1) throws {
                let surface = tui.makeFrame()
                var place: Point?
                for y in 0..<surface.height where place == nil {
                    let row = surface.text(row: y)
                    if let range = row.range(of: text) { place = Point(row.distance(from: row.startIndex, to: range.lowerBound) + offset, y) }
                }
                let point = try #require(place, "nothing on screen reads \(text)")
                tui.send(MouseEvent(.down(.left), at: point))
                tui.send(MouseEvent(.up(.left), at: point))
            }
            // A click on the table's name: its summary, with the buttons under the name.
            try press("▦ ducks", at: 3)
            try await eventually("the summary") { window.model.isSummarySelected }
            let frame = tui.makeFrame().text
            #expect(frame.contains(" Query   Copy Name   Copy SELECT   Summarize "))
            #expect(frame.contains(" Keep "))

            try press(" Copy Name ")
            #expect(tui.clipboard == "ducks")
            try press(" Copy SELECT ")
            #expect(tui.clipboard.contains("name") && tui.clipboard.contains("wingspan") && tui.clipboard.contains("ducks"))

            // Summarize: a query tab that runs SUMMARIZE; the summary's tab stays.
            let before = window.model.tabs.count
            try press(" Summarize ")
            #expect(window.model.tabs.count == before + 1)
            #expect(window.model.selectedTab?.text.hasPrefix("SUMMARIZE ducks") == true)
            #expect(window.model.summaryTab != nil)
            try await eventually("the answer of SUMMARIZE") { tui.makeFrame().text.contains("approx_unique") }

            // Query: another query tab on the table, and the summary's tab is still there.
            window.model.selectSummary()
            try press(" Query   Copy Name ")     // (Not the menu of that name.)
            #expect(window.model.tabs.count == before + 2)
            #expect(!window.model.isSummarySelected)
            #expect(window.model.summaryTab != nil)

            // Keep: the summary's tab becomes a query tab.
            window.model.selectSummary()
            try press(" Keep ")
            #expect(window.model.summaryTab == nil)
            #expect(window.model.tabs.count == before + 3)
            await finish(app)
        }

        @Test func theMacAppsExecutableBesideTheProgramIsNotTakenForTheClient() throws {
            // A build folder on a Mac: "DuckDB" (the app) is there, and the volume answers to "duckdb" too.
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dux-client-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let app = folder.appendingPathComponent("DuckDB")
            try Data("#!/bin/sh\n".utf8).write(to: app)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: app.path)
            #expect(AppEnvironment.isProgram(atPath: app.path))
            #expect(!AppEnvironment.isProgram(atPath: folder.appendingPathComponent("duckdb").path))
            #expect(!AppEnvironment.isProgram(atPath: folder.appendingPathComponent("nothing").path))
        }

        @Test func insideTheMacAppThePartsAreTheApps() throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("dux-in-app-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let app = root.appendingPathComponent("dux.app")
            let helpers = app.appendingPathComponent("Contents/Helpers", isDirectory: true)
            try FileManager.default.createDirectory(at: helpers, withIntermediateDirectories: true)
            #expect(AppEnvironment.appBundle(holding: helpers)?.path == app.path)
            #expect(AppEnvironment.findResources(environment: [:], beside: helpers)?.path == app.appendingPathComponent("Contents/Resources").path)
            #expect(AppEnvironment.findResources(environment: ["DUX_RESOURCES": "/elsewhere"], beside: helpers)?.path == "/elsewhere")
            // A folder with everything beside the program (the archive for Linux) is no app.
            #expect(AppEnvironment.appBundle(holding: root) == nil && AppEnvironment.appBundle(holding: root.appendingPathComponent("Helpers")) == nil)
            try FileManager.default.createDirectory(at: root.appendingPathComponent("Help"), withIntermediateDirectories: true)
            #expect(AppEnvironment.findResources(environment: [:], beside: root)?.path == root.path)
        }

        @Test func aSecondWindowIsClosedFromTheFileMenuAndTheFirstIsInFrontAgain() async throws {
            let (tui, app) = try await make()
            let first = try #require(app.window)
            app.newDatabaseWindow()
            #expect(app.windows.count == 2)
            let second = try #require(app.window)
            #expect(second !== first)
            try await eventually("the second database opens") { second.model.phase == .open }
            // File > Close Window, where the Mac has it (the last of the menu).
            let file = try #require(app.menus().first { $0.title == "File" })
            let close = try #require(file.items.last)
            #expect(close.title == "Close Window")
            close.action?()
            #expect(app.windows.count == 1)
            #expect(app.window === first)
            #expect(tui.makeFrame().text.contains("Scratch 1"))
            await finish(app)
        }

        @Test func bracketsAndQuotesComeInPairsAndAreSteppedOverAlsoAfterTheLayoutMovedThem() async throws {
            let (tui, app) = try await make()
            type("select * from (values (2, 'b'), (3, 'c'), (1, 'a')) t(n, s)", into: tui)
            let text = app.window?.editor?.text ?? ""
            #expect(text.filter { $0 == "(" }.count == 5)
            #expect(text.filter { $0 == ")" }.count == 5)
            #expect(text.filter { $0 == "'" }.count == 6)
            #expect(app.environment.engine.syntax.syntaxError(in: text) == nil)
            await finish(app)
        }

        @Test func aSettingThatChangesIsTakenUpAtOnceAndPostingItDoesNotWait() async throws {
            // (The observers hear of it on the thread that posts. With the main queue named, posting waited for
            // that queue, and stood still wherever the main queue was not being served.)
            let (tui, app) = try await make()
            app.environment.appearance = .light
            #expect(tui.theme == .light)
            app.environment.appearance = .dark
            #expect(tui.theme == .dark)
            type("select 1", into: tui)
            let editor = try #require(app.window?.editor)
            app.environment.settings.autoClosePairs = false
            #expect(editor.autoClosesPairs == false)
            app.environment.settings.keywordCase = .lower
            #expect(editor.formatOptions.keywordCase == .lower)
            await finish(app)
        }

        @Test func theHelpOpensWithItsKeyAndWritesTheKeysOfThisProgram() async throws {
            let (tui, app) = try await make()
            tui.send(KeyEvent(.function(1)))
            let frame = tui.makeFrame().text
            #expect(frame.contains("Getting started"))
            #expect(frame.contains("Keyboard shortcuts"))
            tui.send(KeyEvent(.escape))
            await finish(app)
        }
    }
}
