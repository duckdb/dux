// The app's commands, without a menu: every command of the Mac's menu bar with its key there, and what it is
// in the window for Windows, which has no menu bar: where it stands in the window's menu, its keys, or why it
// is not there. The Mac builds its menu bar itself (Sources/DuckDB/App.swift, WorkbenchCoordinator.swift) and a
// test holds it against this list, command by command and key by key; the window for Windows builds its menu
// and its keys from this list, and the help of both names commands by it.
import AppBasics
import Foundation

public struct AppCommand: Equatable, Sendable {
    /// What the command is on Windows.
    public enum Windows: Equatable, Sendable {
        /// In the window's menu, with these keys ("Ctrl+O"); `listens`: the menu has to listen for the keys itself
        /// (false where the editor, the text box or the window already do).
        case menu(keys: [String], listens: Bool)
        /// Not in the menu, because the system does it there, and how.
        case system(String)
        /// Has no meaning on Windows, and why.
        case macOnly(String)
        /// Not built on Windows yet, and what it waits for.
        case notYet(String)
        /// Another part of the app puts it there (the updater): the menu keeps its place.
        case place(WindowsFeature)
    }

    /// A name that does not change: "file.open".
    public var id: String
    /// Where it is in the Mac's menu bar ("File", "Open…"); `nil`: only Windows has it.
    public var mac: [String]?
    /// Its key there, as the menu shows it ("⇧⌘T").
    public var macKeys: String?
    public var windows: Windows
    /// Where it is in the menu of the window for Windows, when that is not the Mac's place or name.
    public var windowsPath: [String]?
    /// A line above it in the menu.
    public var startsGroup = false

    public init(_ id: String, _ mac: [String]?, _ macKeys: String? = nil, _ windows: Windows, as windowsPath: [String]? = nil, group: Bool = false) {
        self.id = id
        self.mac = mac
        self.macKeys = macKeys
        self.windows = windows
        self.windowsPath = windowsPath
        startsGroup = group
    }

    /// Where the command is in the window's menu on Windows; `nil` when it is not there.
    public var menuPath: [String]? {
        switch windows {
        case .menu, .place: return windowsPath ?? mac
        default: return nil
        }
    }

    public var windowsKeys: [String] { if case .menu(let keys, _) = windows { return keys } else { return [] } }
}

public enum AppCommands {
    private static func keys(_ keys: String..., listens: Bool = true) -> AppCommand.Windows { .menu(keys: keys, listens: listens) }
    /// A key that the editor, a text box or the window itself already listens for.
    private static func own(_ keys: String...) -> AppCommand.Windows { .menu(keys: keys, listens: false) }
    private static let plain = AppCommand.Windows.menu(keys: [], listens: false)

    /// The keys the SQL editor has for itself on Windows. No command of the menu may take one of them for something else.
    public static let editorKeys = ["Ctrl+Enter", "F5", "Ctrl+Shift+Enter", "Ctrl+Shift+F", "Shift+Alt+F", "Ctrl+/", "Alt+Up", "Alt+Down", "Ctrl+B",
                                    "Ctrl+Plus", "Ctrl+Minus", "Ctrl+0", "F6", "Ctrl+F", "Ctrl+H", "F3", "Shift+F3", "Ctrl+F3", "Tab", "Shift+Tab", "Esc", "Ctrl+Break", "Ctrl+Space",
                                    "Shift+F1", "F2", "F12", "Alt+Enter", "Ctrl+.", "Ctrl+Shift+\\", "Shift+Alt+Right", "Shift+Alt+Left", "Shift+Alt+Down", "Shift+Alt+Up",
                                    "Ctrl+Shift+Down", "Ctrl+Shift+Up"]

    /// The keys that other parts of the window have for themselves while the keyboard is in them (the plain
    /// arrows and letters aside): a page over the mode's view (Settings, the help), the result grid, a map.
    /// The menu must not listen for one of them, unless `sharedKeys` says which of the two it is when.
    public static let viewKeys: [(view: String, keys: [String])] = [
        ("a page", ["Esc", "Alt+Left", "Ctrl+F"]),
        ("the result grid", ["Ctrl+C", "Ctrl+Shift+C", "Ctrl+A", "Ctrl+Left", "Ctrl+Right", "Ctrl+Up", "Ctrl+Down", "Home", "End", "Space", "Enter", "Esc"]),
        ("a map", ["Plus", "Minus", "0", "Esc"]),
    ]
    /// A key that is a command of the menu and a view's own, and what decides.
    public static let sharedKeys = ["Alt+Left": "Over a page it is the page's way back: the result is out of sight then, and the menu's command rests."]

