// What is around the three modes, without a window: the settings as lines (SettingsOutline), the commands with
// their keys on both platforms (AppCommands), the help's pages for Windows held against the menu and the settings
// that window is made from, the buttons of a line in the list of models, and what About says. The Mac's window
// is held against the same values in Tests/AppTests/HelpTests.swift.
import AppBasics
import Assistant
import Foundation
import Testing
@testable import Workbench

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

private func text(of folder: String, extensions: Set<String>) -> String {
    var text = ""
    guard let files = FileManager.default.enumerator(at: root.appendingPathComponent(folder), includingPropertiesForKeys: nil) else { return text }
    for case let url as URL in files where extensions.contains(url.pathExtension) && !url.path.replacingOccurrences(of: "\\", with: "/").contains("/Help/") {
        text += (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }
    return text
}

/// The code the window for Windows is made of: its own, and the shared code it shows the words of.
private let windowsSources: String = {
    text(of: "Windows/DUX", extensions: ["cs", "xaml"]) + ["Workbench", "Assistant", "AssistantLlama", "AppBasics", "DuxCore"].map { text(of: "Sources/" + $0, extensions: ["swift"]) }.joined()
}()

/// Figures as the core gives them on Windows (Sources/DuxCore/AroundCore.swift), with stand-ins: this test is
/// about the pages naming only what is given, not about the numbers.
private let figureNames = ["app", "version", "issues", "model.name", "model.download", "model.memory", "model.source", "model.licence", "model.minimum", "model.folder",
                           "ask.seconds", "ask.statement-seconds", "chart.rows", "map.rows", "archive.files", "archive.size", "preview.rows", "preview.time", "text.default", "text.smallest", "text.largest",
                           "folder.support", "folder.caches", "closed.count", "duckdb.version", "model.larger", "model.small.name", "model.small.download",
                           "load.disk-rate", "load.minute", "load.per-second", "load.warning"]

private let windowsPages: [HelpTopic: HelpDocument] = {
    var values = Dictionary(uniqueKeysWithValues: figureNames.map { ($0, "x") })
    values["app"] = AppIdentity.name
    values["issues"] = "https://github.com/duckdb/dux/issues"
    return HelpContent.documents(values: HelpValues(menu: AppCommands.windowsMenu(WindowsFeature.present), values: values), in: HelpContent.windowsDirectory(besideProgram: nil))
}()

@Suite struct TheSettingsAsLines {
    private let windows = AppPlatform.windows([])

    @Test func aSettingIsWrittenThroughTheOutlineUnderTheNameTheMacKeepsItUnder() {
        let store = MemoryDefaults()
        let outline = SettingsOutline(store: store, platform: windows)
        #expect(outline.set(AppSettings.Key.appearance, to: "dark") && outline.app.appearance == .dark)
        #expect(store.string(forKey: "Appearance") == "dark")
        #expect(outline.set(AppSettings.Key.fontSize, to: "16") && AppSettings(store: store).fontSize == 16)
        #expect(outline.set(AppSettings.Key.confirmClose, to: "false") && !AppSettings(store: store).confirmClose)
        #expect(outline.set(WorkbenchSettings.Key.defaultMode, to: WindowMode.terminal.rawValue) && WorkbenchSettings(store: store).defaultMode == .terminal)
        #expect(outline.set(WorkbenchSettings.Key.autoFormat, to: AutoFormatMode.onRun.rawValue) && WorkbenchSettings(store: store).autoFormat == .onRun)
        #expect(outline.set(WorkbenchSettings.Key.keywordCase, to: "lower") && WorkbenchSettings(store: store).keywordCase == .lower)
        #expect(outline.set(WorkbenchSettings.Key.formatOnPaste, to: "false") && !WorkbenchSettings(store: store).formatOnPaste)
        #expect(outline.set(WorkbenchSettings.Key.autoClosePairs, to: "false") && !WorkbenchSettings(store: store).autoClosePairs)
        #expect(outline.set(WorkbenchSettings.Key.autoinstallExtensions, to: "false") && !WorkbenchSettings(store: store).autoinstallExtensions)
        #expect(outline.set(AskSettings.Key.hidesQueryLog, to: "true") && AskSettings(store: store).hidesQueryLog)
        #expect(outline.set(WorkbenchSettings.Key.showColumnExplorer, to: "false") && !WorkbenchSettings(store: store).showColumnExplorer)
        // The lines read back what was set.
        let rows = SettingsPane.allCases.flatMap { outline.rows(for: $0) }
        func value(_ key: String) -> String? { rows.first { $0.key == key }?.value }
        #expect(value(AppSettings.Key.appearance) == "dark" && value(AppSettings.Key.fontSize) == "16" && value(AppSettings.Key.confirmClose) == "false")
        #expect(value(WorkbenchSettings.Key.autoFormat) == AutoFormatMode.onRun.rawValue && value(AskSettings.Key.hidesQueryLog) == "true")
    }

    @Test func whatIsNoneOfASettingsValuesIsNotWritten() {
        let store = MemoryDefaults()
        let outline = SettingsOutline(store: store, platform: windows)
        #expect(!outline.set(AppSettings.Key.appearance, to: "purple"))
        #expect(!outline.set(AppSettings.Key.fontSize, to: "400") && !outline.set(AppSettings.Key.fontSize, to: "big"))
        #expect(!outline.set(AppSettings.Key.confirmClose, to: "maybe"))
        #expect(!outline.set("NoSuchSetting", to: "true"))
        #expect(!outline.set(SettingsOutline.clearUnpacked, to: "true"))
        // A setting of the Mac's window that this window does not have cannot be set through it.
        #expect(!outline.set(WorkbenchSettings.Key.restoreWindows, to: "false") && !outline.set(WorkbenchSettings.Key.livePreview, to: "false"))
        #expect(store.written.isEmpty, "\(store.written)")
    }

    @Test func theWindowForWindowsHasTheLinesThatMeanSomethingThere() {
        let outline = SettingsOutline(store: MemoryDefaults(), platform: windows)
        func titles(_ pane: SettingsPane) -> [String] { outline.rows(for: pane).map(\.title) }
        #expect(titles(.general) == ["Appearance", "Text size", "Open new windows in", "Confirm before closing a running session", "Show the load of dux"])
        #expect(titles(.ask) == ["Models", "Hide the query log in Ask", "Unpacked files"])
        #expect(titles(.editor) == ["Format SQL", "Keywords:", "Format pasted statements", "Close brackets and quotes automatically"])
        #expect(titles(.data) == ["Show the Column Explorer beside results", "Keep previous results up to", "Install core extensions automatically when a query needs them"])
        // What it leaves out, each with why.
        let out = outline.leftOut()
        #expect(out.map(\.row.title).contains("Font") && out.map(\.row.title).contains("Keep results between launches") && out.map(\.row.title).contains("Preview queries while typing"))
        for line in out { #expect(!line.why.isEmpty) }
        // The Mac has every line; a part that arrives on Windows brings its lines.
        let mac = SettingsOutline(store: MemoryDefaults(), platform: .mac)
        #expect(mac.leftOut().isEmpty)
        for pane in SettingsPane.allCases { #expect(mac.rows(for: pane) == mac.allRows(for: pane)) }
        let later = SettingsOutline(store: MemoryDefaults(), platform: .windows([.livePreview, .editorHelp, .updates]))
        // (All but the markers of a statement's parts, which the window for Windows does not draw.)
        #expect(later.rows(for: .editor).map(\.key) == mac.rows(for: .editor).map(\.key).filter { $0 != WorkbenchSettings.Key.showPreviewMarkers })
        #expect(later.rows(for: .general).last?.key == SettingsOutline.updatesKey && later.rows(for: .general).last?.control == .place)
        // Windows and tabs that are kept between launches bring what is set about them, in the Mac's places.
        let kept = SettingsOutline(store: MemoryDefaults(), platform: .windows([.session]))
        #expect(kept.rows(for: .general).map(\.title) == ["Appearance", "Text size", "When dux opens", "Open new windows in", "Confirm before closing a running session", "Show the load of dux"])
        #expect(kept.rows(for: .data).map(\.title) == ["Reattach databases from the last session", "Keep scratch databases on disk between launches", "Show the Column Explorer beside results",
                                                       "Keep previous results up to", "Install core extensions automatically when a query needs them"])
        #expect(kept.set(WorkbenchSettings.Key.restoreWindows, to: "false") && !kept.workbench.restoreWindows)
        #expect(kept.set(WorkbenchSettings.Key.keepScratchOnDisk, to: "true") && kept.workbench.keepScratchOnDisk)
        #expect(WindowsFeature.present.contains(.session))
    }

    @Test func theEditorsPreviewAndItsHelpHaveTheirLinesOnWindows() {
        // What the window for Windows has today: the live preview with its rows, its time and the remote files,
        // the card of a name and the signature. The markers of a statement's parts are not there, and say why.
        let store = MemoryDefaults()
        let outline = SettingsOutline(store: store, platform: .windows(WindowsFeature.present))
        #expect(outline.rows(for: .editor).map(\.title) == ["Preview queries while typing", "Rows of a live preview", "Time budget of a live preview", "Preview remote files while typing:",
                                                            "Format SQL", "Keywords:", "Format pasted statements", "Show documentation when the pointer rests on a name",
                                                            "Show a function’s signature while typing its arguments", "Close brackets and quotes automatically"])
        #expect(outline.rows(for: .general).last?.key == SettingsOutline.updatesKey)
        let out = outline.leftOut()
        #expect(out.contains { $0.row.key == WorkbenchSettings.Key.showPreviewMarkers && $0.why.contains("not built on Windows yet") })
        #expect(!out.contains { $0.row.key == WorkbenchSettings.Key.livePreview || $0.row.key == WorkbenchSettings.Key.signatureHelp })
        // They are the settings the editor reads, under the Mac's names; the lines under the preview rest without it.
        #expect(outline.set(WorkbenchSettings.Key.livePreview, to: "false") && !WorkbenchSettings(store: store).livePreview)
        #expect(outline.rows(for: .editor)[1].isEnabled == false && outline.rows(for: .editor)[3].isEnabled == false)
        #expect(outline.set(WorkbenchSettings.Key.previewRowLimit, to: "100") && WorkbenchSettings(store: store).previewPolicy.rowLimit == 100)
        #expect(outline.set(WorkbenchSettings.Key.remotePreviews, to: "off") && WorkbenchSettings(store: store).previewPolicy.remotePreviews == .off)
        #expect(outline.set(WorkbenchSettings.Key.signatureHelp, to: "false") && !WorkbenchSettings(store: store).showSignatureHelp)
        #expect(outline.set(WorkbenchSettings.Key.hoverDocumentation, to: "false") && !WorkbenchSettings(store: store).showHoverDocumentation)
        #expect(!outline.set(WorkbenchSettings.Key.showPreviewMarkers, to: "false"))
    }

    @Test func theLinesAsValuesSayTheComputerNotTheMac() throws {
        let outline = SettingsOutline(store: MemoryDefaults(), platform: windows)
        let panes = outline.described()
        #expect(panes.map { $0["title"] as? String } == ["General", "Ask", "SQL Editor", "Data"])
        #expect(panes.map { $0["help"] as? String } == ["help:settings#general", "help:settings#ask", "help:settings#sql-editor", "help:settings#data"])
        let data = try JSONSerialization.data(withJSONObject: panes)
        let written = String(decoding: data, as: UTF8.self)
        #expect(!written.contains("Mac") && !written.contains("⌘") && !written.contains("⌥") && !written.contains("⇧"), "\(written)")
        let general = try #require(panes[0]["rows"] as? [[String: Any]])
        #expect(general[0]["kind"] as? String == "choice" && (general[0]["choices"] as? [[String: String]])?.map { $0["title"] } == ["System", "Light", "Dark"])
        #expect(general[1]["kind"] as? String == "number" && general[1]["least"] as? Int == Int(AppSettings.fontSizes.lowerBound) && general[1]["unit"] as? String == "pt")
        let editor = try #require(panes[2]["rows"] as? [[String: Any]])
        #expect((editor[0]["choices"] as? [[String: String]])?.last?["title"] == "Only with Format SQL (Ctrl+Shift+F)")
        #expect(SettingsOutline.title(.never, platform: .mac) == "Only with Format SQL (⌥⌘L)")
        #expect(AppPlatform.windows([]).here("Needs more memory than this Mac has") == "Needs more memory than this computer has" && AppPlatform.mac.here("this Mac") == "this Mac")
    }
}

