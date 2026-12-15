// The app's settings as values, for a window of any kind: which lines each pane has, what each line says, what
// it can be set to and what it is now; and the one place a window writes a setting through. The Mac's Settings
// window has its own controls for these lines (Sources/DuckDB/Settings.swift, WorkbenchSettingsRows.swift; a test
// holds its words against the ones here); the window for Windows is made from this outline alone. A setting
// means the same in both, and is kept under the same name in the app's preferences.
import AppBasics
import Assistant
import DuckDBEngine
import Foundation

/// What of the Mac's window the window for Windows has by now, where a setting or a command depends on it.
public enum WindowsFeature: String, CaseIterable, Sendable {
    /// A query is run by itself while it is typed.
    case livePreview
    /// Documentation where the pointer rests, and a function's signature while its arguments are typed.
    case editorHelp
    /// The app looks for a new version.
    case updates

    /// What the window for Windows has today. The core and the tests of the help's pages for Windows go by it.
    public static let present: Set<WindowsFeature> = [.livePreview, .editorHelp, .updates]
}

/// Where the app runs.
public enum AppPlatform: Equatable, Sendable {
    case mac
    case windows(Set<WindowsFeature>)

    public var isWindows: Bool { if case .windows = self { return true } else { return false } }
    public func has(_ feature: WindowsFeature) -> Bool {
        switch self {
        case .mac: return true
        case .windows(let features): return features.contains(feature)
        }
    }

    /// The Mac's words about the computer, as they are said here: "this Mac" is "this computer" on Windows.
    public func here(_ text: String) -> String {
        guard isWindows else { return text }
        return text.replacingOccurrences(of: "this Mac’s", with: "this computer’s").replacingOccurrences(of: "this Mac", with: "this computer")
            .replacingOccurrences(of: "for a Mac ", with: "for a computer ").replacingOccurrences(of: "a Mac ", with: "a computer ")
            .replacingOccurrences(of: "This Mac", with: "This computer")
    }
}

public struct SettingsOutline {
    public struct Choice: Equatable, Sendable {
        public var title: String
        public var value: String
    }

    public enum Control: Equatable, Sendable {
        /// On or off: "true", "false".
        case toggle
        /// One of several.
        case choice([Choice])
        /// A whole number between two, with what it counts ("pt").
        case number(ClosedRange<Int>, unit: String)
        /// Something that is done, not set ("Clear Unpacked Files"); the value is what stands beside it.
        case button(String)
        /// The list of models: the window shows it in the line's place.
        case models
        /// A line that another part of the app fills (the updates): the window leaves room for it under this name.
        case place
    }

    /// Where a line is.
    public enum Availability: Equatable, Sendable {
        case everywhere
        /// On the Mac, and on Windows once the window there has the feature.
        case windowsWith(WindowsFeature)
        /// On the Mac only, and why.
        case macOnly(String)
    }

    public struct Row: Equatable, Sendable {
        /// The name the setting is kept under in the preferences; for a button, the name of what it does.
        public var key: String
        /// The words before the control in the Mac's window ("Appearance:"); `nil` for a further line of a group.
        public var label: String?
        /// What the control itself says: a switch's words, or what a list is about.
        public var title: String
        public var control: Control
        public var value: String
        public var isEnabled = true
        /// Small words under the line.
        public var note: String?
        public var tip: String?
        public var availability = Availability.everywhere
    }

    public static let clearUnpacked = "ClearUnpackedFiles"
    public static let updatesKey = "SUEnableAutomaticChecks"
    static let rowLimits = [100, 1_000, 10_000, 100_000]
    static let timeBudgets: [TimeInterval] = [0.1, 0.2, 0.4, 1, 2, 5]

    public let app: AppSettings
    public let workbench: WorkbenchSettings
    public let ask: AskSettings
    public let platform: AppPlatform

    public init(store: UserDefaults = .standard, platform: AppPlatform) {
        app = AppSettings(store: store)
        workbench = WorkbenchSettings(store: store)
        ask = AskSettings(store: store)
        self.platform = platform
    }

    // MARK: the words

