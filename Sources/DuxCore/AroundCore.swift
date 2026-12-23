// What is around the three modes, for the window of dux for Windows: the settings, the menu with its commands
// and keys, the built-in help, About, and the list of models. Everything here is the shared code's: the lines of
// the settings and what each is set to (Workbench's SettingsOutline, over the same preferences as on the Mac), the
// commands (AppCommands), the help's pages and its search (HelpDocument, HelpOutline), the models (ModelSetupModel,
// ModelsOutline). The window shows what these say and sends back what was chosen.
#if os(Windows)
import AppBasics
import Assistant
import AssistantLlama
import ClientIdentity
import DuckDBEngine
import Foundation
import SystemLoad
import Workbench

extension Core {
    /// What of the Mac's window this one has, where a setting or a command waits for it: `WindowsFeature.present`
    /// in Workbench is the one place to say so when a part arrives. The editor's live preview and its
    /// documentation are there: their lines in Settings are the editor's own settings (`Editing` reads the same
    /// preferences), and Live Preview in the menu is the editor's Live button. The updater is there: its line in
    /// Settings is the row `SUEnableAutomaticChecks` of General and its command `app.updates`; the window fills
    /// both with the updater's own controls.
    static let features = WindowsFeature.present
    static let platform = AppPlatform.windows(features)

    static var outline: SettingsOutline { SettingsOutline(store: Preferences.store, platform: platform) }

    /// The folder the program is in.
    static var besideProgram: URL? { Bundle.main.executableURL?.deletingLastPathComponent() }

    /// What every part of the window follows: the appearance that was chosen.
    func aroundState() -> [String: Any] {
        ["appearance": Core.outline.app.appearance.rawValue, "confirmClose": Core.outline.app.confirmClose, "showsLoad": Core.outline.app.showsLoad]
    }

    // MARK: the menu

    /// The menu as it is now: the commands (AppCommands), and which of them are ticked, grey or called otherwise.
    private func menuState() -> [String: Any] {
        let outline = Core.outline
        var checked: [String] = ["view.appearance." + outline.app.appearance.rawValue, mode == "ask" ? "view.ask" : mode == "terminal" ? "view.terminal" : "view.editor"]
        if outline.ask.hidesQueryLog { checked.append("view.hideQueryLog") }
        if outline.workbench.livePreview { checked.append("query.livePreview") }
        var disabled: [String] = ["duckdb.version"]
        if mode != "sql" {
            disabled += ["query.run", "query.runAll", "query.cancel", "query.livePreview", "query.format", "query.formatAll", "query.selectStatement",
                         "query.rename", "query.definition", "query.applyFix", "query.nextTab", "query.previousTab",
                         "file.closeTab", "edit.find", "edit.replace", "edit.useSelection", "view.bigger", "view.smaller", "view.defaultSize"]
        } else {
            if model.tabs.count < 2 { disabled += ["query.nextTab", "query.previousTab", "file.closeTab"] }
            if model.selectedTab?.isRunning != true { disabled.append("query.cancel") }
        }
        // (Clear is the terminal's, as on the Mac.)
        if mode == "terminal" { disabled += ["file.newTab", "file.attach", "view.sidebar", "query.renameTab"] } else { disabled.append("view.clear") }
        if model.closedTabs.isEmpty || mode == "terminal" { disabled.append("file.reopenTab") }
        if model.phase != .open { disabled.append("file.attach") }
        disabled += historyDisabled()
        if setup == nil { disabled.append("duckdb.models") }
        var titles: [String: String] = ["duckdb.version": "DuckDB " + (engine.libraryVersion.hasPrefix("v") ? String(engine.libraryVersion.dropFirst()) : engine.libraryVersion), "file.newTab": mode == "ask" ? "New Conversation" : "New Query Tab"]
        // (As on the Mac: with a conversation in front the command names it.)
        if mode == "ask" { titles["query.renameTab"] = "Rename Conversation…" }
        if let shown = sidebarState()["shown"] as? Bool { titles["view.sidebar"] = shown ? "Hide Sidebar" : "Show Sidebar" }
        let recent = filesMenu(disabled: &disabled, titles: &titles)
        explorer.menu(titles: &titles, disabled: &disabled)
        return ["menus": AppCommands.menu(Core.features), "checked": checked, "disabled": disabled, "titles": titles, "recent": recent, "clearRecent": "Clear Menu"]
    }

