// The list of models as values, for a window of any kind: what each line says, which buttons it has and what
// they do, in the words of the Mac's list (Sources/DuckDB/Ask/ModelsViews.swift, which takes its buttons from
// here); and the list whole, for a window that is made from it.
import AppBasics
import Assistant
import Foundation

extension ModelSetupModel.Row {
    /// What a button of a line does.
    public enum Action: String, Sendable {
        /// Download, Resume, Try Again.
        case download
        case pause
        /// "Use": this model answers from now on.
        case choose
        /// Cancel a download (what has arrived goes), or Delete a model's file.
        case delete
    }

    public struct Button: Equatable, Sendable {
        public var title: String
        public var action: Action
        public var isEnabled = true
        /// What a screen reader and the tip say, when the title is short for it.
        public var label: String?
        public var tip: String?
    }

    public enum Bar: Equatable, Sendable {
        case none
        /// A download, so far along (0 to 1).
        case fraction(Double)
        /// The file is being checked: how long is not known.
        case busy
    }

    public struct Controls: Equatable, Sendable {
        public var primary: Button?
        public var secondary: Button?
        public var bar = Bar.none
        /// The line's status is about something that went wrong, or cannot be: it is written in the colour of errors.
        public var isProblem = false
    }

    /// The buttons and the bar of the line as it is now. `prominent`: the line stands alone as an offer (its
    /// Cancel is written out).
    public func controls(prominent: Bool = false) -> Controls {
        var controls = Controls()
        if case .failed = state { controls.isProblem = true }
        if !fits { controls.isProblem = true }
        let cancel = prominent ? Button(title: "Cancel Download", action: .delete)
                               : Button(title: "Cancel", action: .delete, label: "Cancel Download", tip: "Cancel the download and remove what has arrived")
        switch state {
        case .notDownloaded:
            controls.primary = Button(title: "Download", action: .download, isEnabled: fits)
        case .downloading(_, _, let paused):
            controls.bar = .fraction(state.fraction ?? 0)
            // (A model that cannot run here: what is here of it can be given up, not gone on with.)
            if !(paused && !canDownload) { controls.primary = Button(title: paused ? "Resume" : "Pause", action: paused ? .download : .pause) }
            // Cancel removes what arrived; Pause keeps it.
            controls.secondary = cancel
        case .verifying:
            controls.bar = .busy
        case .ready:
            if !(isChosen || !fits) { controls.primary = Button(title: "Use", action: .choose) }
            controls.secondary = Button(title: "Delete", action: .delete)
        case .failed(_, let received):
            if canDownload { controls.primary = Button(title: received > 0 ? "Resume" : "Try Again", action: .download) }
            // What is kept for a resume can be given up.
            if received > 0 { controls.secondary = cancel }
        }
        return controls
    }
}

public enum ModelsOutline {
    public static let title = "Models"
    public static let importTitle = "Import a Model File…"
    public static let importMessage = "Choose a model file (GGUF)."
    public static let recommended = "Recommended for this Mac"

    public static func about(appName: String = AppName.display) -> String {
        "\(appName) answers with a model that runs on this Mac. Nothing you ask and nothing in your data is sent anywhere. A larger model answers better and needs more memory."
    }

    private static func button(_ button: ModelSetupModel.Row.Button?) -> [String: Any]? {
        guard let button else { return nil }
        var out: [String: Any] = ["title": button.title, "action": button.action.rawValue, "enabled": button.isEnabled]
        if let label = button.label { out["label"] = label }
        if let tip = button.tip { out["tip"] = tip }
        return out
    }