    public static let all: [AppCommand] = {
        let app = AppIdentity.name
        return [
            // The app's own menu.
            AppCommand("app.about", [app, "About \(app)"], nil, plain),
            AppCommand("app.updates", [app, "Check for Updates…"], nil, .place(.updates)),
            AppCommand("app.settings", [app, "Settings…"], "⌘,", keys("Ctrl+,"), group: true),
            AppCommand("app.hide", [app, "Hide \(app)"], "⌘H", .system("Minimise the window: its button in the title bar, or Win+Down.")),
            AppCommand("app.hideOthers", [app, "Hide Others"], "⌥⌘H", .system("Win+Home minimises every other window.")),
            AppCommand("app.showAll", [app, "Show All"], nil, .macOnly("Windows has no hidden apps.")),
            AppCommand("app.quit", [app, "Quit \(app)"], "⌘Q", .system("Every window is a program of its own on Windows: closing the windows ends the app (File > Close Window, Alt+F4).")),

            // File.
            AppCommand("file.newWindow", ["File", "New Database Window"], "⌘N", own("Ctrl+N"), as: ["File", "New Window"]),
            AppCommand("file.newDatabaseTab", ["File", "New Database Tab"], "⇧⌘T", .macOnly("Windows are not joined into tabs on Windows.")),
            AppCommand("file.newTab", ["File", "New Tab"], "⌘T", own("Ctrl+T")),
            AppCommand("file.newTerminalWindow", ["File", "New Terminal Window"], "⌥⌘N", keys("Ctrl+Shift+N")),
            AppCommand("file.open", ["File", "Open…"], "⌘O", own("Ctrl+O"), group: true),
            // (The Mac's File > Open Recent is a menu the system keeps; here it is filled by the window, from the same list.)
            AppCommand("file.openRecent", nil, nil, plain, as: ["File", "Open Recent"]),
            AppCommand("file.newDatabaseFile", ["File", "New Database File…"], nil, plain),
            AppCommand("file.saveAs", ["File", "Save Database As…"], "⇧⌘S", keys("Ctrl+Shift+S")),
            AppCommand("file.save", ["File", "Save Database…"], "⌘S", keys("Ctrl+S")),
            AppCommand("file.attach", ["File", "Attach Database…"], nil, plain, group: true),
            AppCommand("file.reopenTab", ["File", "Reopen Closed Query Tab"], "⌥⌘T", keys("Ctrl+Shift+T"), group: true),
            // (No key on Windows: Ctrl+Shift+T is the query tab's, Ctrl+Shift+N the terminal window's, and Ctrl+Alt with a letter is AltGr.)
            AppCommand("file.reopenWindow", ["File", "Reopen Closed Window"], "⌥⇧⌘T", plain),
            AppCommand("file.reopenSession", ["File", "Reopen Windows from Last Session"], nil, plain),
            AppCommand("file.closeTab", ["File", "Close Tab"], "⌘W", own("Ctrl+W"), group: true),
            AppCommand("file.closeWindow", ["File", "Close Window"], "⇧⌘W", keys("Ctrl+Shift+W")),

            // Edit: on Windows the keys are the text box's own.
            AppCommand("edit.undo", ["Edit", "Undo"], "⌘Z", own("Ctrl+Z")),
            AppCommand("edit.redo", ["Edit", "Redo"], "⇧⌘Z", own("Ctrl+Y")),
            AppCommand("edit.cut", ["Edit", "Cut"], "⌘X", own("Ctrl+X"), group: true),
            AppCommand("edit.copy", ["Edit", "Copy"], "⌘C", own("Ctrl+C")),
            AppCommand("edit.paste", ["Edit", "Paste"], "⌘V", own("Ctrl+V")),
            AppCommand("edit.delete", ["Edit", "Delete"], nil, own("Del")),
            AppCommand("edit.selectAll", ["Edit", "Select All"], "⌘A", own("Ctrl+A")),
            AppCommand("edit.find", ["Edit", "Find", "Find…"], "⌘F", own("Ctrl+F"), group: true),
            AppCommand("edit.replace", nil, nil, own("Ctrl+H"), as: ["Edit", "Find", "Replace…"]),
            AppCommand("edit.findNext", ["Edit", "Find", "Find Next"], "⌘G", .system("F3 in the editor, and the arrow of its find bar.")),
            AppCommand("edit.findPrevious", ["Edit", "Find", "Find Previous"], "⇧⌘G", .system("Shift+F3 in the editor, and the arrow of its find bar.")),
            // (Ctrl+F3 is the key of "find what is selected" in Windows editors; here, as on the Mac, it only takes
            // the selection as what to look for, and F3 then goes to the next place.)
            AppCommand("edit.useSelection", ["Edit", "Find", "Use Selection for Find"], "⌘E", own("Ctrl+F3")),

            // Query.
            AppCommand("query.run", ["Query", "Run"], "⌘↩", own("Ctrl+Enter", "F5")),
            AppCommand("query.runAll", ["Query", "Run All"], "⇧⌘↩", own("Ctrl+Shift+Enter")),
            AppCommand("query.cancel", ["Query", "Cancel"], "⌘.", own("Esc", "Ctrl+Break")),
            AppCommand("query.livePreview", ["Query", "Live Preview"], "⇧⌘L", keys("Ctrl+Shift+L")),
            AppCommand("query.keep", ["Query", "Keep Result"], "⌘D", keys("Ctrl+D")),
            AppCommand("query.older", ["Query", "Show Older Result"], "⌥⌘←", keys("Alt+Left"), group: true),
            AppCommand("query.newer", ["Query", "Show Newer Result"], "⌥⌘→", keys("Alt+Right")),
            AppCommand("query.latest", ["Query", "Show Latest Result"], "⌥⌘↑", keys("Alt+Home")),
            AppCommand("query.clearResults", ["Query", "Clear Results"], nil, plain),
            AppCommand("query.clearAll", ["Query", "Clear All Including Pinned"], nil, plain),
            AppCommand("query.format", ["Query", "Format SQL"], "⌥⌘L", own("Ctrl+Shift+F"), group: true),
            AppCommand("query.formatAll", ["Query", "Format All SQL"], "⌥⇧⌘L", own("Shift+Alt+F")),
            AppCommand("query.selectStatement", ["Query", "Select Statement"], nil, plain),
            AppCommand("query.rename", ["Query", "Rename…"], nil, own("F2")),
            AppCommand("query.definition", ["Query", "Go to Definition"], "⌃⌘J", own("F12")),
            AppCommand("query.applyFix", ["Query", "Apply Fix"], "⌥↩", own("Alt+Enter", "Ctrl+.")),
            AppCommand("query.renameTab", ["Query", "Rename Query Tab…"], nil, plain, group: true),
            AppCommand("query.nextTab", ["Query", "Show Next Query Tab"], "⌃⇥", keys("Ctrl+Tab")),
            AppCommand("query.previousTab", ["Query", "Show Previous Query Tab"], "⌃⇧⇥", keys("Ctrl+Shift+Tab")),

            // View. The Mac's window has two modes in this menu and Ask beside the editor; on Windows they are three.
            AppCommand("view.ask", nil, nil, own("Ctrl+1"), as: ["View", "Ask"]),
            AppCommand("view.editor", ["View", "Editor"], "⌘1", own("Ctrl+2"), as: ["View", "SQL"]),
            AppCommand("view.terminal", ["View", "Terminal"], "⌘2", own("Ctrl+3")),
            AppCommand("view.sheet", ["View", "Sheet"], "⌘3", .notYet("The sheet is a view of the Mac's; its model is shared already.")),
            AppCommand("view.sidebar", ["View", "Show Sidebar"], "⌃⌘S", own("Ctrl+B"), group: true),
            AppCommand("view.columnExplorer", ["View", "Show Column Explorer"], "⌘I", keys("Ctrl+I")),
            AppCommand("view.hideQueryLog", ["View", "Hide Query Log in Ask"], nil, plain),
            AppCommand("view.bigger", ["View", "Bigger"], "⌘+", own("Ctrl+Plus"), group: true),
            AppCommand("view.smaller", ["View", "Smaller"], "⌘-", own("Ctrl+Minus")),
            AppCommand("view.defaultSize", ["View", "Default Size"], "⌘0", own("Ctrl+0")),
            // (Ctrl+K alone is the client's, as every Ctrl with a letter is in the terminal: it cuts the line there.)
            AppCommand("view.clear", ["View", "Clear"], "⌘K", keys("Ctrl+Shift+K")),
            AppCommand("view.appearance.system", ["View", "Appearance", "System"], nil, plain, group: true),
            AppCommand("view.appearance.light", ["View", "Appearance", "Light"], nil, plain),
            AppCommand("view.appearance.dark", ["View", "Appearance", "Dark"], nil, plain),
            AppCommand("view.fullScreen", nil, nil, keys("F11"), as: ["View", "Full Screen"], group: true),

            // Window: the system's on Windows.
            AppCommand("window.minimize", ["Window", "Minimize"], "⌘M", .system("The button in the title bar, or Win+Down.")),
            AppCommand("window.zoom", ["Window", "Zoom"], nil, .system("The button in the title bar, a double click on the title bar, or Win+Up.")),
            AppCommand("window.front", ["Window", "Bring All to Front"], nil, .macOnly("Windows has no such order of an app's windows; the task bar shows them together.")),

            // The menu about DuckDB itself.
            AppCommand("duckdb.version", ["DuckDB", "DuckDB"], nil, plain),
            AppCommand("duckdb.documentation", ["DuckDB", "DuckDB Documentation"], nil, plain, group: true),
            AppCommand("duckdb.extensions", ["DuckDB", "Extensions…"], "⇧⌘E", .notYet("The window of extensions is not built on Windows yet (Ctrl+Shift+E is kept for it); INSTALL and LOAD work.")),
            AppCommand("duckdb.models", ["DuckDB", "Models…"], nil, plain),

            // Help.
            AppCommand("help.help", ["Help", "\(app) Help"], "⌘?", keys("F1")),
            AppCommand("help.client", ["Help", "The Command Line Client"], nil, plain, group: true),
        ]
    }()

