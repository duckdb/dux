// One database window: the toolbar with the switch between Ask, SQL and Terminal, and under
// it what the mode shows. In SQL: the sidebar, the query tabs with the editor, and the
// results. The window's state is Workbench's `DatabaseWindowModel`, as in the Mac app
// (Sources/DuckDB/Window/DatabaseWindowController.swift); this file is what draws it and
// what its keys and commands do.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class DatabaseWindow: SidebarDelegate, ResultsPaneDelegate, QueryEditorDelegate {
    public enum Focus { case sidebar, editor, results, ask }
    /// What the switch in the toolbar shows.
    public enum Mode: Equatable { case ask, sql, terminal }

    public let environment: AppEnvironment
    public let model: DatabaseWindowModel
    public private(set) var surface: WorkSurface
    public private(set) var machine = ModeMachine(.editor)
    public private(set) var focus = Focus.editor
    public var isSidebarShown = true
    public private(set) var isLivePreviewEnabled: Bool
    private var remotePreviewsAllowed = false
    let sidebar: SidebarView
    let results = ResultsPane()
    private var editors: [UUID: SQLEditor] = [:]
    private var fillingEditor: SQLEditor?
    private lazy var summaryView: SummaryView = {
        let view = SummaryView(model: model.summary, syntax: environment.engine.syntax)
        view.onQuery = { [weak self] in
            guard let self, let object = self.model.summaryTab, self.model.openQuery(onObject: object.path, keeping: false) != nil else { return }
            self.setFocus(.editor)
        }
        view.onKeep = { [weak self] in
            guard let self, self.model.keepSummary() != nil else { return }
            self.setFocus(.editor)
        }
        view.onSummarize = { [weak self] in
            guard let self, let object = self.model.summaryTab else { return }
            self.openQuery("SUMMARIZE \(object.sqlName(syntax: self.environment.engine.syntax));", title: "Summary of \(object.name)", showing: .run)
        }
        view.onNote = { [weak self] text in self?.note(text) }
        return view
    }()
    lazy var asking = AskArea(window: self)
    var terminal: TerminalHost?
    private var notice: (text: String, until: TimeInterval)?
    private var observers: [NSObjectProtocol] = []
    private var closed = false
    /// The share of the height under the tabs that the editor takes while results are shown.
    private var editorShare = 0.4
    private var splitRect = Rect.zero
    /// The application the window is one of.
    public weak var app: DuxApp?

    public init(environment: AppEnvironment, location: DatabaseLocation, readOnly: Bool = false, scratchNumber: Int? = nil) {
        self.environment = environment
        var options = environment.instanceOptions
        options.readOnly = readOnly
        options.autoinstallExtensions = environment.settings.autoinstallExtensions
        model = DatabaseWindowModel(engine: environment.engine, location: location, options: options, store: environment.tabStore)
        model.scratchNumber = scratchNumber
        if location.fileURL != nil {
            model.setResultStoreKey(.database)
            model.makeResultPersistence = { InstanceResultPersistence($0) }
        }
        model.resultBudget.limit = environment.settings.resultCacheLimit
        model.reattachesDatabases = environment.settings.reattachDatabases
        isLivePreviewEnabled = environment.settings.livePreview
        results.isExplorerWanted = environment.settings.showColumnExplorer
        sidebar = SidebarView(syntax: environment.engine.syntax)
        // A new window asks when a model is ready, as on the Mac; else it is the SQL editor.
        let modelReady = environment.modelSetup?.activeModel != nil
        surface = WorkSurface.initial(saved: environment.defaults.string(forKey: Self.surfaceKey(model)), modelReady: modelReady, assistantAvailable: environment.assistant != nil)
        focus = surface == .ask ? .ask : .editor
        sidebar.delegate = self
        results.delegate = self
        sidebar.restore(expanded: model.sidebarExpanded, selection: model.sidebarSelection)
        sidebar.onStateChange = { [weak self] in
            guard let self else { return }
            self.model.sidebarExpanded = self.sidebar.expandedPaths
            self.model.sidebarSelection = self.sidebar.selection
        }
        wireModel()
        applySettings()
        observers.append(NotificationCenter.default.addObserver(forName: WorkbenchSettings.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.applySettings() }
        })
        _ = asking
    }

    private static func surfaceKey(_ model: DatabaseWindowModel) -> String { "TerminalSurface." + (model.workspaceKey ?? "scratch") }

    public var mode: Mode { machine.mode == .terminal ? .terminal : (surface == .ask ? .ask : .sql) }
    public var title: String { model.title }

    // MARK: the model

    private func wireModel() {
        model.onTabsChange = { [weak self] in
            guard let self else { return }
            self.showCatalog()
            self.reloadEditors()
            self.reloadResults()
            TUI.shared.setNeedsDisplay()
        }
        model.onTabChange = { [weak self] tab, change in self?.tabChanged(tab, change) }
        model.onStatementFinished = { [weak self] tab, statement, succeeded in
            self?.editors[tab.id]?.noteExecuted([statement], succeeded: succeeded)
        }
        model.onCatalogChange = { [weak self] in
            guard let self else { return }
            self.showCatalog()
            for editor in self.editors.values { editor.catalogDidChange() }
            TUI.shared.setNeedsDisplay()
        }
        model.onRestoreChange = { [weak self] in
            guard let self else { return }
            let restoring = self.model.restorePhase == .restoring
            for editor in self.editors.values where editor.isRestoringSession != restoring { editor.isRestoringSession = restoring }
            self.sidebar.note = restoring ? "Attaching databases from last time…" : (self.model.restoreNotices.isEmpty ? nil : "\(self.model.restoreNotices.count) attached database(s) could not be restored")
            TUI.shared.setNeedsDisplay()
        }
        model.onPhaseChange = { [weak self] in
            guard let self else { return }
            for tab in self.model.tabs {
                self.editors[tab.id]?.attach(session: tab.session, catalog: self.model.instance?.catalog)
                self.editors[tab.id]?.completion = self.model.instance?.completion
            }
            self.reloadResults()
            TUI.shared.setNeedsDisplay()
        }
        model.summary.onChange = { TUI.shared.setNeedsDisplay() }
    }

    private func tabChanged(_ tab: QueryTabModel, _ change: QueryTabModel.Change) {
        let isSelected = tab === model.selectedTab
        switch change {
        case .namespace:
            if isSelected { showCatalog() }
        case .title, .text, .view, .area:
            break
        case .results:
            paneChanged(for: tab)
            if isSelected { reloadResults() }
            if !tab.isRunning, tab.shown == .preview { model.refreshCatalogQuietly() }
        case .progress:
            if isSelected { reloadResults() }
        case .running:
            let editor = editor(for: tab)
            editor.isRunInFlight = tab.isRunning
            if !tab.isRunning {
                // The statement that failed is marked in the editor.
                if let last = tab.runs.last, case .failed(let error) = last.outcome {
                    editor.showRunError(error.shifted(by: last.statement.range.lowerBound), in: last.statement)
                }
            } else {
                editor.showRunError(nil, in: nil)
            }
            paneChanged(for: tab)
            if isSelected { reloadResults() }
        }
        TUI.shared.setNeedsDisplay()
    }

    private func paneChanged(for tab: QueryTabModel) {
        guard let editor = editors[tab.id] else { return }
        let showsPreview = tab.paneShowsPreview
        if editor.resultPaneShowsPreview != showsPreview { editor.resultPaneShowsPreview = showsPreview }
    }

    /// What the results area shows: the selected tab's state, or how the database is doing.
    private func reloadResults() {
        switch model.phase {
        case .failed(let message):
            var presentation = ErrorPresentation(SQLError(kind: .io, type: "", message: message), statement: nil)
            presentation.title = "The database could not be opened"
            presentation.kind = model.location.fileURL?.path ?? model.title
            results.show(ResultPaneState(body: .error(presentation)), progress: nil, history: nil)
        case .opening:
            var state = ResultPaneState(body: .empty)
            state.status = "Opening \(model.title)…"
            results.show(state, progress: nil, history: nil)
        case .open, .closed, .suspended:
            guard let tab = model.selectedTab else { return results.show(ResultPaneState(body: .empty), progress: nil, history: nil) }
            results.show(tab.paneState(), progress: tab.progress, history: tab.history)
        }
    }

    private func showCatalog() {
        sidebar.show(model.catalog, current: model.selectedTab?.current, opening: model.fileViewsToOpen(sidebarHiddenByHand: !isSidebarShown))
    }

    private var previewPolicy: PreviewPolicy {
        var policy = environment.settings.previewPolicy
        if remotePreviewsAllowed, policy.remotePreviews == .ask { policy.remotePreviews = .on }
        return policy
    }

    private func applySettings() {
        let settings = environment.settings
        let policy = previewPolicy
        model.summary.policy = policy
        model.resultBudget.limit = settings.resultCacheLimit
        model.forEveryConversationOnce(policy)
        for tab in model.tabs where tab.previewPolicy != policy { tab.previewPolicy = policy }
        for editor in editors.values { configure(editor) }
        TUI.shared?.setNeedsDisplay()
    }

    private func configure(_ editor: SQLEditor) {
        let settings = environment.settings
        if editor.previewPolicy != previewPolicy { editor.previewPolicy = previewPolicy }
        editor.showsPreviewMarkers = settings.showPreviewMarkers
        editor.autoFormat = settings.autoFormat
        editor.formatOnPaste = settings.formatOnPaste
        editor.formatOptions = settings.formatOptions
        editor.showsSignatureHelp = settings.showSignatureHelp
        editor.showsHoverDocumentation = settings.showHoverDocumentation
        editor.autoClosesPairs = settings.autoClosePairs
    }

    // MARK: opening and closing

    /// Opens the database. The window is usable (and says so) while it opens.
    public func start() async {
        reloadResults()
        do {
            try await model.open()
        } catch {
            // (The pane says what went wrong.)
        }
        showCatalog()
        reloadEditors()
        reloadResults()
        TUI.shared.setNeedsDisplay()
    }

    public func close() async {
        guard !closed else { return }
        closed = true
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        environment.defaults.set(surface.rawValue, forKey: Self.surfaceKey(model))
        rememberEditorState()
        model.saveNow()
        await terminal?.end()
        terminal = nil
        await model.close()
    }

    /// Before the program ends: what is typed is written down.
    public func saveState() {
        environment.defaults.set(surface.rawValue, forKey: Self.surfaceKey(model))
        rememberEditorState()
        model.saveNow()
    }

    private func rememberEditorState() {
        for tab in model.tabs {
            guard let editor = editors[tab.id] else { continue }
            let range = editor.selectedRange
            tab.selection = range.location..<(range.location + range.length)
            tab.scrollPosition = editor.scrollPosition
        }
    }

    // MARK: editors

    var editor: SQLEditor? {
        guard !model.isSummarySelected, let tab = model.selectedTab else { return nil }
        return editor(for: tab)
    }

    func editor(for tab: QueryTabModel) -> SQLEditor {
        if let editor = editors[tab.id] { return editor }
        let editor = SQLEditor(syntax: environment.engine.syntax)
        editor.isLivePreviewEnabled = isLivePreviewEnabled
        configure(editor)
        editor.isRestoringSession = model.restorePhase == .restoring
        editor.resultPaneShowsPreview = tab.paneShowsPreview
        editors[tab.id] = editor
        fillingEditor = editor
        editor.delegate = self
        editor.text = tab.text
        editor.selectedRange = NSRange(tab.selection)
        let syntax = environment.engine.syntax
        if let info = tab.savedPreviewTarget?.info(statementAt: { offset in syntax.statement(at: offset, in: tab.text)?.index }) { editor.selectPreviewTarget(info) }
        if let position = tab.scrollPosition { editor.scrollPosition = position }
        fillingEditor = nil
        editor.attach(session: tab.session, catalog: model.instance?.catalog)
        editor.completion = model.instance?.completion
        editor.onFocusRequest = { [weak self] in self?.setFocus(.editor) }
        return editor
    }

    private func reloadEditors() {
        let alive = Set(model.tabs.map(\.id))
        for id in editors.keys where !alive.contains(id) {
            let editor = editors.removeValue(forKey: id)
            editor?.attach(session: nil, catalog: nil)
            editor?.completion = nil
            editor?.delegate = nil
        }
    }

    private func tab(of editor: QueryEditing) -> QueryTabModel? {
        guard let id = editors.first(where: { $0.value === editor })?.key else { return nil }
        return model.tabs.first { $0.id == id }
    }

    // MARK: QueryEditorDelegate

    public func queryEditor(_ editor: QueryEditing, previewDidChange state: PreviewState) {
        guard let tab = tab(of: editor) else {
            if case .result(let handle, _, _) = state { handle.dispose() }
            return
        }
        tab.previewChanged(state)
    }

    public func queryEditor(_ editor: QueryEditing, requestsRun statements: [StatementSpan], scope: RunScope) {
        guard let tab = tab(of: editor), model.phase == .open, !tab.isRunning else { return }
        tab.run(statements)
    }

    public func queryEditor(_ editor: QueryEditing, requestsRunPending statements: [StatementSpan]) {
        guard let tab = tab(of: editor), model.phase == .open, !tab.isRunning else { return }
        tab.run(statements, showing: false)
    }

    public func queryEditor(_ editor: QueryEditing, previewTargetDidChange target: PreviewTargetInfo?) {
        guard let tab = tab(of: editor) else { return }
        tab.previewTarget = target
        guard editor !== fillingEditor else { return }
        let kept = target.map(PersistedPreviewTarget.init)
        if tab.savedPreviewTarget != kept {
            tab.savedPreviewTarget = kept
            model.scheduleSave()
        }
        if !editor.resultPaneShowsPreview, !tab.isRunning {
            tab.showPreview()
            editor.resultPaneShowsPreview = tab.paneShowsPreview
        }
    }

    public func queryEditor(_ editor: QueryEditing, requestsRevealOfTable name: String, schema: String, database: String) {
        isSidebarShown = true
        sidebar.reveal(path: [database, schema, name])
    }

    public func queryEditor(_ editor: QueryEditing, previewNoteDidChange note: String?) {
        tab(of: editor)?.editorNote = note
    }

    public func queryEditorTextDidChange(_ editor: QueryEditing) {
        guard editor !== fillingEditor, let tab = tab(of: editor) else { return }
        tab.text = editor.text
        let range = editor.selectedRange
        tab.selection = range.location..<(range.location + range.length)
    }

    // MARK: commands of the SQL editor

    public var canRun: Bool { mode == .sql && model.phase == .open && !model.isSummarySelected && !(model.selectedTab?.isRunning ?? true) }
    public var isRunning: Bool { model.selectedTab?.isRunning ?? false }

    public func run(_ scope: RunScope) {
        guard canRun, let tab = model.selectedTab, let editor else { return }
        editor.formatBeforeRun()
        let statements = RunRequest.statements(in: editor.text, selection: editor.selectedRange, scope: scope, syntax: environment.engine.syntax)
        guard !statements.isEmpty else { return TUI.shared.beep() }
        tab.run(statements)
    }

    public func cancelRun() {
        guard let tab = model.selectedTab, tab.isRunning else { return }
        guard tab.isInTransaction else { return tab.cancelRun() }
        TUI.shared.present(AlertModal(title: "Cancelling will roll back your open transaction",
                                      message: "DuckDB ends a transaction when a statement in it is interrupted. What the transaction changed so far is lost.",
                                      buttons: ["Cancel Statement", "Keep Running"]) { choice in
            if choice == 0 { tab.cancelRun() }
        })
    }

    public func toggleLivePreview() {
        isLivePreviewEnabled.toggle()
        for editor in editors.values { editor.isLivePreviewEnabled = isLivePreviewEnabled }
    }

    public func toggleColumnExplorer() {
        results.isExplorerWanted.toggle()
        reloadResults()
    }

    public func keepResult() {
        guard let tab = model.selectedTab, let editor else { return }
        let statement = environment.engine.syntax.statement(at: editor.selectedRange.location, in: editor.text)
        guard tab.history.canPin else { return note(tab.history.pinRefusal) }
        if !tab.keepPreview(sql: statement?.text ?? editor.text) { TUI.shared.beep() }
    }

    public func stepResult(_ direction: Int) {
        guard let history = model.selectedTab?.history else { return }
        if direction == 0 { history.view(nil) } else { history.step(direction) }
    }

    public func clearResults(includingPinned: Bool) {
        model.selectedTab?.clearResults(includingPinned: includingPinned)
    }

    public func showEarlierResults() {
        guard let tab = model.selectedTab else { return }
        let history = tab.history
        let entries = history.entries
        guard !entries.isEmpty else { return note("No earlier results") }
        let rows = history.listRows()
        TUI.shared.present(ListModal(title: "Earlier Results", rows: rows.map { ListModal.Row(($0.isPinned ? "● " : "  ") + $0.title, detail: $0.summary + " · " + $0.time) },
                                     selected: rows.firstIndex { $0.isViewed } ?? 0) { index in
            guard let index, entries.indices.contains(index) else { return }
            history.view(entries[index])
        })
    }

    public func newQueryTab() {
        if model.isSummarySelected { model.closeSummary() }
        _ = model.newTab()
        setFocus(.editor)
    }

    public func renameQueryTab() {
        guard let tab = model.selectedTab else { return }
        TUI.shared.present(PromptModal(title: "Rename Query Tab", text: tab.title, action: "Rename") { [weak self] name in
            guard let name else { return }
            self?.model.rename(tab, to: name)
        })
    }

    public func renameSymbol() {
        guard let editor, let old = editor.renamableName else { return TUI.shared.beep() }
        TUI.shared.present(PromptModal(title: "Rename “\(old)”", message: "Every place of its statement that uses the name is changed.", text: old, action: "Rename") { [weak self] name in
            guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty, name != old else { return }
            if !editor.rename(to: name) { self?.note("“\(old)” was not renamed: “\(name)” is in use in that statement, or the name is defined twice.") }
        })
    }

    public func openQuery(_ text: String, title: String? = nil, showing: QueryTabModel.Showing? = nil) {
        show(.sql)
        if let showing { _ = model.newTab(showing: text, title: title, showing) } else { _ = model.newTab(text: text, title: title) }
        setFocus(.editor)
    }

    public func attachDatabase() {
        guard model.phase == .open else { return }
        TUI.shared.present(FileDialog(title: "Attach Database", mode: .open(multiple: false, folders: false), start: environment.home, action: "Attach",
                                      option: (title: "Attach read-only", isOn: false), home: environment.home) { [weak self] files, readOnly in
            guard let self, let file = files.first else { return }
            Task {
                do {
                    try await self.model.attach(file, readOnly: readOnly)
                    self.note("Attached \(file.lastPathComponent)")
                } catch {
                    AlertModal.show("“\(file.lastPathComponent)” could not be attached", "\(error)")
                }
                TUI.shared.setNeedsDisplay()
            }
        })
    }

    public func saveDatabaseAs() {
        guard model.phase == .open else { return }
        let proposed = (model.location.fileURL?.deletingLastPathComponent().path ?? environment.home) + "/" + (model.scratchNumber != nil ? "database" : model.databaseName) + ".duckdb"
        TUI.shared.present(FileDialog(title: "Save Database As", mode: .save, start: proposed, home: environment.home) { [weak self] files, _ in
            guard let self, let file = files.first else { return }
            self.note("Saving the database…")
            Task {
                do {
                    _ = try await self.model.saveDatabase(to: file, replacing: true, onProgress: nil)
                    self.model.scratchNumber = nil
                    self.environment.settings.noteOpened(file)
                    self.note("Saved as \(file.lastPathComponent)")
                } catch {
                    AlertModal.show("The database could not be saved", "\(error)")
                }
                TUI.shared.setNeedsDisplay()
            }
        })
    }

    /// One line in the toolbar's place for a few seconds.
    public func note(_ text: String) {
        notice = (text, ProcessInfo.processInfo.systemUptime + 6)
        TUI.shared.setNeedsDisplay()
    }

    // MARK: SidebarDelegate

    public func sidebar(_ sidebar: SidebarView, summarize path: [String]) {
        show(.sql)
        _ = model.showSummary(of: path)
    }

    public func sidebar(_ sidebar: SidebarView, query path: [String]) {
        show(.sql)
        if model.openQuery(onObject: path) != nil { setFocus(.editor) }
    }

    public func sidebar(_ sidebar: SidebarView, insert text: String) {
        guard let editor else { return }
        editor.insert(text, replacing: nil)
        setFocus(.editor)
    }

    public func sidebar(_ sidebar: SidebarView, detach database: String) {
        Task {
            do { try await model.detach(database) } catch { AlertModal.show("“\(database)” could not be detached", "\(error)") }
            TUI.shared.setNeedsDisplay()
        }
    }

    public func sidebarAttachDatabase(_ sidebar: SidebarView) { attachDatabase() }
    public func sidebarRefresh(_ sidebar: SidebarView) { model.refreshCatalog() }
    public func sidebarWantsFocus(_ sidebar: SidebarView) { setFocus(.sidebar) }
    public func sidebarDidFinish(_ sidebar: SidebarView) { setFocus(surface == .ask ? .ask : .editor) }

    // MARK: ResultsPaneDelegate

    public func resultsPaneCancelRun(_ pane: ResultsPane) { cancelRun() }
    public func resultsPane(_ pane: ResultsPane, selectStatement index: Int) { model.selectedTab?.selectRun(index) }
    public func resultsPane(_ pane: ResultsPane, view entry: ResultEntry?) { model.selectedTab?.history.view(entry) }
    public func resultsPane(_ pane: ResultsPane, step direction: Int) { stepResult(direction) }
    public func resultsPaneShowEarlier(_ pane: ResultsPane) { showEarlierResults() }
    public func resultsPaneWantsFocus(_ pane: ResultsPane) { setFocus(.results) }
    public func resultsPaneDidFinish(_ pane: ResultsPane) { setFocus(.editor) }

    public func resultsPane(_ pane: ResultsPane, allowRemotePreviews allow: Bool) {
        if allow {
            remotePreviewsAllowed = true
            applySettings()
        } else {
            model.selectedTab?.consentDeclined = true
        }
    }

    public func resultsPane(_ pane: ResultsPane, installExtension name: String) {
        guard let instance = model.instance else { return }
        TUI.shared.present(ExtensionsPanel(environment: environment, instance: instance, databaseName: model.title, install: name))
    }

    public func resultsPaneRunAbove(_ pane: ResultsPane) {
        guard model.phase == .open, let tab = model.selectedTab, !tab.isRunning, let failed = tab.runs.last?.statement, let editor else { return }
        let statements = environment.engine.syntax.statements(in: editor.text).filter { $0.range.lowerBound <= failed.range.lowerBound }
        guard !statements.isEmpty else { return }
        tab.run(statements)
    }

    // MARK: the Edit menu

    /// Undo, Cut, Copy, Paste, Select All (as the key that stands for it: Ctrl and a letter),
    /// for whatever has the keyboard.
    public func performEdit(_ event: KeyEvent) {
        guard case .character(let character) = event.code else { return }
        switch focus {
        case .editor:
            guard let editor else { return }
            switch character {
            case "z": editor.undo()
            case "y": editor.redo()
            case "x": editor.cut()
            case "c": editor.copy()
            case "v": editor.pasteClipboard()
            case "a": editor.selectAll()
            default: break
            }
        case .results:
            let grid = model.isSummarySelected ? summaryView.gridView : results.grid
            if character == "c" { grid.copy() } else if character == "a" { grid.selectAll() }
        case .ask: _ = asking.key(event)
        case .sidebar: _ = sidebar.key(event)
        }
    }

    /// The next or the previous query tab (or conversation).
    public func selectNeighbouringTab(_ step: Int) {
        if surface == .ask { model.selectNeighbouringConversation(step) } else { model.selectNeighbour(step) }
    }

    // MARK: focus and modes

    public func setFocus(_ new: Focus) {
        var target = new
        if target == .sidebar, !isSidebarShown { target = surface == .ask ? .ask : .editor }
        if surface == .ask, target == .editor || target == .results { target = .ask }
        if surface == .sql, target == .ask { target = .editor }
        focus = target
        TUI.shared.setNeedsDisplay()
    }

    /// F6: the keyboard goes to the next part of the window.
    public func cycleFocus(backwards: Bool = false) {
        var order: [Focus] = []
        if isSidebarShown { order.append(.sidebar) }
        if surface == .ask { order.append(.ask) } else {
            order.append(.editor)
            if resultsAreShown { order.append(.results) }
        }
        guard let index = order.firstIndex(of: focus) else { return setFocus(order.first ?? .editor) }
        setFocus(order[(index + (backwards ? order.count - 1 : 1)) % order.count])
    }

    private var resultsAreShown: Bool {
        if model.isSummarySelected { return false }
        guard let tab = model.selectedTab else { return false }
        if case .open = model.phase { return tab.resultsArea.isShown || tab.isRunning || tab.hasResultContent } else { return true }
    }

    /// Ask or SQL (from the terminal: back to the editor first).
    public func show(_ wanted: WorkSurface) {
        if machine.mode == .terminal {
            surface = environment.assistant == nil ? .sql : wanted
            return setMode(.editor)
        }
        guard wanted != surface, wanted == .sql || environment.assistant != nil else { return }
        surface = wanted
        focus = wanted == .ask ? .ask : .editor
        environment.defaults.set(surface.rawValue, forKey: Self.surfaceKey(model))
        TUI.shared.setNeedsDisplay()
    }

    /// Editor or Terminal, after asking when something would be ended by it.
    public func setMode(_ target: WindowMode) {
        guard !machine.isSwitching, target != machine.mode else { return }
        if target == .terminal, environment.clientURL == nil {
            return AlertModal.show("The DuckDB command line client is not here", "The terminal runs the program “duckdb”. It was looked for beside this program and on the PATH; scripts/build-linux.sh puts it there.")
        }
        let question = ModeSwitch.question(from: machine.mode, to: target, runningQueries: model.runningCount, terminalIsRunning: terminal?.isRunning ?? false,
                                           confirmClose: environment.confirmClose, handsOver: model.handsOverToTerminal)
        guard question != .none else {
            Task { await performSwitch(to: target) }
            return
        }
        TUI.shared.present(AlertModal(title: question.title, message: question.text, buttons: [question.confirmButton, "Cancel"]) { [weak self] choice in
            guard choice == 0 else { return }
            Task { await self?.performSwitch(to: target) }
        })
    }

    private func performSwitch(to target: WindowMode) async {
        guard machine.begin(target) else { return }
        TUI.shared.setNeedsDisplay()
        rememberEditorState()
        switch target {
        case .terminal:
            // The instance lets go of the file; the tabs keep their texts.
            await model.suspend()
            guard !closed else { return }
            startTerminal()
            machine.finish(success: terminal != nil)
            if terminal == nil { try? await model.resume() }
        case .editor:
            await terminal?.end()
            terminal = nil
            guard !closed else { return }
            machine.finish(success: true)
            do {
                try await model.resume()
                showCatalog()
            } catch {
                reloadResults()
            }
            focus = surface == .ask ? .ask : .editor
        }
        reloadResults()
        TUI.shared.setNeedsDisplay()
    }

    private func startTerminal() {
        guard let client = environment.clientURL else { return }
        let attached = model.catalog.databases.filter { !$0.isMain && $0.path != nil }.map(\.name)
        let fileViews = AskFileViews.names(in: model.catalog).values.sorted()
        let banner = ModeSwitch.banner(for: model.location, attached: attached, fileViews: fileViews)
        let arguments = ModeSwitch.clientArguments(for: model.location, readOnly: model.options.readOnly)
        terminal = TerminalHost(executable: client.path, arguments: arguments, directory: environment.home, preamble: banner) { [weak self] message in
            // The client was quit (.quit, Ctrl-D): the window goes back to the editor.
            // (When it ended badly, what it said stays on screen: the switch brings the editor back.)
            guard let self, !self.closed, message == nil else { return }
            if self.machine.mode == .terminal, !self.machine.isSwitching { Task { await self.performSwitch(to: .editor) } }
        }
        if terminal?.pane == nil {
            let problem = terminal?.problem ?? "The command line client could not be started."
            terminal = nil
            AlertModal.show("The terminal could not be started", problem)
        }
    }

    // MARK: drawing

    public func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        var area = bounds
        drawToolbar(canvas, area.takeTop(1), theme)
        if machine.mode == .terminal, let terminal {
            terminal.draw(canvas, in: area, theme: theme)
            return
        }
        if isSidebarShown, area.width > 60 {
            let width = min(34, max(22, area.width / 5))
            let side = area.takeLeft(width)
            sidebar.isFocused = focus == .sidebar
            sidebar.draw(canvas, in: side, theme: theme)
            canvas.vline(x: area.x, y: area.y, height: area.height, style: Style(fg: theme.separator, bg: theme.chrome))
            area = area.inset(left: 1)
        }
        if surface == .ask {
            asking.draw(canvas, in: area, theme: theme, isFocused: focus == .ask)
            return
        }
        drawTabs(canvas, area.takeTop(1), theme)
        if model.isSummarySelected {
            summaryView.draw(canvas, in: area, theme: theme, isFocused: focus != .sidebar)
            return
        }
        guard let tab = model.selectedTab else { return }
        let editor = editor(for: tab)
        editor.isFocused = focus == .editor
        results.isFocused = focus == .results
        if resultsAreShown, area.height > 10 {
            splitRect = area
            let editorHeight = max(4, min(area.height - 6, Int(Double(area.height) * editorShare)))
            editor.draw(canvas, in: area.takeTop(editorHeight), theme: theme)
            // The line between the two can be dragged.
            let divider = Rect(x: area.x, y: area.y, width: area.width, height: 1)
            results.draw(canvas, in: area, theme: theme)
            canvas.hit(Rect(x: divider.x, y: divider.y, width: max(0, divider.width - 24), height: 1)) { [weak self] event in
                guard let self else { return false }
                switch event.kind {
                case .down(.left): return true
                case .drag(.left):
                    let share = Double(event.position.y - self.splitRect.y) / Double(max(1, self.splitRect.height))
                    self.editorShare = max(0.15, min(0.85, share))
                    return true
                default: return false
                }
            }
        } else {
            editor.draw(canvas, in: area, theme: theme)
        }
        editor.drawOverlay(canvas, in: bounds, theme: theme)
    }

    private func drawToolbar(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        let style = Style(fg: theme.text, bg: theme.raised)
        canvas.fill(rect, style)
        var x = rect.x + 1
        // The sidebar's button.
        let side = Rect(x: x, y: rect.y, width: 3, height: 1)
        canvas.put(" ≡ ", x: x, y: rect.y, style: Style(fg: isSidebarShown ? theme.accent : theme.secondary, bg: theme.raised))
        canvas.onClick(side) { [weak self] in self?.toggleSidebar() }
        x += 4
        x += canvas.put(TextWidth.truncated(model.title, to: 40), x: x, y: rect.y, style: style.bold)
        // The switch between the modes, at the right.
        var right = rect.maxX - 1
        let current = mode
        var modes: [(String, Mode)] = [("Terminal", .terminal), ("SQL", .sql)]
        if environment.assistant != nil { modes.append(("Ask", .ask)) }
        for (title, value) in modes {
            let label = " " + title + " "
            right -= TextWidth.of(label)
            let isOn = current == value
            canvas.put(label, x: right, y: rect.y, style: isOn ? Style(fg: theme.accentText, bg: theme.selection, .bold) : Style(fg: theme.secondary, bg: theme.separator))
            canvas.onClick(Rect(x: right, y: rect.y, width: TextWidth.of(label), height: 1)) { [weak self] in self?.choose(value) }
        }
        right -= 2
        // The editor's buttons.
        if current == .sql, !model.isSummarySelected {
            let running = isRunning
            let buttons: [(String, Bool, () -> Void)] = [
                (results.isExplorerWanted ? "▥ Columns" : "▯ Columns", results.isExplorerWanted, { [weak self] in self?.toggleColumnExplorer() }),
                (isLivePreviewEnabled ? "◉ Live" : "○ Live", isLivePreviewEnabled, { [weak self] in self?.toggleLivePreview() }),
                (running ? "■ Cancel" : "▶ Run", true, { [weak self] in
                    guard let self else { return }
                    if self.isRunning { self.cancelRun() } else { self.run(.statementOrSelection) }
                }),
            ]
            for (title, isOn, action) in buttons {
                let label = " " + title + " "
                right -= TextWidth.of(label)
                guard right > x + 10 else { break }
                let color = title.contains("Cancel") ? theme.error : (title.contains("Run") ? (canRun ? theme.success : theme.tertiary) : (isOn ? theme.accent : theme.secondary))
                canvas.put(label, x: right, y: rect.y, style: Style(fg: color, bg: theme.raised))
                canvas.onClick(Rect(x: right, y: rect.y, width: TextWidth.of(label), height: 1), action)
                right -= 1
            }
        }
        // What there is to say: a notice for a few seconds, else where the database is.
        var words = model.subtitle(homeDirectory: environment.home)
        if let using = model.usingNote { words += " · " + using }
        var wordsStyle = Style(fg: theme.tertiary, bg: theme.raised)
        if machine.isSwitching { words = "Switching…" }
        if let notice {
            if notice.until > ProcessInfo.processInfo.systemUptime {
                words = notice.text
                wordsStyle = Style(fg: theme.warning, bg: theme.raised)
            } else {
                self.notice = nil
            }
        }
        let room = right - x - 3
        if room > 6 { canvas.put(TextWidth.truncatedMiddle(words, to: room), x: x + 2, y: rect.y, style: wordsStyle) }
    }

    private func choose(_ wanted: Mode) {
        switch wanted {
        case .terminal: setMode(.terminal)
        case .ask: show(.ask)
        case .sql: show(.sql)
        }
    }

    public func toggleSidebar() {
        isSidebarShown.toggle()
        if !isSidebarShown, focus == .sidebar { focus = surface == .ask ? .ask : .editor }
        showCatalog()
        TUI.shared.setNeedsDisplay()
    }

    private func drawTabs(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        var items = model.tabs.map { (title: $0.title, isRunning: $0.isRunning, isInTransaction: $0.isInTransaction, isTransient: false) }
        if let summary = model.summaryTab { items.append((title: summary.name, isRunning: false, isInTransaction: false, isTransient: true)) }
        let selected = model.isSummarySelected ? model.tabs.count : model.selectedIndex
        TabStrip.draw(canvas, in: rect, theme: theme, items: items.map { TabStrip.Item(title: $0.title, isRunning: $0.isRunning, isMarked: $0.isInTransaction, isTransient: $0.isTransient) },
                      selected: selected, canClose: model.tabs.count > 1,
                      select: { [weak self] index in
                          guard let self else { return }
                          if index == self.model.tabs.count { self.model.selectSummary() } else { self.model.select(index) }
                          self.setFocus(.editor)
                      },
                      close: { [weak self] index in
                          guard let self else { return }
                          if index == self.model.tabs.count { self.model.closeSummary() } else { _ = self.model.closeTab(at: index) }
                      },
                      rename: { [weak self] index in
                          guard let self else { return }
                          if index == self.model.tabs.count { _ = self.model.keepSummary() } else { self.model.select(index); self.renameQueryTab() }
                      },
                      add: { [weak self] in self?.newQueryTab() })
    }

    // MARK: keys

    public func key(_ event: KeyEvent) -> Bool {
        if machine.mode == .terminal { return terminal?.key(event) ?? false }
        switch focus {
        case .sidebar: return sidebar.key(event)
        case .ask: return asking.key(event)
        case .results:
            if model.isSummarySelected { return summaryView.key(event) }
            return results.key(event)
        case .editor:
            if model.isSummarySelected { return summaryView.key(event) }
            return editor?.key(event) ?? false
        }
    }

    public func paste(_ text: String) {
        if machine.mode == .terminal { terminal?.paste(text); return }
        switch focus {
        case .sidebar: sidebar.paste(text)
        case .ask: asking.paste(text)
        case .editor: editor?.paste(text)
        case .results: break
        }
    }

    public func tick() {
        // Something that moves by itself is on screen: a spinner.
        if model.tabs.contains(where: \.isRunning) || model.phase == .opening || asking.isBusy || machine.isSwitching || notice != nil { TUI.shared.setNeedsDisplay() }
    }
}

