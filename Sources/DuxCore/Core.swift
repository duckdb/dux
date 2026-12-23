// What is behind the window of dux for Windows: one database, opened through the engine in this process, the
// window's models (the same ones the Mac app's window has: query tabs, runs, the conversation), the assistant,
// and Terminal mode. The window asks with commands (JSON in, JSON out) and is told with events that something
// changed; it then asks for the state and shows it. Everything here runs on the main actor, which is the
// window's own thread.
#if os(Windows)
import Assistant
import AssistantLlama
import ClientIdentity
import DuckDBEngine
import Foundation
import VegaLite
import WinSDK
import Workbench

public typealias DuxEventCallback = @convention(c) (UnsafePointer<CChar>?) -> Void

@MainActor
final class Core {
    static var shared: Core?
    static let appName = "dux"

    private let callback: DuxEventCallback?
    let engine: LocalEngine
    let model: DatabaseWindowModel
    /// The SQL editor's side (Editing.swift).
    let editing = Editing()
    let home: String
    let environment: [String: String]
    let options: InstanceOptions
    let scratch: URL
    var runtime: LlamaRuntime?
    var unavailable: String? = "Looking for a model…"
    var setup: ModelSetupModel?
    /// The id of the model that answers.
    var answering: String?
    var mode = "sql"
    private var machine = ModeMachine(.editor)
    private var terminal: TerminalSession?
    private var terminalBanner = ""
    private var terminalSize = (columns: 100, rows: 30)
    private var stateChanged = false
    private var terminalChanged = false
    private var chartNumber = 0
    private var closing = false
    /// (For the files beside this one: AskCore.swift, SidebarCore.swift.)
    let chips = AskChipDetails()
    /// The panels of the maps of an answer's results, by the result's id, and the number of the last one (AskCore.swift).
    var askMapPanels: [String: AskMapPanel] = [:]
    var askMapNumber = 0
    var sample: AskSample?
    var scripted: ScriptedAsk?
    var sidebar = SidebarCore()
    /// (For AroundCore.swift: why the last model file could not be imported, and whether DuckDB runs in the terminal.)
    var importProblem: String?
    var terminalIsRunning: Bool { terminal?.isRunning ?? false }
    /// (For SessionCore.swift: this window's part of the session, a save that is under way, and the answers to the
    /// questions before the window closes.)
    let session: SessionCore
    var saving: String?
    var closeAnswers: Set<String> = []
    var closeChoice: SessionSnapshot.CloseChoice?
    /// The result grids (GridCore.swift).
    lazy var grids = GridCore(core: self)
    lazy var maps = MapPanels(scratch: scratch, environment: environment) { [weak self] event in self?.emit(event) }
    /// The Execution side of a result (TraceCore.swift).
    lazy var traces = TraceCore(core: self)
    /// The Column Explorer beside the editor's result (ExplorerCore.swift).
    lazy var explorer = ExplorerCore(core: self)
    /// The load of the app itself, for the bars in the status line and under Ask's input (LoadCore.swift).
    lazy var load = LoadCore(environment: environment)