@Suite struct TheCommandsAndTheirKeys {
    @Test func noKeyOnWindowsIsThereTwiceOrTakenFromTheEditor() {
        #expect(AppCommands.keyProblems().isEmpty, "\(AppCommands.keyProblems())")
        #expect(Set(AppCommands.all.map(\.id)).count == AppCommands.all.count)
        // The earlier results and the kept preview have keys of their own, none of them the editor's, the grid's
        // or a map's; Alt+Left alone is also a page's way back, and nothing else is shared.
        #expect(AppCommands.command("query.keep")?.windowsKeys == ["Ctrl+D"] && AppCommands.command("query.older")?.windowsKeys == ["Alt+Left"])
        #expect(AppCommands.command("query.newer")?.windowsKeys == ["Alt+Right"] && AppCommands.command("query.latest")?.windowsKeys == ["Alt+Home"])
        #expect(Array(AppCommands.sharedKeys.keys) == ["Alt+Left"])
        #expect(AppCommands.command("help.help")?.windowsKeys == ["F1"] && AppCommands.editorKeys.contains("Shift+F1") && !AppCommands.editorKeys.contains("F1"))
        // The keys the editor has for itself stay what they are.
        func keys(_ id: String) -> [String] { AppCommands.command(id)?.windowsKeys ?? [] }
        #expect(keys("query.run") == ["Ctrl+Enter", "F5"] && keys("query.runAll") == ["Ctrl+Shift+Enter"] && keys("query.format") == ["Ctrl+Shift+F"] && keys("query.formatAll") == ["Shift+Alt+F"])
        #expect(keys("view.sidebar") == ["Ctrl+B"] && keys("view.bigger") == ["Ctrl+Plus"] && keys("view.smaller") == ["Ctrl+Minus"] && keys("view.defaultSize") == ["Ctrl+0"])
        // And the ones that are usual on Windows.
        #expect(keys("app.settings") == ["Ctrl+,"] && keys("help.help") == ["F1"] && keys("file.open") == ["Ctrl+O"] && keys("file.newWindow") == ["Ctrl+N"] && keys("file.closeTab") == ["Ctrl+W"])
        #expect(keys("edit.redo") == ["Ctrl+Y"] && keys("edit.replace") == ["Ctrl+H"] && keys("view.fullScreen") == ["F11"] && keys("query.nextTab") == ["Ctrl+Tab"])
        // The editor's helps: the menu names the editor's own keys and listens for Live Preview itself. F1 is the
        // help's alone; what a name is, is asked with Shift+F1, which no command may take.
        #expect(keys("query.livePreview") == ["Ctrl+Shift+L"] && keys("query.rename") == ["F2"] && keys("query.definition") == ["F12"] && keys("query.applyFix") == ["Alt+Enter", "Ctrl+."])
        #expect(!AppCommands.editorKeys.contains("F1") && AppCommands.editorKeys.contains("Shift+F1"))
        for id in ["query.rename", "query.definition", "query.applyFix"] {
            guard case .menu(_, let listens)? = AppCommands.command(id)?.windows else { Issue.record("\(id) is not in the menu"); continue }
            #expect(!listens)
        }
        for key in ["F2", "F12", "Alt+Enter", "Ctrl+.", "Ctrl+Shift+\\", "Shift+Alt+Right", "Shift+Alt+Left", "Shift+Alt+Down", "Shift+Alt+Up"] { #expect(AppCommands.editorKeys.contains(key), "\(key)") }
    }

    @Test func everyCommandOfTheMacIsInTheMenuOrSaysWhyNot() {
        var inMenu = 0
        for command in AppCommands.all {
            switch command.windows {
            case .menu:
                inMenu += 1
                #expect((command.menuPath?.count ?? 0) >= 2, "\(command.id) has no place in the menu")
            case .system(let how): #expect(!how.isEmpty && command.mac != nil)
            case .macOnly(let why): #expect(!why.isEmpty && command.mac != nil)
            case .notYet(let why): #expect(!why.isEmpty && command.mac != nil)
            case .place: #expect(command.menuPath != nil)
            }
        }
        #expect(inMenu >= 45, "\(inMenu) commands are in the menu")
    }

    @Test func theMenuForWindowsHasTheMacsMenusInTheirOrder() throws {
        let menus = AppCommands.menu([])
        #expect(menus.map { $0["title"] as? String } == ["dux", "File", "Edit", "Query", "View", "DuckDB", "Help"])
        let file = try #require(menus[1]["items"] as? [[String: Any]])
        #expect(file.map { $0["title"] as? String } == ["New Window", "New Tab", "New Terminal Window", "Open…", "Open Recent", "New Database File…", "Save Database As…", "Save Database…", "Attach Database…",
                                                          "Reopen Closed Query Tab", "Reopen Closed Window", "Reopen Windows from Last Session", "Close Tab", "Close Window"])
        // A line is above a group; a menu inside a menu has its commands.
        #expect(file[3]["group"] as? Bool == true && file[1]["group"] as? Bool == false)
        let edit = try #require(menus[2]["items"] as? [[String: Any]])
        let find = try #require(edit.last?["items"] as? [[String: Any]])
        #expect(edit.last?["title"] as? String == "Find" && find.map { $0["id"] as? String } == ["edit.find", "edit.replace", "edit.useSelection"])
        // The Column Explorer is in View, where the Mac has it, with a key the window listens for.
        let view = try #require(menus[4]["items"] as? [[String: Any]])
        #expect(view.map { $0["id"] as? String }.prefix(6) == ["view.ask", "view.editor", "view.terminal", "view.sidebar", "view.columnExplorer", "view.hideQueryLog"])
        #expect(AppCommands.command("view.columnExplorer")?.windowsKeys == ["Ctrl+I"] && AppCommands.command("view.columnExplorer")?.macKeys == "⌘I")
        // The window listens only for the keys nothing else in it has.
        func listens(_ id: String) -> Bool? { (menus.flatMap { $0["items"] as? [[String: Any]] ?? [] }).first { $0["id"] as? String == id }?["listens"] as? Bool }
        #expect(listens("app.settings") == true && listens("help.help") == true && listens("file.newTab") == false && listens("view.columnExplorer") == true)
        // Use Selection for Find is the editor's own key, in the menu where Find is; Clear is a key the window
        // listens for (with Shift: Ctrl+K alone is the client's in the terminal), where the Mac has the command.
        #expect(AppCommands.command("edit.useSelection")?.windowsKeys == ["Ctrl+F3"] && AppCommands.editorKeys.contains("Ctrl+F3") && (find.last?["listens"] as? Bool) == false)
        #expect(AppCommands.command("view.clear")?.windowsKeys == ["Ctrl+Shift+K"] && listens("view.clear") == true && view.contains { $0["id"] as? String == "view.clear" })
        // The updater's command has its place, which is empty until the updater is there.
        let app = try #require(menus[0]["items"] as? [[String: Any]])
        #expect(app.map { $0["id"] as? String } == ["app.about", "app.settings"])
        let later = try #require(AppCommands.menu([.updates])[0]["items"] as? [[String: Any]])
        #expect(later.map { $0["id"] as? String } == ["app.about", "app.updates", "app.settings"])
        // For the help: the paths with their keys.
        let help = AppCommands.windowsMenu([])
        #expect(help.item("dux > Settings…")?.keys == "Ctrl+," && help.item("Query > Run")?.keys == "Ctrl+Enter, F5" && help.item("View > Appearance > Dark") != nil)
        #expect(help.item("File > Save Database…")?.keys == "Ctrl+S" && AppCommands.macMenu.item("File > Save Database…")?.keys == "⌘S")
        #expect(help.item("File > Save Database As…")?.keys == "Ctrl+Shift+S" && help.item("File > Reopen Closed Window") != nil && help.item("Query > Keep Result")?.keys == "Ctrl+D")
        #expect(help.item("Edit > Find > Use Selection for Find")?.keys == "Ctrl+F3" && help.item("View > Clear")?.keys == "Ctrl+Shift+K")
    }

    /// View > Clear in a terminal, on both platforms: at its prompt the program is asked to clear the screen and
    /// draw the prompt again (Ctrl-L), and only the lines above are forgotten by the window; a program that is
    /// busy, or has ended, is typed nothing, and the window empties the screen itself.
    @Test func clearAsksTheProgramAtItsPromptAndClearsTheScreenItselfOtherwise() {
        #expect(TerminalClear.way(isRunning: true, readsKeysItself: true) == .byTheProgram)
        #expect(TerminalClear.way(isRunning: true, readsKeysItself: false) == .byTheWindow)
        #expect(TerminalClear.way(isRunning: false, readsKeysItself: false) == .byTheWindow && TerminalClear.way(isRunning: false, readsKeysItself: true) == .byTheWindow)
        #expect(TerminalClear.byTheProgram.typed == [0x0c] && TerminalClear.byTheProgram.fed == "\u{1b}[3J")
        #expect(TerminalClear.byTheWindow.typed.isEmpty && TerminalClear.byTheWindow.fed == "\u{1b}[3J\u{1b}[2J\u{1b}[H")
    }
}