private extension DatabaseWindowModel {
    /// The preview policy of the conversations follows the settings.
    func forEveryConversationOnce(_ policy: PreviewPolicy) {
        for conversation in conversations where conversation.basePolicy != policy { conversation.basePolicy = policy }
    }
}

/// A strip of tabs in one row: the query tabs of the SQL editor, the conversations of Ask.
@MainActor
enum TabStrip {
    struct Item {
        var title: String
        var isRunning = false
        /// A transaction is open in the tab.
        var isMarked = false
        /// The summary of a table: the next table clicked takes the tab.
        var isTransient = false
        /// An answer arrived while the tab was not in front.
        var isUnseen = false
    }

    static func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, items: [Item], selected: Int, canClose: Bool, addTitle: String = "+",
                     select: @escaping (Int) -> Void, close: @escaping (Int) -> Void, rename: @escaping (Int) -> Void, add: @escaping () -> Void) {
        let bar = Style(fg: theme.secondary, bg: theme.chrome)
        canvas.fill(rect, bar)
        guard !items.isEmpty else { return }
        let available = rect.width - 5
        let width = max(8, min(28, available / items.count - 1))
        var x = rect.x + 1
        for (index, item) in items.enumerated() {
            guard x + 6 < rect.maxX - 4 else { break }
            let isSelected = index == selected
            let tabWidth = min(width, rect.maxX - 4 - x)
            let tab = Rect(x: x, y: rect.y, width: tabWidth, height: 1)
            var style = isSelected ? Style(fg: theme.text, bg: theme.background, .bold) : bar
            if item.isMarked { style.fg = theme.warning }
            if item.isTransient { style.attributes.insert(.italic) }
            canvas.fill(tab, style)
            let lead = item.isRunning ? TUI.shared.spinner : (item.isUnseen ? "●" : (item.isMarked ? "●" : " "))
            canvas.put(lead, x: tab.x, y: tab.y, style: item.isUnseen || item.isRunning ? style.with(fg: theme.accent) : style)
            canvas.put(TextWidth.truncated(item.title, to: tabWidth - 4), x: tab.x + 2, y: tab.y, style: style)
            canvas.hit(tab) { event in
                guard case .down(.left) = event.kind else { return false }
                if event.clicks >= 2 { rename(index) } else { select(index) }
                return true
            }
            if isSelected, canClose || item.isTransient {
                let cross = Rect(x: tab.maxX - 2, y: tab.y, width: 2, height: 1)
                canvas.put("×", x: cross.x, y: cross.y, style: Style(fg: theme.tertiary, bg: theme.background))
                canvas.onClick(cross) { close(index) }
            }
            x += tabWidth + 1
        }
        let plus = Rect(x: min(x, rect.maxX - 3), y: rect.y, width: 3, height: 1)
        canvas.put(" " + addTitle + " ", x: plus.x, y: plus.y, style: Style(fg: theme.accent, bg: theme.chrome))
        canvas.onClick(plus, add)
    }
}