    public static func command(_ id: String) -> AppCommand? { all.first { $0.id == id } }

    /// The Mac's menu bar as this list has it, in the form the help reads it in.
    public static var macMenu: HelpMenu {
        HelpMenu(items: all.compactMap { command in command.mac.map { HelpMenu.Item(path: $0, keys: command.macKeys) } })
    }

    /// The menu of the window for Windows, for the help: every command that is in it, with its keys.
    public static func windowsMenu(_ features: Set<WindowsFeature> = []) -> HelpMenu {
        HelpMenu(items: menu(features).flatMap { top in items(of: top).map { HelpMenu.Item(path: $0.path, keys: $0.keys.isEmpty ? nil : $0.keys.joined(separator: ", ")) } })
    }

    private static func items(of menu: [String: Any]) -> [(path: [String], keys: [String])] {
        (menu["items"] as? [[String: Any]] ?? []).flatMap { item -> [(path: [String], keys: [String])] in
            if item["items"] != nil { return items(of: item) }
            guard let path = item["path"] as? [String] else { return [] }
            return [(path, item["keys"] as? [String] ?? [])]
        }
    }

    /// The menu of the window for Windows as values: the menus in the Mac's order, each `{title, items}`; an item
    /// is a command `{id, title, path, keys, listens, group}` or a menu inside the menu `{title, items, group}`.
    public static func menu(_ features: Set<WindowsFeature> = []) -> [[String: Any]] {
        var tops: [String] = []
        var inside: [String: [[String: Any]]] = [:]
        for command in all {
            guard let path = command.menuPath, path.count >= 2 else { continue }
            if case .place(let feature) = command.windows, !features.contains(feature) { continue }
            var item: [String: Any] = ["id": command.id, "title": path[path.count - 1], "path": path, "keys": command.windowsKeys, "group": command.startsGroup]
            if case .menu(_, let listens) = command.windows { item["listens"] = listens }
            let top = path[0]
            if !tops.contains(top) { tops.append(top) }
            if path.count == 2 {
                inside[top, default: []].append(item)
            } else {
                // One level of menus inside a menu (Find, Appearance): the first command of it begins it.
                let name = path[1]
                if let index = inside[top]?.firstIndex(where: { $0["title"] as? String == name && $0["items"] != nil }) {
                    var sub = inside[top]![index]
                    item["group"] = false
                    sub["items"] = (sub["items"] as? [[String: Any]] ?? []) + [item]
                    inside[top]![index] = sub
                } else {
                    let group = command.startsGroup
                    item["group"] = false
                    inside[top, default: []].append(["title": name, "items": [item], "group": group])
                }
            }
        }
        return tops.map { ["title": $0, "items": inside[$0] ?? []] }
    }