@Suite struct TheHelpForWindows {
    @Test func everyPageReadsCleanlyWithTheWindowsMenuAndFigures() {
        let directory = HelpContent.windowsDirectory(besideProgram: nil)
        #expect(directory != nil)
        // Every file in the folder is a topic, and every topic has its file.
        #expect(Set((try? FileManager.default.contentsOfDirectory(atPath: directory?.path ?? "")) ?? []) == Set(HelpTopic.onWindows.map { $0.rawValue + ".md" }))
        for topic in HelpTopic.onWindows {
            let page = windowsPages[topic] ?? HelpDocument()
            #expect(page.problems.isEmpty, "windows/\(topic.rawValue).md: \(page.problems)")
            #expect(page.title == topic.title)
            #expect(!page.plainText.contains("⌘") && !page.plainText.contains("Finder") && !page.plainText.contains("this Mac"), "windows/\(topic.rawValue).md speaks of the Mac's window")
        }
    }

    @Test func whatThePagesNameIsInTheWindow() {
        let outline = SettingsOutline(store: MemoryDefaults(), platform: .windows(WindowsFeature.present))
        var names: [String: Set<String>] = [:]
        for pane in SettingsPane.allCases {
            for row in outline.rows(for: pane) {
                var own = [row.title, row.label ?? ""]
                if case .button(let title) = row.control { own.append(title) }
                for name in own where !name.isEmpty { names[pane.title, default: []].insert(name.hasSuffix(":") ? String(name.dropLast()) : name) }
            }
        }
        var buttons = 0, settings = 0, commands = 0
        for topic in HelpTopic.onWindows {
            for mention in windowsPages[topic]?.mentions ?? [] {
                switch mention {
                case .menu, .key: commands += 1
                case .ui(let title):
                    buttons += 1
                    #expect(windowsSources.contains("\"" + title + "\""), "windows/\(topic.rawValue).md names \"\(title)\", which the window's code does not have under that name")
                case .setting(let pane, let name):
                    settings += 1
                    #expect(names[pane]?.contains(name) == true, "windows/\(topic.rawValue).md: the \(pane) section of Settings has no \"\(name)\"")
                case .value: break
                }
            }
        }
        #expect(buttons >= 20 && settings >= 12 && commands >= 30, "\(buttons) buttons, \(settings) settings, \(commands) commands")
        // The other way: every line of Settings is explained, every section has its part, every "?" a place.
        let page = windowsPages[.settings] ?? HelpDocument()
        for pane in SettingsPane.allCases {
            #expect(page.anchors[HelpPlace(pane).link.anchor ?? ""] != nil, "windows/settings.md has no part for \(pane.title)")
            for row in outline.rows(for: pane) where row.control != .models {
                // (The line about updates is the updater's own switch, in the outline's words.)
                let wanted: String
                if case .button(let title) = row.control { wanted = title } else { wanted = row.title.hasSuffix(":") ? String(row.title.dropLast()) : row.title }
                #expect(page.mentions.contains(.setting(pane: pane.title, name: wanted)), "windows/settings.md does not explain \"\(wanted)\"")
            }
        }
        for place in HelpPlace.allCases {
            let link = place.link
            #expect(windowsPages[link.topic] != nil && (link.anchor.map { windowsPages[link.topic]?.anchors[$0] != nil } ?? true), "\(place.rawValue) opens \(link.written), which the pages for Windows do not have")
        }
    }