    /// The whole list: `{title, about, memory, problem, import, loaded, rows: [{id, name, recommended, summary, facts, terms, status, problem, bar, fraction, primary, secondary}]}`.
    @MainActor
    public static func list(_ setup: ModelSetupModel, platform: AppPlatform, message: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["title": title, "about": platform.here(about()), "memory": platform.here(setup.memoryLine), "import": importTitle,
                                  "importMessage": importMessage, "loaded": setup.isLoaded, "help": HelpPlace.models.link.written, "helpLabel": HelpPlace.models.label]
        if let problem = message ?? setup.problem { out["problem"] = platform.here(problem) }
        out["rows"] = setup.rows.map { row -> [String: Any] in
            let controls = row.controls()
            var one: [String: Any] = ["id": row.id, "name": row.entry.name, "recommended": row.isRecommended, "badge": platform.here(recommended),
                                      "summary": platform.here(row.entry.summary), "facts": row.entry.publisher + " · " + row.facts, "terms": row.terms,
                                      "status": platform.here(row.status), "problem": controls.isProblem, "chosen": row.isChosen && row.state.isReady]
            switch controls.bar {
            case .none: one["bar"] = "none"
            case .fraction(let fraction):
                one["bar"] = "fraction"
                one["fraction"] = fraction
            case .busy: one["bar"] = "busy"
            }
            if let primary = button(controls.primary) { one["primary"] = primary }
            if let secondary = button(controls.secondary) { one["secondary"] = secondary }
            return one
        }
        return out
    }
}

/// What the app says about itself (About dux).
public enum AboutOutline {
    /// The small words of the panel: what the name stands for, what the app is, which DuckDB is inside, and
    /// whose work is in it. On the Mac they stand under the version, which the system's panel writes itself.
    public static func credits(platform: AppPlatform, duckdb: String?) -> String {
        let inside = duckdb.map { "With DuckDB \($0.hasPrefix("v") ? String($0.dropFirst()) : $0) inside. " } ?? ""
        switch platform {
        case .mac:
            return "\(AppIdentity.longName)\nDuckDB in windows of its own: an editor with live results, and the command line client.\n\(inside)Terminal emulation: SwiftTerm. Updates: Sparkle."
        case .windows:
            return "\(AppIdentity.longName)\nDuckDB in a window of its own: questions in plain language, an SQL editor, and the command line client.\n\(inside)Terminal emulation: SwiftTerm. The local model: llama.cpp. Charts after Vega-Lite."
        }
    }

    /// What is in the app that others made, each with the file of its licence beside the program (`Licenses`).
    public static let windowsParts: [(name: String, what: String, file: String)] = [
        ("DuckDB", "The database, its command line client and its extensions (MIT)", "duckdb-LICENSE.txt"),
        ("llama.cpp", "Runs the local model (MIT)", "llama.cpp-LICENSE.txt"),
        ("SwiftTerm", "Terminal emulation (MIT)", "swiftterm-LICENSE.txt"),
        ("Vega", "The algorithms the charts are drawn after (BSD 3-Clause)", "vega-LICENSE.txt"),
        ("Vega-Lite", "The chart grammar (BSD 3-Clause)", "vega-lite-LICENSE.txt"),
        ("D3", "Scales, shapes and layouts of the charts (ISC)", "d3-LICENSES.txt"),
        ("DuckDB documentation", "The pages the model looks things up in (MIT)", "duckdb-docs-NOTICE.md"),
        ("Palmer penguins", "The sample data (CC0)", "palmerpenguins-NOTICE.md"),
        ("Natural Earth", "The outlines and names of the world map (public domain)", "natural-earth-NOTICE.md"),
    ]

    /// About, for the window for Windows: `{name, longName, version, credits, parts: [{name, what, file}], licenses}`.
    public static func windows(version: String?, build: String?, duckdb: String?, features: Set<WindowsFeature>, licenses: URL?) -> [String: Any] {
        let parts = windowsParts.map { part -> [String: Any] in
            var out: [String: Any] = ["name": part.name, "what": part.what]
            if let file = licenses?.appendingPathComponent(part.file), FileManager.default.fileExists(atPath: file.path) { out["file"] = file.path }
            return out
        }
        return ["name": AppIdentity.name, "longName": AppIdentity.longName, "version": "Version " + AppIdentity.versionAndBuild(version: version, build: build),
                "line": AppIdentity.versionLine(version: version, build: build, duckdb: duckdb, product: AppIdentity.name),
                "credits": credits(platform: .windows(features), duckdb: duckdb), "parts": parts, "source": "https://github.com/duckdb/dux"]
    }
}