    public static func title(_ mode: AutoFormatMode, platform: AppPlatform) -> String {
        switch mode {
        case .asYouType: return "While typing"
        case .onStatementEnd: return "When a statement ends (;)"
        case .onRun: return "When a statement is run"
        case .never: return "Only with Format SQL (\(platform.isWindows ? "Ctrl+Shift+F" : "⌥⌘L"))"
        }
    }

    public static func title(_ keywordCase: SQLFormatOptions.KeywordCase) -> String {
        switch keywordCase {
        case .upper: return "UPPER CASE"
        case .lower: return "lower case"
        case .keep: return "As typed"
        }
    }

    public static func title(_ mode: RemotePreviewMode) -> String { mode == .on ? "On" : mode == .ask ? "Ask first" : "Off" }
    public static func title(megabytes: Int) -> String { megabytes == 0 ? "Unlimited" : megabytes >= 1024 ? "\(megabytes / 1024) GB" : "\(megabytes) MB" }
    public static func title(timeBudget: TimeInterval) -> String { timeBudget < 1 ? "\(Int(timeBudget * 1000)) ms" : "\(Int(timeBudget)) s" }

    /// What stands beside "Clear Unpacked Files".
    public static func unpackedStatus(bytes: Int64) -> String {
        bytes == 0 ? "No unpacked archives" : "Unpacked archives take \(ByteText.size(bytes))"
    }

    /// The nearest of the choices, should what is stored be another number.
    private static func nearest<Number: BinaryFloatingPoint>(_ value: Number, in choices: [Number]) -> Number {
        choices.min { abs($0 - value) < abs($1 - value) } ?? value
    }

    private static func flag(_ value: Bool) -> String { value ? "true" : "false" }

    // MARK: the lines