    /// A command of the menu that is the core's to do; the window does the others (a dialog, a picker, the editor).
    private func perform(_ id: String, _ command: [String: Any]) -> [String: Any] {
        switch id {
        case "file.newTab":
            // (As on the Mac: with a conversation in front it is a new conversation, else a new query tab.)
            if mode == "ask" { if !model.ask.turns.isEmpty { _ = model.newConversation() } } else if mode == "sql" { newTab(text: "", title: nil, run: false) }
        case "file.newTerminalWindow":
            launch(with: ["--terminal"])
        case "file.reopenTab":
            guard mode != "terminal", model.reopenClosedTab() != nil else { return ["done": false] }
            mode = "sql"
        case "query.nextTab", "query.previousTab":
            let count = model.tabs.count
            guard mode == "sql", count > 1 else { return ["done": false] }
            model.select((model.selectedIndex + (id == "query.nextTab" ? 1 : count - 1)) % count)
        case "query.renameTab":
            guard let title = command["title"] as? String, mode != "terminal" else { return ["done": false] }
            if mode == "ask" {
                model.rename(model.ask, to: title)
            } else {
                guard let tab = model.selectedTab else { return ["done": false] }
                model.rename(tab, to: title)
            }
        case "view.hideQueryLog":
            Core.outline.ask.hidesQueryLog.toggle()
        case "query.livePreview":
            // (The same setting as the editor's Live button and the line in Settings.)
            guard mode == "sql" else { return ["done": false] }
            Core.outline.workbench.livePreview.toggle()
            editorSettingsChanged()
        default:
            guard historyPerform(id) == true else { return ["done": false] }
        }
        changed()
        return ["done": true]
    }

    // MARK: the help

    /// The help's pages for Windows, read once: the files beside the program, filled with this window's menu and
    /// the app's own figures.
    private static var helpPages: [HelpTopic: HelpDocument]?

    func helpDocuments() -> [HelpTopic: HelpDocument] {
        if let pages = Core.helpPages { return pages }
        let values = HelpValues(menu: AppCommands.windowsMenu(Core.features), values: WindowsHelp.figures(home: home, environment: environment, duckdb: engine.libraryVersion))
        let pages = HelpContent.documents(values: values, in: HelpContent.windowsDirectory())
        Core.helpPages = pages
        for (topic, page) in pages where !page.problems.isEmpty { Log.line("help: \(topic.rawValue): \(page.problems.joined(separator: "; "))") }
        return pages
    }

    // MARK: closing

    /// The question before the window is closed while DuckDB runs in its terminal; nothing when there is none to ask.
    /// (And the questions that follow it: SessionCore.swift.)
    private func closeQuestion() -> [String: Any] { nextCloseQuestion() }

    // MARK: the commands

    /// The commands of what is around the modes; `nil` for a name that is not one of them.
    func aroundCommand(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        switch name {
        case "settings":
            var panes = Core.outline.described()
            // (What the unpacked archives take stands beside the button that clears them.)
            let bytes = AskArchive.size()
            for pane in panes.indices {
                guard var rows = panes[pane]["rows"] as? [[String: Any]] else { continue }
                for row in rows.indices where rows[row]["key"] as? String == SettingsOutline.clearUnpacked {
                    rows[row]["value"] = SettingsOutline.unpackedStatus(bytes: bytes)
                    rows[row]["enabled"] = bytes > 0
                }
                panes[pane]["rows"] = rows
            }
            return ["panes": panes, "title": "Settings", "version": aboutState()["line"] ?? ""]
        case "settingSet":
            let done = Core.outline.set(text("key"), to: text("value"))
            editorSettingsChanged()
            applyResultBudget()
            changed()
            return ["done": done]
        case "settingsAction":
            guard text("key") == SettingsOutline.clearUnpacked else { return ["done": false] }
            AskArchive.clear()
            return ["done": true]
        case "menu":
            return menuState()
        case "command":
            return perform(text("id"), command)
        case "help":
            let pages = helpDocuments()
            let topic = HelpTopic(rawValue: text("topic")) ?? .gettingStarted
            let words = HelpSearch.words(text("words"))
            var answer: [String: Any] = ["topics": HelpOutline.topics(), "page": HelpOutline.page(topic, pages[topic] ?? HelpDocument(), marking: words),
                                         "title": "\(Core.appName) Help", "search": "Search Help"]
            if let link = HelpLink(text("link")) {
                answer["page"] = HelpOutline.page(link.topic, pages[link.topic] ?? HelpDocument(), marking: words)
                if let anchor = link.anchor, let piece = pages[link.topic]?.anchors[anchor] { answer["piece"] = piece }
            }
            return answer
        case "helpSearch":
            return HelpOutline.search(text("query"), in: helpDocuments())
        case "helpLink":
            return HelpOutline.destination(text("to"), in: helpDocuments())
        case "about":
            return aboutState()
        case "models":
            guard let setup else { return ["unavailable": unavailable ?? "Ask is not available in this copy of \(Core.appName). The SQL editor and the terminal work without it."] }
            return ModelsOutline.list(setup, platform: Core.platform, message: importProblem)
        case "modelAction":
            guard let setup else { return ["done": false] }
            let id = text("id")
            importProblem = nil
            switch ModelSetupModel.Row.Action(rawValue: text("action")) {
            case .download: setup.download(id)
            case .pause: setup.pause(id)
            case .choose: setup.choose(id)
            case .delete:
                Task { @MainActor in
                    await setup.delete(id)
                    changed()
                }
            case nil: return ["done": false]
            }
            changed()
            return ["done": true]
        case "modelImport":
            guard let setup else { return ["done": false] }
            let file = URL(fileURLWithPath: text("path"))
            Task { @MainActor in
                importProblem = await setup.importModel(at: file)
                changed()
            }
            return ["done": true]
        case "closeQuestion":
            return closeQuestion()
        case "closeAnswered":
            closeAnswered(kind: text("kind"), answer: text("answer"), doNotAskAgain: flag("doNotAskAgain"))
            return [:]
        default:
            return nil
        }
    }