    /// What is wrong with the keys on Windows, in words; a test wants nothing: a key twice, a key of the editor's
    /// or of another view's taken for something else, Ctrl+Alt with a letter (which is AltGr, and types characters
    /// on many keyboards).
    public static func keyProblems() -> [String] {
        var problems: [String] = []
        var seen: [String: String] = [:]
        for command in all {
            guard case .menu(let keys, let listens) = command.windows else { continue }
            for key in keys {
                if let other = seen[key] { problems.append("\(key) is the key of \(other) and of \(command.id)") }
                seen[key] = command.id
                if listens, editorKeys.contains(key) { problems.append("\(key), the key of \(command.id), is a key of the editor") }
                if listens, sharedKeys[key] == nil {
                    for view in viewKeys where view.keys.contains(key) { problems.append("\(key), the key of \(command.id), is a key of \(view.view)") }
                }
                let parts = key.components(separatedBy: "+")
                if parts.contains("Ctrl"), parts.contains("Alt") { problems.append("\(key), the key of \(command.id), is AltGr with a letter") }
            }
        }
        for key in sharedKeys.keys where seen[key] == nil || !viewKeys.contains(where: { $0.keys.contains(key) }) {
            problems.append("\(key) is said to be shared, and is not")
        }
        return problems
    }
}