    /// Every line of the pane, as on the Mac; `rows(for:)` has the ones of this platform.
    public func allRows(for pane: SettingsPane) -> [Row] {
        let name = AppIdentity.name
        switch pane {
        case .general:
            return [
                Row(key: AppSettings.Key.appearance, label: "Appearance:", title: "Appearance",
                    control: .choice(AppSettings.Appearance.allCases.map { Choice(title: $0.title, value: $0.rawValue) }), value: app.appearance.rawValue),
                Row(key: AppSettings.Key.fontName, label: "Font:", title: "Font", control: .choice([]), value: app.fontName ?? "",
                    availability: .macOnly("The editor and the terminal are set in the system's fixed-width font (Cascadia Mono) on Windows; choosing another is not built yet.")),
                Row(key: AppSettings.Key.fontSize, label: "Text size:", title: "Text size",
                    control: .number(Int(AppSettings.fontSizes.lowerBound)...Int(AppSettings.fontSizes.upperBound), unit: "pt"), value: String(Int(app.fontSize))),
                Row(key: WorkbenchSettings.Key.restoreWindows, label: "When \(name) opens:", title: "When \(name) opens",
                    control: .choice([Choice(title: "Restore windows and tabs from last time", value: "true"), Choice(title: "Start with a new window", value: "false")]),
                    value: Self.flag(workbench.restoreWindows), tip: "Holding ⇧ while \(name) opens starts with a new window once.",
                    availability: .macOnly("Windows and their tabs are not kept between launches on Windows yet.")),
                Row(key: WorkbenchSettings.Key.defaultMode, label: "New windows:", title: "Open new windows in",
                    control: .choice(WindowMode.allCases.map { Choice(title: $0.title, value: $0.rawValue) }), value: workbench.defaultMode.rawValue),
                Row(key: AppSettings.Key.confirmClose, label: "Closing:", title: "Confirm before closing a running session", control: .toggle, value: Self.flag(app.confirmClose)),
                Row(key: AppSettings.Key.showsLoad, label: "Status line:", title: "Show the load of dux", control: .toggle, value: Self.flag(app.showsLoad),
                    tip: "Three thin bars at the end of the status line: processor, memory, and disk and network transfer of dux itself.",
                    availability: .macOnly("The load bars in the status line are not built on Windows yet.")),
                Row(key: Self.updatesKey, label: "Updates:", title: "Check for updates automatically", control: .place, value: "", availability: .windowsWith(.updates)),
            ]
        case .ask:
            return [
                Row(key: AskSettings.Key.model, label: nil, title: "Models", control: .models, value: ask.chosenModel ?? ""),
                Row(key: AskSettings.Key.hidesQueryLog, label: "Query log:", title: "Hide the query log in Ask", control: .toggle, value: Self.flag(ask.hidesQueryLog),
                    tip: "Off, every answer shows the statements \(name) ran, with what came back. On, they are folded to one line that opens with a click."),
                Row(key: Self.clearUnpacked, label: "Unpacked files:", title: "Unpacked files", control: .button("Clear Unpacked Files"), value: "",
                    tip: "Archives (zip, tar) that \(name) unpacked to look into them. They are unpacked again when needed; those not used for a week go by themselves."),
            ]
        case .editor:
            let live = workbench.livePreview
            return [
                Row(key: WorkbenchSettings.Key.livePreview, label: "Live preview:", title: "Preview queries while typing", control: .toggle, value: Self.flag(live),
                    availability: .windowsWith(.livePreview)),
                Row(key: WorkbenchSettings.Key.previewRowLimit, label: nil, title: "Rows of a live preview",
                    control: .choice(Self.rowLimits.map { Choice(title: "\(Words.count($0)) rows", value: String($0)) }),
                    value: String(Self.rowLimits.min { abs($0 - workbench.previewRowLimit) < abs($1 - workbench.previewRowLimit) } ?? WorkbenchSettings.defaultPreviewRowLimit),
                    isEnabled: live, availability: .windowsWith(.livePreview)),
                Row(key: WorkbenchSettings.Key.previewTimeBudget, label: nil, title: "Time budget of a live preview",
                    control: .choice(Self.timeBudgets.map { Choice(title: Self.title(timeBudget: $0), value: String(Int(($0 * 1000).rounded()))) }),
                    value: String(Int((Self.nearest(workbench.previewTimeBudget, in: Self.timeBudgets) * 1000).rounded())), isEnabled: live, availability: .windowsWith(.livePreview)),
                Row(key: WorkbenchSettings.Key.remotePreviews, label: nil, title: "Preview remote files while typing:",
                    control: .choice(RemotePreviewMode.allCases.map { Choice(title: Self.title($0), value: $0.rawValue) }), value: workbench.remotePreviews.rawValue,
                    isEnabled: live, availability: .windowsWith(.livePreview)),
                Row(key: WorkbenchSettings.Key.showPreviewMarkers, label: nil, title: "Show preview markers in the editor", control: .toggle, value: Self.flag(workbench.showPreviewMarkers),
                    availability: .macOnly("The markers in the editor's margin that choose which part of a statement is previewed are not built on Windows yet.")),
                Row(key: WorkbenchSettings.Key.autoFormat, label: "Format SQL:", title: "Format SQL",
                    control: .choice(AutoFormatMode.allCases.map { Choice(title: Self.title($0, platform: platform), value: $0.rawValue) }), value: workbench.autoFormat.rawValue),
                Row(key: WorkbenchSettings.Key.keywordCase, label: nil, title: "Keywords:",
                    control: .choice(SQLFormatOptions.KeywordCase.allCases.map { Choice(title: Self.title($0), value: $0.rawValue) }), value: workbench.keywordCase.rawValue),
                Row(key: WorkbenchSettings.Key.formatOnPaste, label: nil, title: "Format pasted statements", control: .toggle, value: Self.flag(workbench.formatOnPaste)),
                Row(key: WorkbenchSettings.Key.hoverDocumentation, label: "Editor:", title: "Show documentation when the pointer rests on a name", control: .toggle,
                    value: Self.flag(workbench.showHoverDocumentation), availability: .windowsWith(.editorHelp)),
                Row(key: WorkbenchSettings.Key.signatureHelp, label: nil, title: "Show a function’s signature while typing its arguments", control: .toggle,
                    value: Self.flag(workbench.showSignatureHelp), availability: .windowsWith(.editorHelp)),
                Row(key: WorkbenchSettings.Key.autoClosePairs, label: nil, title: "Close brackets and quotes automatically", control: .toggle, value: Self.flag(workbench.autoClosePairs)),
            ]
        case .data:
            let history = "Earlier results of a tab are kept while its window is open on Windows; they are not kept between launches yet."
            return [
                Row(key: WorkbenchSettings.Key.reattachDatabases, label: "Databases:", title: "Reattach databases from the last session", control: .toggle,
                    value: Self.flag(workbench.reattachDatabases), availability: .macOnly("Windows and what was attached to them are not kept between launches on Windows yet.")),
                Row(key: WorkbenchSettings.Key.keepScratchOnDisk, label: nil, title: "Keep scratch databases on disk between launches", control: .toggle, value: Self.flag(workbench.keepScratchOnDisk),
                    tip: "Off, a new unsaved database is in memory: fast, and its tables are gone when the app ends (File > Save Database As… keeps them). On, it is a file of the app’s: its tables come back, and loading much data is slower.",
                    availability: .macOnly("A new database is always in memory on Windows; it is not kept between launches yet.")),
                Row(key: WorkbenchSettings.Key.showColumnExplorer, label: "Results:", title: "Show the Column Explorer beside results", control: .toggle,
                    value: Self.flag(workbench.showColumnExplorer)),
                Row(key: WorkbenchSettings.Key.resultCacheMegabytes, label: nil, title: "Keep previous results up to",
                    control: .choice(WorkbenchSettings.resultCacheChoices.map { Choice(title: Self.title(megabytes: $0), value: String($0)) }), value: String(workbench.resultCacheMegabytes)),
                Row(key: WorkbenchSettings.Key.keepResultsBetweenLaunches, label: nil, title: "Keep results between launches", control: .toggle,
                    value: Self.flag(workbench.keepResultsBetweenLaunches), note: "Kept results are stored on this Mac, under the Caches folder.", availability: .macOnly(history)),
                Row(key: WorkbenchSettings.Key.autoinstallExtensions, label: "Extensions:", title: "Install core extensions automatically when a query needs them", control: .toggle,
                    value: Self.flag(workbench.autoinstallExtensions),
                    note: platform.isWindows ? "Off, a query that needs an extension fails until the extension is installed. Applies to databases opened from now on."
                                             : "Off, a query that needs an extension asks first. Applies to databases opened from now on."),
            ]
        }
    }