    @Test func thePagesLeadIntoTheHelpAndHaveNoFigureTypedIn() throws {
        let address = try NSRegularExpression(pattern: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s)>\]|"'`]+"#)
        let figure = try NSRegularExpression(pattern: #"\d[\d,.]*\s?(GB|MB|KB|ms\b|seconds?\b|minutes?\b|hours?\b|days?\b|rows\b|files\b|views\b|steps\b|statements\b|points\b|tokens\b)"#)
        let directory = HelpContent.windowsDirectory(besideProgram: nil)
        for topic in HelpTopic.onWindows {
            let file = HelpContent.file(topic, in: directory) ?? ""
            let whole = NSRange(file.startIndex..., in: file)
            #expect(address.firstMatch(in: file, range: whole) == nil, "windows/\(topic.rawValue).md has a web address typed into it")
            #expect(figure.firstMatch(in: file, range: whole) == nil, "windows/\(topic.rawValue).md has a figure typed into it")
            #expect(!file.contains("!["))
            for destination in windowsPages[topic]?.links ?? [] {
                if let link = HelpLink(destination) {
                    #expect(link.anchor.map { windowsPages[link.topic]?.anchors[$0] != nil } ?? true, "windows/\(topic.rawValue).md leads to \(destination), which is not there")
                } else {
                    #expect(destination == "https://github.com/duckdb/dux/issues", "windows/\(topic.rawValue).md leads to \(destination)")
                }
            }
        }
    }