    private func aboutState() -> [String: Any] {
        AboutOutline.windows(version: UserAgent.version, build: nil, duckdb: engine.libraryVersion, features: Core.features,
                             licenses: Core.besideProgram?.appendingPathComponent("Licenses", isDirectory: true))
    }
}

/// Where the settings are kept: the app's preferences. `DUX_SETTINGS=<name>` names other ones (for the scenes and
/// for trying things: what is set there does not touch the person's settings).
enum Preferences {
    nonisolated(unsafe) static let store: UserDefaults = {
        if let name = ProcessInfo.processInfo.environment["DUX_SETTINGS"], !name.isEmpty, let other = UserDefaults(suiteName: name) { return other }
        return .standard
    }()

    /// What another window's program wrote is read before this one goes by it, or adds to it.
    static func fresh() { _ = store.synchronize() }

    /// What was set is written to the disk now.
    static func keep() { _ = store.synchronize() }
}

/// What fills the braces of the help's pages for Windows (Resources/Help/windows): every figure from the constant
/// the app itself uses, and the places as Windows has them. (The Mac's are in Sources/DuckDB/Help/HelpFigures.swift.)
@MainActor
enum WindowsHelp {
    static let issues = "https://github.com/duckdb/dux/issues"

    /// A path as a person on Windows writes it, with the account's folder as the variable that names it.
    private static func shown(_ url: URL, environment: [String: String]) -> String {
        let path = url.path.replacingOccurrences(of: "/", with: "\\")
        if let local = environment["LOCALAPPDATA"], !local.isEmpty, path.lowercased().hasPrefix(local.lowercased()) { return "%LOCALAPPDATA%" + path.dropFirst(local.count) }
        return path
    }

    static func figures(home: String, environment: [String: String], duckdb: String) -> [String: String] {
        let entries = LlamaCatalogue.models.map(\.entry)
        // The model a computer with the least memory that is offered one gets where it is computed on the processor:
        // the smallest, which every computer can be told about (what a graphics card takes differs from one to the next).
        let memory = UInt64(ModelChoice.minimumTier.rawValue) << 30
        let hardware = ModelHardware(physicalMemory: memory, cores: ModelChoice.measuredCores, compute: .processor)
        let model = ModelChoice.recommended(among: entries, on: hardware)
        let archive = AskArchive.Limits()
        let support = LlamaRuntime.supportDirectory(home: home, environment: environment)
        let load = LoadTuning()
        var values: [String: String] = [
            "app": Core.appName,
            "version": UserAgent.version.map { "version " + $0 } ?? "this build",
            "issues": issues,
            "model.name": model?.name ?? "",
            "model.download": model.map { ByteText.size($0.downloadBytes) } ?? "",
            "model.memory": model.map { ByteText.size($0.memoryBytes) } ?? "",
            "model.source": model?.source ?? "",
            "model.licence": model?.licence ?? "",
            "model.minimum": ModelChoice.minimumTier.title,
            "model.folder": shown(support.appendingPathComponent("Models", isDirectory: true), environment: environment),
            "ask.seconds": String(Int(LlamaAssistant.defaultAgentSeconds)),
            "ask.statement-seconds": String(Int(AskPolicy.timeBudget)),
            "chart.rows": Words.count(AskCharts.maxRows),
            "map.rows": Words.count(AskMaps.maxRows),
            "closed.count": String(SessionSnapshot.closedWindowLimit),
            "archive.files": Words.count(archive.files),
            "archive.size": ByteText.size(archive.bytes),
            "preview.rows": Words.count(WorkbenchSettings.defaultPreviewRowLimit),
            "preview.time": SettingsOutline.title(timeBudget: WorkbenchSettings.defaultPreviewTimeBudget),
            "text.default": String(Int(AppSettings.defaultFontSize)),
            "text.smallest": String(Int(AppSettings.fontSizes.lowerBound)),
            "text.largest": String(Int(AppSettings.fontSizes.upperBound)),
            // The load bars.
            "load.disk-rate": LoadWords.rate(load.diskReferenceRate),
            "load.minute": "\(Int((Double(load.historyCapacity) * load.sampleInterval).rounded())) seconds",
            "load.per-second": Words.count(Int((1 / load.sampleInterval).rounded())),
            "load.warning": "\(Int((load.warningShare * 100).rounded()))%",
            "folder.support": shown(support, environment: environment),
            "folder.caches": shown(support.appendingPathComponent("Cache", isDirectory: true), environment: environment),
            "duckdb.version": duckdb.hasPrefix("v") ? String(duckdb.dropFirst()) : duckdb,
        ]
        // The models larger than that one, by name: the list has them where they can run.
        let larger = entries.filter { !$0.isImported && $0.memoryBytes > (model?.memoryBytes ?? 0) }.sorted { $0.memoryBytes < $1.memoryBytes }.map(\.name)
        if !larger.isEmpty { values["model.larger"] = larger.count > 2 ? larger.dropLast().joined(separator: ", ") + " and " + larger[larger.count - 1] : larger.joined(separator: " and ") }
        return values
    }
}