    /// The lines of the pane that this platform has.
    public func rows(for pane: SettingsPane) -> [Row] {
        allRows(for: pane).filter { row in
            switch row.availability {
            case .everywhere: return true
            case .windowsWith(let feature): return platform.has(feature)
            case .macOnly: return !platform.isWindows
            }
        }
    }

    /// What the Mac's window has and this platform's does not, with why: for the documentation, and for whoever asks.
    public func leftOut() -> [(pane: SettingsPane, row: Row, why: String)] {
        SettingsPane.allCases.flatMap { pane in
            allRows(for: pane).compactMap { row -> (SettingsPane, Row, String)? in
                switch row.availability {
                case .everywhere: return nil
                case .windowsWith(let feature): return platform.has(feature) ? nil : (pane, row, "Comes with \(feature.rawValue).")
                case .macOnly(let why): return platform.isWindows ? (pane, row, why) : nil
                }
            }
        }
    }

    // MARK: setting

    /// Sets what is kept under `key`, as a window's control gives it ("true", a choice's value, a number). False:
    /// there is no such setting here, or the value is none of its.
    @discardableResult
    public func set(_ key: String, to value: String) -> Bool {
        guard let row = SettingsPane.allCases.flatMap({ rows(for: $0) }).first(where: { $0.key == key }) else { return false }
        switch row.control {
        case .toggle: guard value == "true" || value == "false" else { return false }
        case .choice(let choices): guard choices.contains(where: { $0.value == value }) else { return false }
        case .number(let range, _): guard let number = Int(value), range.contains(number) else { return false }
        case .button, .models, .place: return false
        }
        let on = value == "true"
        switch key {
        case AppSettings.Key.appearance: app.appearance = AppSettings.Appearance(stored: value)
        case AppSettings.Key.fontSize: app.fontSize = Double(value) ?? AppSettings.defaultFontSize
        case AppSettings.Key.confirmClose: app.confirmClose = on
        case AppSettings.Key.showsLoad: app.showsLoad = on
        case WorkbenchSettings.Key.restoreWindows: workbench.restoreWindows = on
        case WorkbenchSettings.Key.defaultMode: workbench.defaultMode = WindowMode(rawValue: value) ?? .editor
        case AskSettings.Key.hidesQueryLog: ask.hidesQueryLog = on
        case WorkbenchSettings.Key.livePreview: workbench.livePreview = on
        case WorkbenchSettings.Key.previewRowLimit: workbench.previewRowLimit = Int(value) ?? WorkbenchSettings.defaultPreviewRowLimit
        case WorkbenchSettings.Key.previewTimeBudget: workbench.previewTimeBudget = (Double(value) ?? 400) / 1000
        case WorkbenchSettings.Key.remotePreviews: workbench.remotePreviews = RemotePreviewMode(rawValue: value) ?? .on
        case WorkbenchSettings.Key.showPreviewMarkers: workbench.showPreviewMarkers = on
        case WorkbenchSettings.Key.autoFormat: workbench.autoFormat = AutoFormatMode(rawValue: value) ?? .asYouType
        case WorkbenchSettings.Key.keywordCase: workbench.keywordCase = SQLFormatOptions.KeywordCase(rawValue: value) ?? .upper
        case WorkbenchSettings.Key.formatOnPaste: workbench.formatOnPaste = on
        case WorkbenchSettings.Key.hoverDocumentation: workbench.showHoverDocumentation = on
        case WorkbenchSettings.Key.signatureHelp: workbench.showSignatureHelp = on
        case WorkbenchSettings.Key.autoClosePairs: workbench.autoClosePairs = on
        case WorkbenchSettings.Key.reattachDatabases: workbench.reattachDatabases = on
        case WorkbenchSettings.Key.keepScratchOnDisk: workbench.keepScratchOnDisk = on
        case WorkbenchSettings.Key.showColumnExplorer: workbench.showColumnExplorer = on
        case WorkbenchSettings.Key.resultCacheMegabytes: workbench.resultCacheMegabytes = Int(value) ?? WorkbenchSettings.defaultResultCacheMegabytes
        case WorkbenchSettings.Key.keepResultsBetweenLaunches: workbench.keepResultsBetweenLaunches = on
        case WorkbenchSettings.Key.autoinstallExtensions: workbench.autoinstallExtensions = on
        default: return false
        }
        return true
    }