    @Test func thePrivacyPageSaysWhatLeavesTheComputerOnWindows() {
        let page = windowsPages[.privacy]?.plainText ?? ""
        // What uses the network there: the model's download, extensions, remote files, the browser. No updater.
        #expect(page.contains("The model download") && page.contains("DuckDB extensions") && page.contains("Remote files and databases") && page.contains("Your browser opens them"))
        // The updater: what it asks, how often, and that it can be switched off.
        #expect(page.contains("Looking for updates") && page.contains("About once a day") && page.contains("Check for updates automatically"))
        #expect(!page.contains("Sparkle") && !page.contains("Keychain") && !page.contains("FileVault") && !page.contains("Quick Look"))
        #expect(windowsPages[.updates]?.plainText.contains("nothing about you, this computer or your data") == true)
    }

    @Test func aPageAsValuesHasItsPiecesItsLinksAndTheMarksOfASearch() throws {
        let page = HelpOutline.page(.settings, windowsPages[.settings] ?? HelpDocument(), marking: ["appearance"])
        #expect(page["title"] as? String == "Settings" && page["id"] as? String == "settings")
        let pieces = try #require(page["pieces"] as? [[String: Any]])
        let heading = try #require(pieces.first { $0["anchor"] as? String == "general" })
        #expect(heading["kind"] as? String == "h" && heading["text"] as? String == "General" && heading["level"] as? Int == 2)
        let list = try #require(pieces.first { $0["kind"] as? String == "list" })
        let first = try #require((list["items"] as? [[String: Any]])?.first)
        #expect((first["runs"] as? [[String: Any]])?.first?["s"] as? String == "Appearance")
        #expect((first["marks"] as? [Int])?.prefix(2) == [0, 10])
        #expect(HelpOutline.topics().count == HelpTopic.onWindows.count && HelpOutline.topics().first?["title"] as? String == HelpTopic.gettingStarted.title)
        // A search finds the part, and says the words to mark.
        let found = HelpOutline.search("unpacked archives", in: windowsPages)
        let hits = try #require(found["hits"] as? [[String: Any]])
        #expect(!hits.isEmpty && found["words"] as? [String] == ["unpacked", "archives"])
        #expect((HelpOutline.search("zzzqqq", in: windowsPages)["hits"] as? [[String: Any]])?.isEmpty == true)
        // A link leads into the help or to the web, and nowhere else.
        let place = HelpOutline.destination("help:settings#ask", in: windowsPages)
        #expect(place["topic"] as? String == "settings" && place["piece"] as? Int == windowsPages[.settings]?.anchors["ask"])
        #expect(HelpOutline.destination("https://duckdb.org/docs/stable/", in: windowsPages)["url"] as? String == "https://duckdb.org/docs/stable/")
        #expect(HelpOutline.destination("file:///C:/Windows/System32/calc.exe", in: windowsPages).isEmpty && HelpOutline.destination("http://plain.example", in: windowsPages).isEmpty)
    }
}