/// For the scenes that show a download: `DUX_MODEL_CATALOGUE=<file>` names a list of models to offer in place of the
/// app's own, fetched from the address the file gives (a server on this computer). The file is JSON:
/// `{"address": "http://127.0.0.1:8123/", "memoryGB": 16, "models": [{"id", "name", "publisher", "licence", "summary",
/// "bytes", "memoryBytes", "tier", "file", "sha256"}]}`. The library, its downloads and their checks are the real ones.
/// The computer of such a list is one whose graphics processor takes whole models, whatever this one is, so that a
/// scene shows the same on every machine; `"compute": "processor"` makes it one that computes on the processor,
/// `"compute": "unknown"` one whose helper for graphics cards has not loaded a model yet, and `"found": {"device": …,
/// "offloaded": 25, "layers": 33, "memory": bytes, "model": bytes of the model's file}` one whose helper said that when
/// it last loaded a model (`LlamaAcceleration`; without "device", no card). `"cores"`: the processor's, else this computer's.
enum ScriptedModels {
    static func library(directory: URL, environment: [String: String]) -> LlamaModelLibrary? {
        guard let path = environment["DUX_MODEL_CATALOGUE"], !path.isEmpty, let data = FileManager.default.contents(atPath: path),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let address = object["address"] as? String,
              let listed = object["models"] as? [[String: Any]] else { return nil }
        let models = listed.compactMap { one -> LlamaCatalogueModel? in
            guard let id = one["id"] as? String, let name = one["name"] as? String, let file = one["file"] as? String, let sha = one["sha256"] as? String,
                  let bytes = (one["bytes"] as? NSNumber)?.int64Value else { return nil }
            let entry = ModelEntry(id: id, name: name, publisher: one["publisher"] as? String ?? "Test", licence: one["licence"] as? String ?? "Apache 2.0", downloadBytes: bytes,
                                   memoryBytes: (one["memoryBytes"] as? NSNumber)?.int64Value ?? 1 << 30,
                                   recommendedTier: MemoryTier(rawValue: (one["tier"] as? NSNumber)?.intValue ?? 16) ?? .gb16, contextTokens: 4_096,
                                   summary: one["summary"] as? String ?? "", source: one["source"] as? String)
            return LlamaCatalogueModel(entry: entry, repository: "test/" + id, commit: "test", file: file, sha256: sha)
        }
        var settings = LlamaDownloadSettings()
        settings.address = { model in URL(string: address + model.file) ?? model.url }
        settings.retries = 0
        settings.retryDelay = 0
        settings.progressInterval = 0.1
        let memory = (object["memoryGB"] as? NSNumber).map { UInt64($0.intValue) << 30 } ?? ProcessInfo.processInfo.physicalMemory
        // ("compute": "processor", or "unknown": the helper for graphics cards has not loaded a model yet; "found":
        // what that helper said when it last loaded one, as it keeps it; nothing: a graphics processor that takes
        // every model.)
        var compute = ModelCompute.sharedGraphics
        if let found = object["found"], let data = try? JSONSerialization.data(withJSONObject: found), let said = try? JSONDecoder().decode(LlamaAcceleration.self, from: data) {
            compute = LlamaRuntime.compute(build: .processor, graphics: .chosen, remembered: said)
        } else if let named = object["compute"] as? String {
            compute = named == "processor" ? .processor : (named == "unknown" ? .undetermined : .sharedGraphics)
        }
        let cores = (object["cores"] as? NSNumber)?.intValue ?? ProcessInfo.processInfo.activeProcessorCount
        return LlamaModelLibrary(directory: directory, physicalMemory: memory, compute: compute, cores: cores, catalogue: models, downloadSettings: settings)
    }
}
#endif