    // MARK: for a window that is made from this

    /// The panes with their lines, as values: `{id, title, help, rows: [{key, label, title, kind, value, …}]}`.
    public func described() -> [[String: Any]] {
        SettingsPane.allCases.map { pane in
            ["id": pane.rawValue, "title": pane.title, "help": HelpPlace(pane).link.written, "helpLabel": HelpPlace(pane).label,
             "rows": rows(for: pane).map { row -> [String: Any] in
                 var out: [String: Any] = ["key": row.key, "title": platform.here(row.title), "value": row.value, "enabled": row.isEnabled]
                 if let label = row.label { out["label"] = label.hasSuffix(":") ? String(label.dropLast()) : label }
                 if let note = row.note { out["note"] = platform.here(note) }
                 if let tip = row.tip, !platform.isWindows || !tip.contains("⇧") { out["tip"] = platform.here(tip) }
                 switch row.control {
                 case .toggle: out["kind"] = "toggle"
                 case .choice(let choices):
                     out["kind"] = "choice"
                     out["choices"] = choices.map { ["title": $0.title, "value": $0.value] }
                 case .number(let range, let unit):
                     out["kind"] = "number"
                     out["least"] = range.lowerBound
                     out["most"] = range.upperBound
                     out["unit"] = unit
                 case .button(let title):
                     out["kind"] = "button"
                     out["button"] = title
                 case .models: out["kind"] = "models"
                 case .place: out["kind"] = "place"
                 }
                 return out
             }] as [String: Any]
        }
    }
}