@Suite struct TheButtonsOfAModelsLine {
    private func row(_ state: ModelState, fits: Bool = true, chosen: Bool = false) -> ModelSetupModel.Row {
        let entry = ModelEntry(id: "slide-rule", name: "Slide Rule", publisher: "Test", licence: "Apache 2.0", downloadBytes: 1 << 30, memoryBytes: 2 << 30, recommendedTier: .gb16, contextTokens: 4_096)
        return ModelSetupModel.Row(entry: entry, state: state, isRecommended: false, fits: fits, isChosen: chosen, secondsLeft: nil)
    }

    @Test func everyStateHasTheButtonsTheMacsListHas() {
        typealias Button = ModelSetupModel.Row.Button
        var controls = row(.notDownloaded).controls()
        #expect(controls.primary == Button(title: "Download", action: .download) && controls.secondary == nil && controls.bar == .none && !controls.isProblem)
        controls = row(.notDownloaded, fits: false).controls()
        #expect(controls.primary?.isEnabled == false && controls.isProblem)
        controls = row(.downloading(received: 1 << 28, total: 1 << 30, isPaused: false)).controls()
        #expect(controls.primary == Button(title: "Pause", action: .pause) && controls.secondary?.title == "Cancel" && controls.secondary?.label == "Cancel Download" && controls.secondary?.action == .delete)
        #expect(controls.bar == .fraction(0.25))
        #expect(row(.downloading(received: 1 << 28, total: 1 << 30, isPaused: false)).controls(prominent: true).secondary == Button(title: "Cancel Download", action: .delete))
        controls = row(.downloading(received: 1 << 28, total: 1 << 30, isPaused: true)).controls()
        #expect(controls.primary == Button(title: "Resume", action: .download))
        // (Part of a model that cannot run here can only be given up.)
        controls = row(.downloading(received: 1 << 28, total: 1 << 30, isPaused: true), fits: false).controls()
        #expect(controls.primary == nil && controls.secondary?.action == .delete)
        controls = row(.verifying).controls()
        #expect(controls.primary == nil && controls.secondary == nil && controls.bar == .busy)
        controls = row(.ready).controls()
        #expect(controls.primary == Button(title: "Use", action: .choose) && controls.secondary == Button(title: "Delete", action: .delete))
        #expect(row(.ready, chosen: true).controls().primary == nil)
        controls = row(.failed(.network("lost"), received: 0)).controls()
        #expect(controls.primary == Button(title: "Try Again", action: .download) && controls.secondary == nil && controls.isProblem)
        controls = row(.failed(.network("lost"), received: 5)).controls()
        #expect(controls.primary == Button(title: "Resume", action: .download) && controls.secondary?.action == .delete)
    }