    init(arguments: [String], callback: DuxEventCallback?) throws {
        self.callback = callback
        // (The app's version, for the name DuckDB gives to servers: the window states it, a library has none.)
        if let stated = arguments.first(where: { $0.hasPrefix("--dux-version=") }) { UserAgent.version = String(stated.dropFirst("--dux-version=".count)) }
        home = FileManager.default.homeDirectoryForCurrentUser.path
        environment = ProcessInfo.processInfo.environment
        let support = LlamaRuntime.supportDirectory(home: home, environment: environment)
        scratch = support.appendingPathComponent("Cache/Window-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
        engine = try LocalEngine(configuration: .init(resultStoreDirectory: scratch.appendingPathComponent("Results", isDirectory: true),
                                                       scratchDirectory: SessionCore.scratchDirectory(home: home, environment: environment)))
        var options = InstanceOptions()
        // DuckDB's library for Windows has no httpfs and no full-text search in it: the build puts them beside the program.
        if let installed = LlamaRuntime.installedExtensions(environment: environment) { options.extensionDirectory = installed }
        // (Settings > Data: whether DuckDB installs a core extension by itself. A window takes it as it is when it opens.)
        options.autoinstallExtensions = Core.outline.workbench.autoinstallExtensions
        // What this program is: a new window, one on a database file, or one that comes back (SessionCore.swift).
        let begun = SessionCore.begin(arguments: arguments, home: home, environment: environment, engine: engine)
        session = begun.session
        options.readOnly = begun.readOnly
        self.options = options
        let launch = begun.launch
        model = DatabaseWindowModel(engine: engine, location: begun.location, options: options, store: session.tabs, key: session.key)
        model.scratchNumber = begun.scratchNumber
        model.reattachesDatabases = Core.outline.workbench.reattachDatabases
        // (Text is written a moment after it changed, as the Mac's windows do with a session store.)
        model.saveDelay = 0.1
        if model.tabs.isEmpty { _ = model.newTab() }
        if session.window.mode != WindowMode.terminal.rawValue, session.window.surface == WorkSurface.ask.rawValue { mode = "ask" }
        model.onTabChange = { [weak self] tab, change in
            if change != .text {
                self?.editing.tabChanged(tab)
                self?.changed()
            }
        }
        model.onStatementFinished = { [weak self] tab, statement, succeeded in self?.editing.executed(tab, statement, succeeded) }
        model.onTabsChange = { [weak self] in
            guard let self else { return }
            self.editing.forget(except: self.model.tabs)
            self.changed()
        }
        model.onPhaseChange = { [weak self] in self?.changed() }
        model.forEveryConversation { [weak self] conversation in conversation.onChange = { _ in self?.changed() } }
        model.onConversationsChange = { [weak self] in self?.changed() }
        model.onCatalogChange = { [weak self] in self?.editing.catalogChanged(); self?.catalogChanged() }
        model.summary.onChange = { [weak self] in self?.changed() }
        applyResultBudget()
        sample = AskSample.penguins(resources: Bundle.main.executableURL?.deletingLastPathComponent(), environment: environment)
        // (What the window was in when it was last there; nothing for a new one. Asked now: the state is written
        // with the mode of the moment as soon as something changes.)
        let kept = session.window.mode
        Task { @MainActor in
            if let missing = begun.missingFile {
                // (A database file that is gone is never made anew in its place.)
                model.fail(FileWords.notWhereItWas(name: missing))
            } else {
                do {
                    try await model.open()
                    if case .file(let file) = model.location, model.scratchNumber == nil { noteOpened(file) }
                } catch { Log.line("open failed: \(error)") }
            }
            await prepareAsking()
            let rest = launch.files + launch.missing
            if !rest.isEmpty { _ = open(rest) }
            // (File > New Terminal Window, Settings > General > New windows, and a window that was in its terminal.)
            if launch.terminal || kept == WindowMode.terminal.rawValue || (kept == nil && rest.isEmpty && Core.outline.workbench.defaultMode == .terminal) { switchMode(to: "terminal") }
            changed()
            await sweepScratchFiles()
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            session.settled()
        }
    }

    // MARK: telling the window

    func emit(_ event: [String: Any]) {
        guard let callback, let data = try? JSONSerialization.data(withJSONObject: event), let text = String(data: data, encoding: .utf8) else { return }
        text.withCString { callback($0) }
    }

    func changed() { stateChanged = true }

    /// What changed since the last time is told once (called after the main queue's work has run).
    func flush() {
        sidebarTick()
        grids.flush()
        explorer.flush()
        if stateChanged {
            stateChanged = false
            // (Foundation on Windows writes the preferences when it is told to, not when the program ends.)
            Preferences.keep()
            if !closing {
                let holds = CloseDecision.holdsTables(catalogShows: model.hasTables, isOpen: model.phase == .open, lastKnown: session.window.hasTables ?? false)
                session.sync { window in
                    window.mode = (self.mode == "terminal" ? WindowMode.terminal : WindowMode.editor).rawValue
                    if self.mode != "terminal" { window.surface = self.mode }
                    window.hasTables = holds ? true : nil
                }
            }
            emit(["event": "state"])
        }
        if editing.popupsChanged {
            editing.popupsChanged = false
            emit(["event": "editor"])
        }
        if terminalChanged {
            terminalChanged = false
            emit(["event": "terminal"])
        }
    }

    // MARK: asking

    private func prepareAsking() async {
        // (For pictures and checks: the answers are played from a file, the statements in them are run. ScriptedAsk.swift.)
        if let scripted = ScriptedAsk(environment: environment) {
            self.scripted = scripted
            let entry = scripted.entry
            // (The documentation is the real one beside the program: what a played answer cites is read from it.)
            let knowledge = documentation()
            model.forEveryConversation { [home] conversation in
                conversation.assistant = scripted.assistant
                conversation.usesToolSession = true
                conversation.model = { entry }
                conversation.homeDirectory = home
                if let knowledge { conversation.knowledge = knowledge }
            }
            unavailable = nil
            return
        }
        guard let runtime = LlamaRuntime.make(home: home, environment: environment) else {
            unavailable = "Ask is not available in this build: the model's helper program (\(LlamaRuntime.helperName)) is missing from the app's folder.\n\nSQL and Terminal work without it."
            return
        }
        self.runtime = runtime
        // The models of this computer and their downloads: the same model the Mac app's set-up has.
        let listed = ScriptedModels.library(directory: runtime.library.directory, environment: environment) ?? runtime.library
        let setup = ModelSetupModel(library: listed, settings: AskSettings(store: Preferences.store))
        self.setup = setup
        setup.onChange = { [weak self] in self?.modelsChanged() }
        setup.start()
        // Where the model computes, behind "In use" in the list: as the helper says it once it has loaded the
        // model, and until then (and after it has stopped) what is expected, said as an expectation.
        setup.expectation = LlamaRuntime.expectation(home: home, environment: environment)
        // The advice about the models (which one is recommended, which will be slow) goes by the same finding:
        // a first loading that shows a graphics card in use, or a later one that shows none, changes it at once.
        let learning = listed
        runtime.assistant.helper.onAcceleration { [weak setup, weak learning, home, environment] found in
            if found != nil { learning?.learn(compute: LlamaRuntime.compute(home: home, environment: environment)) }
            Task { @MainActor in setup?.runs(on: found?.words, again: found?.expected()) }
        }
    }

    /// The documentation beside the program (the pack the build makes), which the model looks things up in and an
    /// answer's sources are read from; `nil` in a copy without it.
    private func documentation() -> KnowledgePack? {
        var packOptions = InstanceOptions()
        packOptions.extensionDirectory = options.extensionDirectory
        return LlamaRuntime.docsPack(environment: environment).map { KnowledgePack(engine: engine, file: $0, options: packOptions) }
    }

    /// The model that answers is the chosen one that is ready; with none, Ask shows the models that can be downloaded.
    private func modelsChanged() {
        guard let setup, setup.isLoaded, let runtime else { return }
        if let entry = setup.activeModel {
            if answering != entry.id {
                answering = entry.id
                let knowledge = documentation()
                model.forEveryConversation { [home] conversation in
                    conversation.assistant = runtime.assistant
                    conversation.model = { entry }
                    conversation.homeDirectory = home
                    if let knowledge { conversation.knowledge = knowledge }
                }
                Log.line("model: \(entry.name)")
            }
            unavailable = nil
        } else if answering == nil {
            unavailable = "Asking needs a model on this computer. It is downloaded once and then runs here: no question and no data leave this computer.\n\nSQL and Terminal work without it."
        }
        changed()
    }

    static func here(_ text: String) -> String { text.replacingOccurrences(of: "this Mac’s", with: "this computer’s").replacingOccurrences(of: "this Mac", with: "this computer").replacingOccurrences(of: "for a Mac ", with: "for a computer ").replacingOccurrences(of: "This Mac", with: "This computer") }

    /// The models as the window lists them while none answers, or while one downloads.
    func modelsState() -> [[String: Any]]? {
        guard let setup, setup.isLoaded, setup.activeModel == nil || setup.downloading != nil else { return nil }
        return setup.rows.filter { !$0.entry.isImported }.map { row in
            var kind = "none"
            switch row.state {
            case .notDownloaded: kind = "none"
            case .downloading(_, _, let paused): kind = paused ? "paused" : "downloading"
            case .verifying: kind = "verifying"
            case .ready: kind = "ready"
            case .failed: kind = "failed"
            }
            return ["id": row.id, "name": row.entry.name, "summary": Core.here(row.summary), "facts": row.facts, "origin": row.origin ?? "",
                    "status": Core.here(row.status), "state": kind, "fraction": row.state.fraction ?? 0, "recommended": row.isRecommended, "fits": row.fits]
        }
    }

    // MARK: the state

    func key(_ handle: ResultHandle) -> String { String(UInt(bitPattern: ObjectIdentifier(handle).hashValue), radix: 36) }

    func describe(_ slot: ResultSlot) -> [String: Any] {
        let handle = slot.current
        let columns: [[String: Any]] = handle.columns.enumerated().map { index, column in
            let indicator = slot.sort.indicator(for: index)
            return ["name": column.name, "type": column.typeName, "right": column.alignment == .trailing,
                    "sort": indicator == .ascending ? "ascending" : indicator == .descending ? "descending" : ""]
        }
        return ["key": key(handle), "columns": columns, "rowCount": handle.rowCount, "complete": handle.isComplete]
    }

    /// Said after the reason why a statement is not previewed, while the rows of an earlier preview are still shown.
    static let olderRows = "The rows are those of the last preview"

    private func sqlState() -> [String: Any] {
        guard let tab = model.selectedTab else { return ["body": "empty", "status": ""] }
        let pane = tab.paneState()
        var state: [String: Any] = ["running": pane.isRunning]
        state["execution"] = traces.brief(tab, pane)
        var status = pane.status
        if let banner = pane.banner, !banner.isEmpty { status += status.isEmpty ? banner : "  ·  " + banner }
        if case .failed(let why) = model.phase { status = why }
        if model.phase == .opening { status = "Opening the database…" }
        // The editor's own line about the preview: what it waits for, why there is none.
        // (Not over the result of a run of this very text: "not previewed, Ctrl+Enter to run" under "Table created".)
        if let note = editing.note(of: tab), !pane.isRunning, !tab.showsTheRunOfItsText { status = note }
        if let note = editing.note, !pane.isRunning { status = note }
        // (The bar that asks about a remote file was answered "Not Now": the line no longer points at it.)
        if !pane.isRunning, tab.consentDeclined, case .notPreviewable(let refusal) = tab.previewNote, case .remoteNeedsConsent = refusal { status = Words.refusal(refusal) }
        // The statement as it is now is not previewed (it changes something, the preview is paused, statements above it
        // have not been run): the rows that are there are those of the last preview. They say so, and are dimmed as
        // they are while a newer text is being previewed.
        var older = false
        if !pane.isRunning, case .grid = pane.body, pane.source == .preview, !pane.isHistorical {
            switch tab.previewNote {
            case .paused, .notPreviewable: older = true
            default: older = editing.pendingRun(of: tab) != nil
            }
        }
        if older { status += (status.isEmpty ? "" : "  ·  ") + Core.olderRows }
        state["status"] = Core.keys(status)
        if let preview = editing.preview(of: tab) { state["preview"] = preview }
        // (A query reads a remote file and remote previews ask first: the bar that asks, with what it says.)
        if !pane.isRunning, pane.remoteConsent != nil, let asks = pane.banner { state["consent"] = asks }
        state["dimmed"] = pane.isDimmed || older
        state["older"] = older
        if let pending = editing.pendingRun(of: tab), !pane.isRunning { state["pendingRun"] = pending.title }
        switch pane.body {
        case .empty:
            state["body"] = "empty"
            state["message"] = "Write a statement and press Run (Ctrl+Enter) to see its result here."
        case .grid(let slot):
            state["body"] = "grid"
            state["result"] = describe(slot)
        case .message(let text):
            state["body"] = "message"
            state["message"] = Core.keys(text)
        case .error(let error):
            state["body"] = "error"
            state["errorTitle"] = error.title
            state["message"] = error.message
        case .running:
            state["body"] = "running"
            state["message"] = "Running…"
        }
        return state
    }

    /// - Parameter textHave: the name of the text the window has (`textId`); the text itself is in the state
    ///   only when it is another one (`nil`: always): a long script is not sent with every change of the state.
    func state(textHave: String? = nil) -> [String: Any] {
        var phase = "closed"
        switch model.phase {
        case .open: phase = "open"
        case .opening: phase = "opening"
        case .suspended: phase = "suspended"
        case .failed: phase = "failed"
        default: break
        }
        let name = model.title
        // (The editor's session first: it is what says whether the text was set behind the editor.)
        var textId = ""
        if let tab = model.selectedTab {
            _ = editing.session(of: tab, syntax: engine.syntax)
            textId = editing.textId(of: tab)
        }
        var state: [String: Any] = ["textId": textId]
        if textHave == nil || (textHave != "-" && textHave != textId) { state["text"] = model.selectedTab?.text ?? "" }
        state.merge(["app": Core.appName, "title": name, "windowTitle": mode == "terminal" ? "\(name) — Terminal — \(Core.appName)" : "\(name) — \(Core.appName)",
                "subtitle": model.subtitle(homeDirectory: home).replacingOccurrences(of: "/", with: "\\"),
                "mode": mode, "switching": machine.isSwitching, "phase": phase, "engine": engine.libraryVersion,
                "tabs": model.tabs.map { ["id": $0.id.uuidString, "title": $0.title] }, "selected": model.selectedIndex,
                "tabId": model.selectedTab?.id.uuidString ?? "",
                "sql": sqlState(), "ask": askState(), "sidebar": sidebarState(), "summary": summaryState(),
                "editor": editing.state(hasFormatter: true), "around": aroundState(), "files": filesState(), "explorer": explorer.state(),
                "terminal": ["running": terminal?.isRunning ?? false, "banner": terminalBanner]]) { _, new in new }
        return state
    }

    // MARK: commands

    func slot(of target: String) -> ResultSlot? {
        if target.hasPrefix("ask:") { return model.ask.slot(for: String(target.dropFirst(4))) }
        if target == "summary" { return model.summary.rows }
        return model.selectedTab?.visibleSlot
    }

    func call(_ command: [String: Any]) -> [String: Any] {
        let name = command["cmd"] as? String ?? ""
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        switch name {
        case "state":
            return state(textHave: command["textHave"] as? String ?? "-")
        case "setText":
            model.selectedTab?.text = text("text").replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        case "run":
            guard let tab = model.selectedTab else { break }
            if tab.isRunning { tab.cancelRun() } else {
                let statements = engine.syntax.statements(in: tab.text)
                if !statements.isEmpty { tab.run(statements) }
            }
            changed()
        case "newTab":
            newTab(text: text("text"), title: command["title"] as? String, run: flag("run"))
        case "closeTab":
            if model.tabs.count > 1 { _ = model.closeTab(at: command["index"] == nil ? model.selectedIndex : number("index")) }
            changed()
        case "selectTab":
            model.select(number("index"))
            changed()
        case "rows":
            rows(target: text("target"), key: text("key"), offset: number("offset"), count: max(1, number("count")))
        case "sort":
            guard let slot = slot(of: text("target")) else { break }
            let column = number("column")
            Task { @MainActor in
                await slot.toggleSort(column: column)
                await slot.waitForView()
                changed()
            }
        case "chart":
            chart(target: text("target"), width: Double(number("width")), height: Double(number("height")),
                  scale: (command["scale"] as? NSNumber)?.doubleValue ?? 1, dark: flag("dark"))
        case "ask":
            // (While a question is being worked on, what is sent waits its turn; Return in the empty field sends what was held.)
            let question = text("text").trimmingCharacters(in: .whitespacesAndNewlines)
            guard unavailable == nil, model.ask.assistant != nil else { return ["asked": false] }
            if question.isEmpty {
                guard model.ask.queueWaitsForThePerson else { return ["asked": false] }
                model.ask.sendQueued()
            } else {
                model.ask.ask(question)
            }
            changed()
            return ["asked": true]
        case "modelDownload": setup?.download(text("id"))
        case "modelPause": setup?.pause(text("id"))
        case "askCancel":
            model.ask.cancel()
            changed()
        case "open":
            return open((command["paths"] as? [String] ?? []).map { URL(fileURLWithPath: $0) })
        case "newWindow":
            launch(with: [])
        case "modeQuestion":
            let question = modeQuestion(to: text("to"))
            guard question != .none else { return [:] }
            return ["title": question.title, "text": question.text, "confirm": question.confirmButton]
        case "switchMode":
            switchMode(to: text("to"))
        case "terminalSize":
            terminalSize = (max(20, number("columns")), max(4, number("rows")))
            terminal?.resize(columns: terminalSize.columns, rows: terminalSize.rows)
        case "terminalType":
            terminal?.type(text("text"))
        case "terminalKey":
            terminal?.key(text("key"), control: flag("control"))
        case "terminalClear":
            terminal?.clear()
        case "terminalScreen":
            return terminal?.screen(dark: flag("dark")) ?? ["columns": 0, "rows": 0, "lines": [] as [Any], "running": false]
        case "close":
            close()
        default:
            if let answer = askCommand(name, command) ?? sidebarCommand(name, command) ?? aroundCommand(name, command) ?? filesCommand(name, command) ?? grids.command(name, command) ?? historyCommand(name, command) ?? maps.command(name, command) ?? traces.command(name, command) ?? explorer.command(name, command) ?? loadCommand(name, command) { return answer }
            return editorCall(name, command) ?? ["error": "unknown command \(name)"]
        }
        return [:]
    }

    func newTab(text: String, title: String?, run: Bool) {
        let tab = model.newTab(text: text, title: title)
        if run {
            let statements = engine.syntax.statements(in: tab.text)
            if !statements.isEmpty { tab.run(statements) }
        }
        changed()
    }

    /// A page of a result's rows, as the grid scrolls: it arrives as an event.
    private func rows(target: String, key wanted: String, offset: Int, count: Int) {
        guard let slot = slot(of: target) else { return }
        let handle = slot.current
        guard key(handle) == wanted else { return }
        Task { @MainActor in
            guard let page = try? await handle.page(offset: offset, count: count) else { return }
            // (In an answer a floating-point number is shown without what binary arithmetic left over; the editor's
            // grid shows what the engine writes, as DuckDB's own client does.)
            let rounded: Set<Int> = target.hasPrefix("ask:")
                ? Set(handle.columns.enumerated().filter { ["DOUBLE", "FLOAT"].contains($0.element.typeName.uppercased()) }.map(\.offset)) : []
            var rows: [[Any]] = []
            for row in 0..<page.rowCount {
                rows.append((0..<page.columnCount).map { column -> Any in
                    guard var text = page.text(row: row, column: column) else { return NSNull() }
                    // (One line a cell: a value with line breaks is shown on one.)
                    if text.contains("\n") || text.contains("\r") { text = text.replacingOccurrences(of: "\r\n", with: " ⏎ ").replacingOccurrences(of: "\n", with: " ⏎ ").replacingOccurrences(of: "\r", with: " ") }
                    return rounded.contains(column) ? AskCharts.shownDouble(text) : text
                })
            }
            emit(["event": "rows", "target": target, "key": wanted, "offset": page.offset, "rows": rows])
        }
    }

    /// The shown result as a chart: compiled for the size the window has for it and drawn into a picture.
    private func chart(target: String, width: Double, height: Double, scale: Double, dark: Bool) {
        guard let slot = slot(of: target), width > 40, height > 40 else { return }
        let handle = slot.current
        let wanted = key(handle)
        let asked = askBlock(of: target)
        let block = asked?.block
        let sql = block?.sql ?? model.selectedTab?.text
        let question = asked?.question
        chartNumber += 1
        let file = scratch.appendingPathComponent("chart-\(chartNumber).png")
        Task { @MainActor in
            var event: [String: Any] = ["event": "chart", "target": target, "key": wanted]
            do {
                let table = try await AskCharts.table(of: handle)
                var spec: String?
                if let kept = block?.chart, !AskCharts.isAuto(kept.spec) { spec = kept.spec } else { spec = AskCharts.choose(for: table, sql: sql, question: question)?.json }
                guard let spec else {
                    event["note"] = "There is no chart for this result: it needs a column of numbers, and something to set them against."
                    emit(event)
                    return
                }
                var options = ChartOptions()
                options.measurer = GdiTextMeasurer()
                var theme = ChartTheme.duckdb(dark: dark)
                if dark {
                    theme.text = "#ffffff"
                    theme.axis = "#9a9a9a"
                    theme.grid = "#3d3d3d"
                }
                options.theme = theme
                options.containerWidth = width
                options.containerHeight = height
                options.labelSeparation = 10
                options.maxRows = AskCharts.maxRows
                let scene = try Chart.compile(json: spec, data: table, options: options)
                try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
                guard GdiSceneRenderer().png(scene, scale: scale, to: file) else {
                    event["note"] = "This chart could not be drawn."
                    emit(event)
                    return
                }
                event["file"] = file.path.replacingOccurrences(of: "/", with: "\\")
                event["width"] = scene.width
                event["height"] = scene.height
                event["summary"] = AskCharts.line(id: block?.id ?? "chart", scene: scene)
            } catch {
                event["note"] = "This chart could not be drawn: \(error.localizedDescription)"
            }
            emit(event)
        }
    }

    // MARK: opening

    /// Another window: another one of this program, with the files it is to open.
    func launch(with arguments: [String]) {
        SessionCore.start(arguments)
    }

    /// Files that were opened with the app: dropped on the window, chosen in Open, or named when it was started.
    func open(_ urls: [URL]) -> [String: Any] {
        let plan = OpenPlan(urls)
        // What is not there any more leaves the recent files, and is said (the Mac's words).
        if !plan.missing.isEmpty {
            Preferences.fresh()
            let gone = Set(plan.missing.map(\.path))
            Core.outline.workbench.recentDatabases.removeAll { gone.contains($0) }
            let shown = plan.missing.map { $0.path.replacingOccurrences(of: "/", with: "\\") }
            emit(["event": "alert", "title": shown.count == 1 ? "“\(plan.missing[0].lastPathComponent)” could not be found" : "\(shown.count) items could not be found",
                  "text": shown.count == 1 ? "There is nothing at \(shown[0]) any more." : shown.joined(separator: "\n")])
        }
        for database in plan.databases {
            // A database has a window of its own (one that is open comes forward); a window that has nothing yet
            // becomes that one.
            let key = TabStore.key(forFile: database)
            let nothingYet = session.window.database.kind == .memory && !model.hasTables && !model.hasText && !model.conversations.contains { !$0.turns.isEmpty }
            if nothingYet, model.phase == .open, saving == nil, plan.databases.count == 1, plan.queries.isEmpty, plan.forAsk.isEmpty,
               key != session.key, !LiveWindow.isHeld(session.sessions.directory(for: key)) {
                Task { @MainActor in
                    await model.suspendForRelocation()
                    guard session.move(toFile: database) else { try? await model.resume(); return }
                    model.relocate(to: database)
                    do {
                        try await model.open()
                        noteOpened(database)
                    } catch { Log.line("open failed: \(error)") }
                    changed()
                }
            } else if key != session.key {
                launch(with: [database.path])
            }
        }
        guard !plan.queries.isEmpty || !plan.forAsk.isEmpty else { return ["missing": plan.missing.map(\.path)] }
        if mode == "terminal" { switchMode(to: "sql") }
        for file in plan.queries {
            // (Read whole, so only when it is text and of a size an editor is for: QueryFile.)
            switch QueryFile.read(file) {
            case .success(let text):
                newTab(text: text.replacingOccurrences(of: "\r\n", with: "\n"), title: file.lastPathComponent, run: false)
                noteOpened(file)
                mode = "sql"
            case .failure(let refusal):
                emit(["event": "alert", "title": "“\(file.lastPathComponent)” could not be opened", "text": refusal.text])
            }
        }
        for item in plan.forAsk { noteOpened(item) }
        if !plan.forAsk.isEmpty {
            switch OpenPlan.askRoute(hasWindow: true, inTerminal: false, showsAsk: mode == "ask", canAsk: unavailable == nil && model.ask.assistant != nil) {
            case .conversation:
                model.ask.investigate(plan.forAsk)
            case .queryTabs, .newWindow:
                mode = "sql"
                for item in plan.forAsk {
                    var isDirectory: ObjCBool = false
                    let isFolder = FileManager.default.fileExists(atPath: item.path, isDirectory: &isDirectory) && isDirectory.boolValue
                    newTab(text: OpenPlan.query(for: item, isFolder: isFolder), title: item.lastPathComponent, run: true)
                }
            }
        }
        changed()
        return ["missing": plan.missing.map(\.path)]
    }

    // MARK: modes

    private func modeQuestion(to target: String) -> ModeSwitch.Question {
        let from: WindowMode = mode == "terminal" ? .terminal : .editor
        let to: WindowMode = target == "terminal" ? .terminal : .editor
        return ModeSwitch.question(from: from, to: to, runningQueries: model.runningCount, terminalIsRunning: terminal?.isRunning ?? false,
                                   confirmClose: Core.outline.app.confirmClose, handsOver: model.handsOverToTerminal)
    }

    /// DuckDB's command line client: beside this program, as the build puts it.
    private var client: URL? {
        var candidates: [URL] = []
        if let path = environment["DUCKDB_APP_CLIENT"], !path.isEmpty { candidates.append(URL(fileURLWithPath: path)) }
        if let folder = Bundle.main.executableURL?.deletingLastPathComponent() { candidates.append(folder.appendingPathComponent("duckdb.exe")) }
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    private static func quoted(_ argument: String) -> String {
        guard argument.contains(" ") || argument.contains("\t") || argument.isEmpty else { return argument }
        return "\"" + argument.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    func switchMode(to target: String) {
        guard target != mode, ["ask", "sql", "terminal"].contains(target), !machine.isSwitching else { return }
        let from: WindowMode = mode == "terminal" ? .terminal : .editor
        let to: WindowMode = target == "terminal" ? .terminal : .editor
        guard from != to else {
            mode = target
            changed()
            return
        }
        guard machine.begin(to) else { return }
        changed()
        Task { @MainActor [self] in
            if to == .terminal {
                // A database file goes to the client: the editor's instance closes first. One in memory stays.
                await model.suspend()
                terminalBanner = ModeSwitch.banner(for: model.location) ?? ""
                let session = TerminalSession(columns: terminalSize.columns, rows: terminalSize.rows)
                session.onChange = { [weak self] in self?.terminalChanged = true }
                terminal = session
                if let client {
                    let arguments = ModeSwitch.clientArguments(for: model.location, readOnly: model.options.readOnly)
                    let line = ([client.path] + arguments).map { Core.quoted($0.replacingOccurrences(of: "/", with: "\\")) }.joined(separator: " ")
                    session.start(commandLine: line, directory: home)
                } else {
                    session.say("DuckDB's command line client (duckdb.exe) is not beside this program.\r\n")
                }
                mode = "terminal"
            } else {
                terminal?.end()
                terminal = nil
                try? await model.resume()
                mode = target
            }
            machine.finish(success: true)
            terminalChanged = true
            changed()
        }
    }

    // MARK: the end

    private func close() {
        guard !closing else { return }
        closing = true
        Preferences.keep()
        terminal?.end()
        terminal = nil
        let choice = closingChoice()
        Task { @MainActor in
            await model.close()
            // What becomes of the window in the session: kept for later, discarded, or back the next time.
            for file in session.end(choice) { try? await engine.removeScratchDatabase(URL(fileURLWithPath: file)) }
            await runtime?.assistant.helper.stop()
            try? FileManager.default.removeItem(at: scratch)
            emit(["event": "closed"])
        }
    }
}

/// A line for the log that `DUX_LOG` names.
enum Log {
    static let file: FileHandle? = {
        guard let path = ProcessInfo.processInfo.environment["DUX_LOG"], !path.isEmpty else { return nil }
        // (Every window is a program of its own: each adds its lines to the one file. Whether this one made the
        // file is not asked: the next line says whether there is one to write to.)
        if !FileManager.default.fileExists(atPath: path) { _ = FileManager.default.createFile(atPath: path, contents: nil) }
        let handle = FileHandle(forWritingAtPath: path)
        handle?.seekToEndOfFile()
        return handle
    }()
    static func line(_ text: String) {
        guard let file else { return }
        file.write(Data((text + "\n").utf8))
    }
}
#endif
