// The application: the menu bar at the top of the screen, the database windows (one is in
// front and fills the screen under the bar), a line of keys at the bottom, and what the
// menus' commands do. The Mac app's counterpart is WorkbenchCoordinator and its menus
// (Sources/DuckDB/Window/WorkbenchCoordinator.swift, App.swift): the same menus with the
// same words, and the keys a terminal can tell apart instead of ⌘.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class DuxApp: Screen {
    public let environment: AppEnvironment
    public private(set) var windows: [DatabaseWindow] = []
    public private(set) var front = 0
    private var isLaunching = true
    private var isQuitting = false
    private var observers: [NSObjectProtocol] = []
    /// An appearance asked for on the command line (`--light`, `--dark`): for this run only.
    public var appearanceOverride: Appearance?

    public init(environment: AppEnvironment) {
        self.environment = environment
        environment.menusProvider = { [weak self] in self?.menus() ?? [] }
        observers.append(NotificationCenter.default.addObserver(forName: AppEnvironment.didChange, object: nil, queue: nil) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyAppearance() }
        })
        TUI.shared.onTerminalBackground = { [weak self] in self?.applyAppearance() }
        TUI.shared.onQuit = { [weak self] in self?.saveState() }
        applyAppearance()
    }

    public var window: DatabaseWindow? { windows.indices.contains(front) ? windows[front] : nil }

    private func applyAppearance() {
        let isLight: Bool
        switch appearanceOverride ?? environment.appearance {
        case .light: isLight = true
        case .dark: isLight = false
        case .system: isLight = TUI.shared.terminalIsLight ?? false
        }
        TUI.shared.theme = isLight ? .light : .dark
    }

    // MARK: launching and leaving

    /// Opens what was asked for on the command line; else what was open last time; else a new window.
    public func launch(opening paths: [String]) async {
        await environment.modelSetup?.reload()
        environment.modelSetup?.start()
        _ = await environment.engine.removeResultStores(unusedForDays: KeptResults.sweepAtLaunch(keepsBetweenLaunches: environment.settings.keepResultsBetweenLaunches))
        if !paths.isEmpty {
            open(paths.map { URL(fileURLWithPath: $0, relativeTo: URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)).standardizedFileURL })
        } else if environment.settings.restoreWindows {
            for path in environment.openWindows {
                if path.isEmpty { newDatabaseWindow() } else if FileManager.default.fileExists(atPath: path) { openDatabase(URL(fileURLWithPath: path), readOnly: false) }
            }
        }
        if windows.isEmpty { newDatabaseWindow() }
        isLaunching = false
        TUI.shared.setNeedsDisplay()
    }

    /// What must not be lost when the program ends without being asked (the connection is gone).
    private func saveState() {
        guard !isQuitting else { return }
        rememberWindows()
        for window in windows { window.saveState() }
    }

    private func rememberWindows() {
        environment.openWindows = windows.map { $0.model.location.fileURL?.path ?? "" }
    }

    public func quit() {
        var questions: [String] = []
        let running = windows.reduce(0) { $0 + $1.model.runningCount }
        if running > 0 { questions.append(running == 1 ? "A query is still running; it is cancelled." : "\(running) queries are still running; they are cancelled.") }
        if environment.settings.confirmLosingTables, windows.contains(where: { $0.model.location.fileURL == nil && $0.model.hasTables }) {
            questions.append("A database that is only in memory has tables. They are gone when \(AppEnvironment.name) ends: File > Save Database As… keeps them.")
        }
        guard questions.isEmpty else {
            TUI.shared.present(AlertModal(title: "Quit \(AppEnvironment.name)?", message: questions.joined(separator: " "), buttons: ["Quit", "Cancel"], defaultIndex: 1) { [weak self] choice in
                if choice == 0 { self?.reallyQuit() }
            })
            return
        }
        reallyQuit()
    }

    private func reallyQuit() {
        guard !isQuitting else { return }
        rememberWindows()
        isQuitting = true
        TUI.shared.setNeedsDisplay()
        Task {
            // (Not for ever: a database that does not close must not keep the terminal.)
            let deadline = Task {
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                TUI.shared.quit()
            }
            for window in windows { await window.close() }
            await environment.stopAssistant?()
            await environment.engine.shutdown()
            deadline.cancel()
            TUI.shared.quit()
        }
    }

    // MARK: windows

    private func add(_ window: DatabaseWindow) {
        window.app = self
        windows.append(window)
        front = windows.count - 1
        Task { await window.start() }
        TUI.shared.setNeedsDisplay()
    }

    public func newDatabaseWindow() {
        let taken = windows.compactMap { $0.model.scratchNumber }.max() ?? 0
        add(DatabaseWindow(environment: environment, location: .memory, scratchNumber: taken + 1))
    }

    public func openDatabase(_ file: URL, readOnly: Bool) {
        let file = file.standardizedFileURL
        if let index = windows.firstIndex(where: { $0.model.location.fileURL?.standardizedFileURL.path == file.path }) {
            front = index
            return
        }
        environment.settings.noteOpened(file)
        add(DatabaseWindow(environment: environment, location: .file(file), readOnly: readOnly))
    }

    public func closeWindow() {
        guard let window else { return }
        guard windows.count > 1 else { return quit() }
        let closing = { [weak self] in
            guard let self, let index = self.windows.firstIndex(where: { $0 === window }) else { return }
            self.windows.remove(at: index)
            self.front = min(self.front, self.windows.count - 1)
            Task { await window.close() }
            TUI.shared.setNeedsDisplay()
        }
        if window.model.location.fileURL == nil, window.model.hasTables, environment.settings.confirmLosingTables {
            TUI.shared.present(AlertModal(title: "Close “\(window.title)”?", message: "It is only in memory: its tables are gone when the window closes. File > Save Database As… keeps them.",
                                          buttons: ["Close", "Cancel"], defaultIndex: 1) { choice in
                if choice == 0 { closing() }
            })
        } else {
            closing()
        }
    }

    public func showWindow(_ index: Int) {
        guard windows.indices.contains(index) else { return }
        front = index
        TUI.shared.setNeedsDisplay()
    }

    // MARK: opening files

    public func openFiles() {
        TUI.shared.present(FileDialog(title: "Open", mode: .open(multiple: true, folders: true), start: FileManager.default.currentDirectoryPath,
                                      option: (title: "Open databases read-only", isOn: false), home: environment.home) { [weak self] files, readOnly in
            self?.open(files, readOnly: readOnly)
        })
    }

    /// A DuckDB database opens in a window of its own; a file with SQL as a query tab; data
    /// files and folders go to the conversation in front, or become query tabs that read them.
    public func open(_ files: [URL], readOnly: Bool = false) {
        var data: [URL] = []
        for file in files {
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: file.path, isDirectory: &isDirectory) else {
                // A name that is not there yet: a new database file.
                if ["duckdb", "ddb", "db"].contains(file.pathExtension.lowercased()) { openDatabase(file, readOnly: false) } else { AlertModal.show("“\(file.lastPathComponent)” is not there", file.path) }
                continue
            }
            if isDirectory.boolValue { data.append(file); continue }
            switch OpenedFile.kind(of: file) {
            case .database: openDatabase(file, readOnly: readOnly)
            case .sql:
                if windows.isEmpty { newDatabaseWindow() }
                guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                    AlertModal.show("“\(file.lastPathComponent)” could not be read", "It is not text in UTF-8.")
                    continue
                }
                window?.openQuery(text, title: file.deletingPathExtension().lastPathComponent)
            case .data: data.append(file)
            }
        }
        guard !data.isEmpty else { return }
        if windows.isEmpty { newDatabaseWindow() }
        guard let window else { return }
        for file in data { environment.settings.noteOpened(file) }
        if window.mode == .ask {
            window.asking.current.give(data)
        } else {
            window.show(.sql)
            for file in data { window.openQuery(OpenedFile.query(for: file), title: file.deletingPathExtension().lastPathComponent) }
        }
    }

    private func newDatabaseFile() {
        TUI.shared.present(FileDialog(title: "New Database File", mode: .save, start: environment.home + "/database.duckdb", action: "Create", home: environment.home) { [weak self] files, _ in
            guard let file = files.first else { return }
            try? FileManager.default.removeItem(at: file)
            self?.openDatabase(file, readOnly: false)
        })
    }

    // MARK: the menus

    private func key(_ character: Character, _ modifiers: Modifiers = .ctrl) -> [KeyEvent] { [KeyEvent(.character(character), modifiers)] }

    /// The menus as they are for the window in front.
    public func menus() -> [Menu] {
        let window = self.window
        let mode = window?.mode
        let isSQL = mode == .sql && !(window?.model.isSummarySelected ?? false)
        let isAsk = mode == .ask
        let isTerminal = mode == .terminal
        let editor = isSQL ? window?.editor : nil
        let tab = isSQL ? window?.model.selectedTab : nil
        let isOpen = window?.model.phase == .open
        let hasHistory = !(tab?.history.entries.isEmpty ?? true)
        let editsText = !isTerminal && window != nil

        let app = Menu(AppEnvironment.name, [
            MenuItem("About \(AppEnvironment.name)") { [weak self] in
                guard let self else { return }
                TUI.shared.present(AboutPanel(environment: self.environment))
            },
            .separator,
            MenuItem("Settings…", shortcut: "Ctrl+,", keys: key(",")) { [weak self] in
                guard let self else { return }
                TUI.shared.present(SettingsPanel(environment: self.environment))
            },
            .separator,
            MenuItem("Quit \(AppEnvironment.name)", shortcut: "Ctrl+Q", keys: key("q")) { [weak self] in self?.quit() },
        ])

        let recent = environment.settings.recentDatabases.prefix(10).map { path -> MenuItem in
            let shown = path.hasPrefix(environment.home + "/") ? "~" + path.dropFirst(environment.home.count) : path
            return MenuItem(TextWidth.truncatedMiddle(shown, to: 60)) { [weak self] in self?.open([URL(fileURLWithPath: path)]) }
        }
        let file = Menu("File", [
            MenuItem("New Database Window", shortcut: "Ctrl+N", keys: key("n")) { [weak self] in self?.newDatabaseWindow() },
            MenuItem(isAsk ? "New Conversation" : "New Query Tab", shortcut: "Ctrl+T", keys: key("t"), isEnabled: window != nil && !isTerminal) { [weak window] in
                guard let window else { return }
                if window.mode == .ask { window.asking.newConversation() } else { window.newQueryTab() }
            },
            .separator,
            MenuItem("Open…", shortcut: "Ctrl+O", keys: key("o")) { [weak self] in self?.openFiles() },
            MenuItem("Open Recent", isEnabled: !recent.isEmpty, submenu: recent + [.separator, MenuItem("Clear Menu") { [weak self] in self?.environment.settings.recentDatabases = [] }]),
            .separator,
            MenuItem("New Database File…") { [weak self] in self?.newDatabaseFile() },
            MenuItem(window?.model.scratchNumber != nil ? "Save Database…" : "Save Database As…", shortcut: "Ctrl+S", keys: key("s"), isEnabled: isOpen && !isTerminal) { [weak window] in window?.saveDatabaseAs() },
            MenuItem("Attach Database…", isEnabled: isOpen && !isTerminal) { [weak window] in window?.attachDatabase() },
            .separator,
            MenuItem(isAsk ? "Reopen Closed Conversation" : "Reopen Closed Query Tab", isEnabled: isAsk ? !(window?.model.closedConversations.isEmpty ?? true) : (isSQL && !(window?.model.closedTabs.isEmpty ?? true))) { [weak window] in
                guard let window else { return }
                if window.mode == .ask { window.asking.reopenClosed() } else { _ = window.model.reopenClosedTab() }
            },
            MenuItem("Close Tab", shortcut: "Ctrl+W", keys: key("w"), isEnabled: window != nil && !isTerminal) { [weak self, weak window] in
                guard let self, let window else { return }
                if window.mode == .ask {
                    if !window.asking.closeSelected() { self.closeWindow() }
                } else if window.model.isSummarySelected {
                    window.model.closeSummary()
                } else if !window.model.closeTab(at: window.model.selectedIndex) {
                    self.closeWindow()
                }
            },
            MenuItem("Close Window") { [weak self] in self?.closeWindow() },
        ])

        func edit(_ title: String, _ shortcut: String, _ character: Character, isEnabled: Bool = true) -> MenuItem {
            MenuItem(title, shortcut: shortcut, keys: key(character), isEnabled: editsText && isEnabled) { [weak self] in
                self?.window?.performEdit(KeyEvent(.character(character), .ctrl))
            }
        }
        let editMenu = Menu("Edit", [
            edit("Undo", "Ctrl+Z", "z"), edit("Redo", "Ctrl+Y", "y"), .separator,
            edit("Cut", "Ctrl+X", "x"), edit("Copy", "Ctrl+C", "c"), edit("Paste", "Ctrl+V", "v"), edit("Select All", "Ctrl+A", "a"), .separator,
            MenuItem("Find…", shortcut: "Ctrl+F", keys: key("f"), isEnabled: editor != nil) { [weak window] in
                window?.setFocus(.editor)
                window?.editor?.showFind()
            },
            MenuItem("Find Next", shortcut: "Ctrl+G", keys: key("g"), isEnabled: editor?.isFinding ?? false) { [weak window] in window?.editor?.findNext() },
        ])

        let query = Menu("Query", [
            MenuItem("Run", shortcut: "Ctrl+R", keys: key("r") + [KeyEvent(.enter, .ctrl), KeyEvent(.enter, .command)], isEnabled: window?.canRun ?? false) { [weak window] in window?.run(.statementOrSelection) },
            MenuItem("Run All", shortcut: "Ctrl+E", keys: key("e") + [KeyEvent(.enter, [.ctrl, .shift]), KeyEvent(.enter, [.command, .shift])], isEnabled: window?.canRun ?? false) { [weak window] in window?.run(.all) },
            MenuItem("Cancel", shortcut: "Esc", keys: [KeyEvent(.escape), KeyEvent(.character("."), .ctrl)], isEnabled: isSQL && (window?.isRunning ?? false)) { [weak window] in window?.cancelRun() },
            .separator,
            MenuItem("Live Preview", shortcut: "Ctrl+P", keys: key("p"), isEnabled: isSQL, isChecked: window?.isLivePreviewEnabled ?? false) { [weak window] in window?.toggleLivePreview() },
            MenuItem("Preview the Part at the Cursor", shortcut: "Ctrl+]", isEnabled: editor != nil) { [weak window] in
                if window?.editor?.stepPreviewTarget(inwards: true) != true { TUI.shared.beep() }
            },
            MenuItem("Preview the Whole Query", isEnabled: editor != nil) { [weak window] in _ = window?.editor?.previewWholeQuery() },
            .separator,
            MenuItem("Keep Result", shortcut: "Ctrl+D", keys: key("d"), isEnabled: isSQL && tab?.previewSlot != nil) { [weak window] in window?.keepResult() },
            MenuItem("Show Older Result", isEnabled: hasHistory) { [weak window] in window?.stepResult(1) },
            MenuItem("Show Newer Result", isEnabled: hasHistory) { [weak window] in window?.stepResult(-1) },
            MenuItem("Show Latest Result", isEnabled: tab?.history.viewed != nil) { [weak window] in window?.stepResult(0) },
            MenuItem("Earlier Results…", isEnabled: hasHistory) { [weak window] in window?.showEarlierResults() },
            MenuItem("Clear Results", isEnabled: hasHistory) { [weak window] in window?.clearResults(includingPinned: false) },
            MenuItem("Clear All Including Pinned", isEnabled: hasHistory) { [weak window] in window?.clearResults(includingPinned: true) },
            .separator,
            MenuItem("Format SQL", shortcut: "Ctrl+L", keys: key("l"), isEnabled: editor != nil) { [weak window] in _ = window?.editor?.formatSQL(scope: .selectionOrStatement) },
            MenuItem("Format All SQL", isEnabled: editor != nil) { [weak window] in _ = window?.editor?.formatSQL(scope: .all) },
            MenuItem("Select Statement", isEnabled: editor != nil) { [weak window] in
                if window?.editor?.selectStatement() != true { TUI.shared.beep() }
            },
            MenuItem("Rename…", isEnabled: editor?.renamableName != nil) { [weak window] in window?.renameSymbol() },
            MenuItem("Go to Definition", shortcut: "Ctrl+J", keys: key("j"), isEnabled: editor != nil) { [weak window] in
                if window?.editor?.goToDefinition() != true { TUI.shared.beep() }
            },
            MenuItem(editor?.errorFixTitle ?? "Apply Fix", shortcut: "Alt+Return", keys: [KeyEvent(.enter, .alt)], isEnabled: editor?.errorFixTitle != nil) { [weak window] in
                _ = window?.editor?.applyErrorFix()
            },
            .separator,
            MenuItem(isAsk ? "Rename Conversation…" : "Rename Query Tab…", isEnabled: isSQL || isAsk) { [weak window] in
                guard let window else { return }
                if window.mode == .ask { window.asking.rename() } else { window.renameQueryTab() }
            },
            MenuItem(isAsk ? "Show Next Conversation" : "Show Next Query Tab", shortcut: "Ctrl+PgDn", keys: [KeyEvent(.pageDown, .ctrl), KeyEvent(.tab, .ctrl)], isEnabled: window != nil && !isTerminal) { [weak window] in
                window?.selectNeighbouringTab(1)
            },
            MenuItem(isAsk ? "Show Previous Conversation" : "Show Previous Query Tab", shortcut: "Ctrl+PgUp", keys: [KeyEvent(.pageUp, .ctrl), KeyEvent(.tab, [.ctrl, .shift])], isEnabled: window != nil && !isTerminal) { [weak window] in
                window?.selectNeighbouringTab(-1)
            },
        ])

        let appearance = Appearance.allCases.map { choice in
            MenuItem(choice.title, isChecked: (appearanceOverride ?? environment.appearance) == choice) { [weak self] in
                self?.appearanceOverride = nil
                self?.environment.appearance = choice
            }
        }
        let view = Menu("View", [
            MenuItem("Ask", shortcut: "F2", keys: [KeyEvent(.function(2))], isEnabled: window != nil && environment.assistant != nil, isChecked: isAsk) { [weak window] in window?.show(.ask) },
            MenuItem("SQL Editor", shortcut: "F3", keys: [KeyEvent(.function(3))], isEnabled: window != nil, isChecked: mode == .sql) { [weak window] in window?.show(.sql) },
            MenuItem("Terminal", shortcut: "F4", keys: [KeyEvent(.function(4))], isEnabled: window != nil, isChecked: isTerminal) { [weak window] in window?.setMode(.terminal) },
            .separator,
            MenuItem((window?.isSidebarShown ?? false) ? "Hide Sidebar" : "Show Sidebar", shortcut: "Ctrl+B", keys: key("b"), isEnabled: window != nil && !isTerminal) { [weak window] in window?.toggleSidebar() },
            MenuItem((window?.results.isExplorerWanted ?? false) ? "Hide Column Explorer" : "Show Column Explorer", shortcut: "Ctrl+U", keys: key("u") + key("i"), isEnabled: isSQL) { [weak window] in
                window?.toggleColumnExplorer()
            },
            MenuItem(environment.askSettings.hidesQueryLog ? "Show Query Log in Ask" : "Hide Query Log in Ask", isEnabled: environment.assistant != nil) { [weak self] in
                guard let self else { return }
                self.environment.askSettings.hidesQueryLog.toggle()
            },
            MenuItem("Go to the Next Part of the Window", shortcut: "F6", keys: [KeyEvent(.function(6))], isEnabled: window != nil && !isTerminal) { [weak window] in window?.cycleFocus() },
            .separator,
            MenuItem("Clear", isEnabled: isTerminal) { [weak window] in window?.terminal?.clear() },
            MenuItem("Appearance", submenu: appearance),
            MenuItem("Draw the Screen Again") { TUI.shared.redrawEverything() },
        ])

        let duckdb = Menu("DuckDB", [
            .note("DuckDB \(environment.engine.libraryVersion)"),
            .separator,
            MenuItem("Extensions…", isEnabled: window?.model.instance != nil) { [weak self, weak window] in
                guard let self, let window, let instance = window.model.instance else { return }
                TUI.shared.present(ExtensionsPanel(environment: self.environment, instance: instance, databaseName: window.title))
            },
            MenuItem("Models…", isEnabled: environment.modelSetup != nil) { [weak self] in
                guard let self else { return }
                TUI.shared.present(ModelsPanel(environment: self.environment))
            },
        ])

        var windowItems: [MenuItem] = [
            MenuItem("Show Next Window", shortcut: "F8", keys: [KeyEvent(.function(8))], isEnabled: windows.count > 1) { [weak self] in
                guard let self else { return }
                self.showWindow((self.front + 1) % self.windows.count)
            },
            .separator,
        ]
        for (index, each) in windows.enumerated() {
            windowItems.append(MenuItem(each.title + "  " + each.model.subtitle(homeDirectory: environment.home), isChecked: index == front) { [weak self] in self?.showWindow(index) })
        }
        let windowMenu = Menu("Window", windowItems)

        let help = Menu("Help", [
            MenuItem("\(AppEnvironment.name) Help", shortcut: "F1", keys: [KeyEvent(.function(1))]) { [weak self] in
                guard let self else { return }
                TUI.shared.present(HelpPanel(environment: self.environment))
            },
            MenuItem("Keyboard Shortcuts") { [weak self] in
                guard let self else { return }
                TUI.shared.present(HelpPanel(environment: self.environment, link: HelpLink(.shortcuts)))
            },
        ])
        return [app, file, editMenu, query, view, duckdb, windowMenu, help]
    }

    /// Where the titles of the bar stand.
    private func positions(of menus: [Menu]) -> [Int] {
        var x = 1
        return menus.map { menu in
            defer { x += TextWidth.of(menu.title) + 2 }
            return x
        }
    }

    private func openMenu(_ index: Int, selectFirst: Bool) {
        let all = menus()
        guard all.indices.contains(index) else { return }
        TUI.shared.present(MenuModal(menus: all, positions: positions(of: all), row: 0, open: index, selectFirst: selectFirst))
    }

    // MARK: Screen

    public func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        var area = bounds
        let bar = area.takeTop(1)
        let hints = area.takeBottom(1)
        // The menu bar.
        let barStyle = Style(fg: theme.text, bg: theme.chrome)
        canvas.fill(bar, barStyle)
        let all = menus()
        for (index, x) in positions(of: all).enumerated() {
            let label = " " + all[index].title + " "
            canvas.put(label, x: bar.x + x, y: bar.y, style: index == 0 ? barStyle.bold : barStyle)
            canvas.onClick(Rect(x: bar.x + x, y: bar.y, width: TextWidth.of(label), height: 1)) { [weak self] in self?.openMenu(index, selectFirst: false) }
        }
        if windows.count > 1 {
            canvas.putRight("window \(front + 1) of \(windows.count) ", right: bar.maxX, y: bar.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
        }
        // The window in front.
        if let window {
            window.draw(canvas, in: area)
        } else {
            canvas.putCentered(isLaunching ? "Opening…" : "", in: area, y: area.y + area.height / 2, style: theme.quiet)
        }
        if isQuitting {
            let label = "  Closing the databases…  "
            canvas.putCentered(label, in: area, y: area.y + area.height / 2, style: theme.selected)
        }
        drawHints(canvas, hints, theme)
    }

    private func drawHints(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        let style = Style(fg: theme.tertiary, bg: theme.chrome)
        canvas.fill(rect, style)
        var hints: [(String, String)]
        switch (window?.mode, window?.focus) {
        case (.terminal?, _): hints = [("F2", "Ask"), ("F3", "SQL"), ("F10", "Menu"), (".quit", "back to the editor")]
        case (.ask?, .sidebar?), (.sql?, .sidebar?): hints = [("Return", "Summary"), ("Type", "Filter"), ("Esc", "Back"), ("F6", "Next Part")]
        case (.ask?, _): hints = [("Return", "Send"), ("Tab", "Buttons"), ("PgUp/PgDn", "Scroll"), ("Ctrl+O", "Open"), ("Ctrl+T", "New Conversation"), ("F3", "SQL"), ("F4", "Terminal")]
        case (.sql?, .results?): hints = [("Arrows", "Move"), ("Space", "Value"), ("Ctrl+C", "Copy"), ("S", "Sort"), ("Esc", "Editor"), ("F6", "Next Part")]
        case (.sql?, _):
            hints = [(window?.isRunning == true ? "Esc" : "Ctrl+R", window?.isRunning == true ? "Cancel" : "Run"), ("Ctrl+E", "Run All"), ("Ctrl+Space", "Complete"), ("Ctrl+L", "Format"),
                     ("Ctrl+T", "New Tab"), ("F6", "Next Part"), ("F2", "Ask"), ("F4", "Terminal")]
        default: hints = []
        }
        hints += [("F10", "Menu"), ("F1", "Help"), ("Ctrl+Q", "Quit")]
        var x = rect.x + 1
        var seen: Set<String> = []
        for (keys, what) in hints where seen.insert(keys).inserted {
            let width = TextWidth.of(keys) + TextWidth.of(what) + 3
            guard x + width < rect.maxX else { break }
            x += canvas.put(keys, x: x, y: rect.y, style: Style(fg: theme.text, bg: theme.chrome))
            x += canvas.put(" " + what + "  ", x: x, y: rect.y, style: style)
        }
    }

    public func key(_ event: KeyEvent) -> Bool {
        guard !isQuitting else { return true }
        // The menu bar.
        if event.is(.function(10)) || event.is(.function(9)) {
            openMenu(1, selectFirst: true)
            return true
        }
        // Alt and the first letter of a menu opens it.
        if event.modifiers == .alt, case .character(let character) = event.code, window?.mode != .terminal {
            let all = menus()
            if let index = all.firstIndex(where: { $0.title.lowercased().hasPrefix(String(character).lowercased()) }), window?.focus != .editor || !"bfd".contains(character) {
                openMenu(index, selectFirst: true)
                return true
            }
        }
        // In the terminal every key is the client's, but the ones that leave it.
        let inTerminal = window?.mode == .terminal
        // A key of a menu's command.
        if !inTerminal || event.code == .function(1) || event.code == .function(2) || event.code == .function(3) || event.code == .function(4) || event.code == .function(8) {
            for menu in menus() {
                if let item = find(event, in: menu.items) {
                    // (A key that is a command's but cannot be used now falls through to the window, unless it is one that would type.)
                    if item.isEnabled {
                        item.action?()
                        return true
                    }
                }
            }
        }
        return window?.key(event) ?? false
    }

    private func find(_ event: KeyEvent, in items: [MenuItem]) -> MenuItem? {
        for item in items {
            if item.keys.contains(event) { return item }
            if let submenu = item.submenu, let found = find(event, in: submenu) { return found }
        }
        return nil
    }

    public func paste(_ text: String) {
        window?.paste(text)
    }

    public func tick() {
        window?.tick()
        if isLaunching || isQuitting { TUI.shared.setNeedsDisplay() }
    }
}