    @Test func whatAboutSays() {
        #expect(AboutOutline.credits(platform: .mac, duckdb: "v2.0.1") ==
            "\(AppIdentity.longName)\nDuckDB in windows of its own: an editor with live results, and the command line client.\nWith DuckDB 2.0.1 inside. Terminal emulation: SwiftTerm. Updates: Sparkle.")
        let about = AboutOutline.windows(version: "1.2.3", build: nil, duckdb: "v2.0.1", features: [], licenses: root.appendingPathComponent("no-such-folder"))
        #expect(about["name"] as? String == AppIdentity.name && (about["version"] as? String)?.contains("1.2.3") == true)
        #expect((about["credits"] as? String)?.contains("With DuckDB 2.0.1 inside.") == true && (about["credits"] as? String)?.contains("Sparkle") == false)
        #expect((about["line"] as? String)?.contains("dux") == true && (about["line"] as? String)?.contains(".app") == false)
        // Every part that others made is named; a licence that is not beside the program is not offered.
        let parts = about["parts"] as? [[String: Any]] ?? []
        #expect(parts.map { $0["name"] as? String } == ["DuckDB", "llama.cpp", "SwiftTerm", "Vega", "Vega-Lite", "D3", "DuckDB documentation", "Palmer penguins", "Natural Earth"])
        #expect(parts.allSatisfy { $0["file"] == nil })
        // The files the build puts there are the ones named here.
        let script = (try? String(contentsOf: root.appendingPathComponent("scripts/build-windows.ps1"), encoding: .utf8)) ?? ""
        for part in AboutOutline.windowsParts { #expect(script.contains("'\(part.file)'"), "scripts/build-windows.ps1 does not copy \(part.file)") }
    }
}
