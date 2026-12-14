// Settings: the Mac app's four panes (General, Ask, SQL Editor, Data) with the same lines in
// the same words, on the same stored settings (`WorkbenchSettings`, `AskSettings`), so that
// every change applies at once. What only a Mac app has (the font of its windows, its
// updates, the line that puts `duckdb` on the PATH) is left out and said so.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class SettingsPanel: Modal {
    /// One line of a pane.
    private enum Row {
        /// A tick box.
        case toggle(lead: String, title: String, get: () -> Bool, set: (Bool) -> Void)
        /// One of several: `title` stands before the choice.
        case choice(lead: String, title: String, options: [String], get: () -> Int, set: (Int) -> Void)
        case button(lead: String, title: String, detail: () -> String, isEnabled: () -> Bool, action: () -> Void)
        /// Words that explain; nothing to choose.
        case note(String)
        /// The list of models (the Ask pane).
        case models

        var isInteractive: Bool {
            if case .note = self { return false }
            return true
        }
    }

    private let environment: AppEnvironment
    private var settings: WorkbenchSettings { environment.settings }
    public private(set) var pane: SettingsPane
    private var selected = 0
    private var rowRects: [Int: Rect] = [:]
    private let models: ModelsList
    private var unpackedBytes: Int64?

    public init(environment: AppEnvironment, pane: SettingsPane? = nil) {
        self.environment = environment
        self.pane = pane ?? SettingsPane.remembered(in: environment.defaults)
        models = ModelsList(environment: environment)
        super.init()
        selected = firstInteractive(in: rows(of: self.pane))
        refreshUnpacked()
    }

    public override func didDismiss() { models.detach() }

    private func show(_ new: SettingsPane) {
        guard new != pane else { return }
        pane = new
        pane.remember(in: environment.defaults)
        selected = firstInteractive(in: rows(of: new))
    }

    private func firstInteractive(in rows: [Row]) -> Int { rows.firstIndex(where: \.isInteractive) ?? 0 }

    // MARK: the lines of the panes

    private static let rowLimits = [100, 1_000, 10_000, 100_000]
    private static let timeBudgets: [TimeInterval] = [0.1, 0.2, 0.4, 1, 2, 5]

    private static func title(_ mode: AutoFormatMode) -> String {
        switch mode {
        case .asYouType: return "While typing"
        case .onStatementEnd: return "When a statement ends (;)"
        case .onRun: return "When a statement is run"
        case .never: return "Only with Format SQL (Ctrl+L)"
        }
    }

    private static func title(_ keywords: SQLFormatOptions.KeywordCase) -> String {
        switch keywords {
        case .upper: return "UPPER CASE"
        case .lower: return "lower case"
        case .keep: return "As typed"
        }
    }

    private func rows(of pane: SettingsPane) -> [Row] {
        let settings = self.settings
        let environment = self.environment
        switch pane {
        case .general:
            return [
                .choice(lead: "Appearance:", title: "", options: Appearance.allCases.map(\.title),
                        get: { Appearance.allCases.firstIndex(of: environment.appearance) ?? 0 }, set: { environment.appearance = Appearance.allCases[$0] }),
                .choice(lead: "When \(AppEnvironment.name) opens:", title: "", options: ["Restore windows and tabs from last time", "Start with a new window"],
                        get: { settings.restoreWindows ? 0 : 1 }, set: { settings.restoreWindows = $0 == 0 }),
                .choice(lead: "New windows:", title: "", options: WindowMode.allCases.map(\.title),
                        get: { WindowMode.allCases.firstIndex(of: settings.defaultMode) ?? 0 }, set: { settings.defaultMode = WindowMode.allCases[$0] }),
                .toggle(lead: "Closing:", title: "Confirm before closing a running session", get: { environment.confirmClose }, set: { environment.confirmClose = $0 }),
                .note("The font and the size of the text are your terminal’s. Updates and the line that puts duckdb on your PATH are settings of the Mac app; this program has neither."),
            ]
        case .ask:
            return [
                .models,
                .toggle(lead: "Query log:", title: "Hide the query log in Ask", get: { environment.askSettings.hidesQueryLog }, set: { environment.askSettings.hidesQueryLog = $0 }),
                .button(lead: "Unpacked files:", title: "Clear Unpacked Files",
                        detail: { [weak self] in
                            guard let bytes = self?.unpackedBytes else { return "" }
                            return bytes == 0 ? "No unpacked archives" : "Unpacked archives take \(Words.bytes(Int(clamping: bytes)))"
                        },
                        isEnabled: { [weak self] in (self?.unpackedBytes ?? 0) > 0 },
                        action: { [weak self] in self?.clearUnpacked() }),
            ]
        case .editor:
            return [
                .toggle(lead: "Live preview:", title: "Preview queries while typing", get: { settings.livePreview }, set: { settings.livePreview = $0 }),
                .choice(lead: "", title: "Up to", options: Self.rowLimits.map { "\(Words.count($0)) rows" },
                        get: { Self.nearest(Self.rowLimits.map(Double.init), to: Double(settings.previewRowLimit)) }, set: { settings.previewRowLimit = Self.rowLimits[$0] }),
                .choice(lead: "", title: "within", options: Self.timeBudgets.map { $0 < 1 ? "\(Int($0 * 1000)) ms" : "\(Int($0)) s" },
                        get: { Self.nearest(Self.timeBudgets, to: settings.previewTimeBudget) }, set: { settings.previewTimeBudget = Self.timeBudgets[$0] }),
                .choice(lead: "", title: "Preview remote files while typing:", options: RemotePreviewMode.allCases.map { $0 == .on ? "On" : $0 == .ask ? "Ask first" : "Off" },
                        get: { RemotePreviewMode.allCases.firstIndex(of: settings.remotePreviews) ?? 0 }, set: { settings.remotePreviews = RemotePreviewMode.allCases[$0] }),
                .toggle(lead: "", title: "Show preview markers in the editor", get: { settings.showPreviewMarkers }, set: { settings.showPreviewMarkers = $0 }),
                .choice(lead: "Format SQL:", title: "", options: AutoFormatMode.allCases.map(Self.title),
                        get: { AutoFormatMode.allCases.firstIndex(of: settings.autoFormat) ?? 0 }, set: { settings.autoFormat = AutoFormatMode.allCases[$0] }),
                .choice(lead: "", title: "Keywords:", options: SQLFormatOptions.KeywordCase.allCases.map(Self.title),
                        get: { SQLFormatOptions.KeywordCase.allCases.firstIndex(of: settings.keywordCase) ?? 0 }, set: { settings.keywordCase = SQLFormatOptions.KeywordCase.allCases[$0] }),
                .toggle(lead: "", title: "Format pasted statements", get: { settings.formatOnPaste }, set: { settings.formatOnPaste = $0 }),
                .toggle(lead: "Editor:", title: "Show documentation when the pointer rests on a name", get: { settings.showHoverDocumentation }, set: { settings.showHoverDocumentation = $0 }),
                .toggle(lead: "", title: "Show a function’s signature while typing its arguments", get: { settings.showSignatureHelp }, set: { settings.showSignatureHelp = $0 }),
                .toggle(lead: "", title: "Close brackets and quotes automatically", get: { settings.autoClosePairs }, set: { settings.autoClosePairs = $0 }),
            ]
        case .data:
            return [
                .toggle(lead: "Databases:", title: "Reattach databases from the last session", get: { settings.reattachDatabases }, set: { settings.reattachDatabases = $0 }),
                .toggle(lead: "", title: "Keep scratch databases on disk between launches", get: { settings.keepScratchOnDisk }, set: { settings.keepScratchOnDisk = $0 }),
                .toggle(lead: "Results:", title: "Show the Column Explorer beside results", get: { settings.showColumnExplorer }, set: { settings.showColumnExplorer = $0 }),
                .choice(lead: "", title: "Keep previous results up to",
                        options: WorkbenchSettings.resultCacheChoices.map { $0 == 0 ? "Unlimited" : $0 >= 1024 ? "\($0 / 1024) GB" : "\($0) MB" },
                        get: { WorkbenchSettings.resultCacheChoices.firstIndex(of: settings.resultCacheMegabytes) ?? 1 },
                        set: { settings.resultCacheMegabytes = WorkbenchSettings.resultCacheChoices[$0] }),
                .toggle(lead: "", title: "Keep results between launches", get: { settings.keepResultsBetweenLaunches }, set: { settings.keepResultsBetweenLaunches = $0 }),
                .note("Kept results are stored on this computer, under the cache folder."),
                .toggle(lead: "Extensions:", title: "Install core extensions automatically when a query needs them", get: { settings.autoinstallExtensions },
                        set: { settings.autoinstallExtensions = $0 }),
                .note("Off, a query that needs an extension asks first. Applies to databases opened from now on."),
            ]
        }
    }

    /// The choice that is nearest to what is stored (a value set elsewhere may be none of them).
    private static func nearest(_ choices: [Double], to value: Double) -> Int {
        choices.indices.min { abs(choices[$0] - value) < abs(choices[$1] - value) } ?? 0
    }

    // MARK: the unpacked archives

    private func refreshUnpacked() {
        Task { [weak self] in
            let bytes = await Task.detached { AskArchive.size() }.value
            self?.unpackedBytes = bytes
            TUI.shared.setNeedsDisplay()
        }
    }

    private func clearUnpacked() {
        Task { [weak self] in
            await Task.detached { AskArchive.clear() }.value
            self?.refreshUnpacked()
        }
    }

    // MARK: drawing

    private static let leadWidth = 20

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let raised = Style(fg: theme.text, bg: theme.raised)
        let quiet = Style(fg: theme.secondary, bg: theme.raised)
        let width = min(bounds.width - 4, 98)
        var inner = Panel.draw(canvas, in: bounds, width: width, height: min(bounds.height - 2, 30), title: "Settings", theme: theme)
        // The panes, as tabs.
        let tabs = inner.takeTop(1)
        var x = tabs.x
        for (index, item) in SettingsPane.allCases.enumerated() {
            let label = " \(index + 1) \(item.title) "
            let isOn = item == pane
            canvas.put(label, x: x, y: tabs.y, style: isOn ? Style(fg: theme.accentText, bg: theme.selection, .bold) : quiet)
            canvas.onClick(Rect(x: x, y: tabs.y, width: TextWidth.of(label), height: 1)) { [weak self] in self?.show(item) }
            x += TextWidth.of(label) + 1
        }
        let line = inner.takeTop(1)
        canvas.hline(x: line.x, y: line.y, width: line.width, style: Style(fg: theme.separator, bg: theme.raised))
        let foot = inner.takeBottom(1)
        _ = inner.takeBottom(1)

        let rows = rows(of: pane)
        rowRects = [:]
        let lead = min(Self.leadWidth, inner.width / 3)
        var y = inner.y
        for (index, row) in rows.enumerated() {
            guard y < inner.maxY else { break }
            let isSelected = index == selected
            let controlX = inner.x + lead + 1
            let room = inner.maxX - controlX
            func putLead(_ text: String) {
                canvas.put(TextWidth.padded(TextWidth.truncated(text, to: lead), to: lead, trailing: true), x: inner.x, y: y, style: quiet)
            }
            func mark(_ rect: Rect, _ index: Int) {
                rowRects[index] = rect
                canvas.hit(rect) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.selected = index
                    self.activate(at: event.position)
                    return true
                }
            }
            let rowStyle = isSelected ? theme.selected : raised
            switch row {
            case .toggle(let leadText, let title, let get, _):
                putLead(leadText)
                let text = (get() ? "[✓] " : "[ ] ") + title
                let rect = Rect(x: controlX, y: y, width: min(room, TextWidth.of(text) + 1), height: 1)
                canvas.put(TextWidth.truncated(text, to: room), x: controlX, y: y, style: rowStyle)
                mark(rect, index)
                y += 1
            case .choice(let leadText, let title, let options, let get, _):
                putLead(leadText)
                var column = controlX
                if !title.isEmpty { column += canvas.put(title + " ", x: column, y: y, style: raised) }
                let current = options.indices.contains(get()) ? options[get()] : ""
                let text = " " + TextWidth.truncated(current, to: max(4, inner.maxX - column - 4)) + " ▾ "
                canvas.put(text, x: column, y: y, style: isSelected ? theme.selected : Style(fg: theme.text, bg: theme.separator))
                mark(Rect(x: column, y: y, width: TextWidth.of(text), height: 1), index)
                y += 1
            case .button(let leadText, let title, let detail, let isEnabled, _):
                putLead(leadText)
                let label = " " + title + " "
                let enabled = isEnabled()
                canvas.put(label, x: controlX, y: y, style: !enabled ? Style(fg: theme.tertiary, bg: theme.separator) : theme.button(isDefault: false, isFocused: isSelected))
                if !enabled, isSelected { canvas.put("▸", x: controlX - 1, y: y, style: Style(fg: theme.accent, bg: theme.raised)) }
                canvas.put(TextWidth.truncated(detail(), to: max(0, room - TextWidth.of(label) - 2)), x: controlX + TextWidth.of(label) + 2, y: y, style: quiet)
                mark(Rect(x: controlX, y: y, width: TextWidth.of(label), height: 1), index)
                y += 1
            case .note(let text):
                for piece in TextWidth.wrapped(text, to: room) where y < inner.maxY {
                    canvas.put(piece, x: controlX, y: y, style: Style(fg: theme.tertiary, bg: theme.raised))
                    y += 1
                }
            case .models:
                // The list takes what it needs, and leaves room for the lines under it.
                let under = rows.count - index - 1
                let height = max(4, min(models.preferredHeight(width: inner.width, theme: theme), inner.maxY - y - under - 1))
                let rect = Rect(x: inner.x, y: y, width: inner.width, height: height)
                models.draw(canvas, in: rect, theme: theme, isFocused: isSelected)
                rowRects[index] = rect
                // Over the list's own places, and passing every press on to them: a press anywhere in the list gives it the keyboard.
                canvas.hit(rect) { [weak self] event in
                    if case .down = event.kind { self?.selected = index }
                    return false
                }
                y += height + 1
            }
        }
        var hint = "Tab or 1–4: panes · ↑↓ · Space changes · ? help · Esc closes"
        if case .models = rows[min(selected, rows.count - 1)] { hint = (models.hints + ["I: Import a Model File…", "? help", "Esc closes"]).joined(separator: " · ") }
        canvas.put(TextWidth.truncated(hint, to: foot.width - 10), x: foot.x, y: foot.y, style: Style(fg: theme.tertiary, bg: theme.raised))
        Panel.buttons(canvas, ["Done"], selected: nil, defaultIndex: 0, right: foot.maxX, y: foot.y, theme: theme) { [weak self] _ in self?.dismiss() }
    }

    // MARK: changing a line

    /// Space, Return or a press on the chosen line: a tick box changes, a choice opens its list.
    private func activate(at point: Point? = nil) {
        let rows = rows(of: pane)
        guard rows.indices.contains(selected) else { return }
        switch rows[selected] {
        case .toggle(_, _, let get, let set):
            set(!get())
        case .choice(_, _, let options, let get, let set):
            let current = get()
            let items = options.enumerated().map { index, title in MenuItem(title, isChecked: index == current) { set(index) } }
            let rect = rowRects[selected] ?? .zero
            TUI.shared.present(MenuModal(items: items, at: point ?? Point(rect.x, rect.y + 1)))
        case .button(_, _, _, let isEnabled, let action):
            if isEnabled() { action() }
        case .note, .models:
            break
        }
    }

    /// ← and → on a choice: the one before or after.
    private func cycle(_ step: Int) -> Bool {
        let rows = rows(of: pane)
        guard rows.indices.contains(selected), case .choice(_, _, let options, let get, let set) = rows[selected] else { return false }
        let next = get() + step
        if options.indices.contains(next) { set(next) }
        return true
    }

    private func move(_ step: Int) {
        let rows = rows(of: pane)
        var index = selected + step
        while rows.indices.contains(index) {
            if rows[index].isInteractive {
                selected = index
                return
            }
            index += step
        }
    }

    public override func key(_ event: KeyEvent) -> Bool {
        let rows = rows(of: pane)
        if event.is(.escape) {
            dismiss()
            return true
        }
        if event.is(.function(1)) || event.text == "?" {
            TUI.shared.present(HelpPanel(environment: environment, link: HelpPlace(pane).link))
            return true
        }
        if event.code == .tab {
            show(pane.neighbour(forward: !event.modifiers.contains(.shift)))
            return true
        }
        if case .character(let character) = event.code, event.modifiers.subtracting([.ctrl, .command]).isEmpty, let number = Int(String(character)),
           SettingsPane.allCases.indices.contains(number - 1) {
            show(SettingsPane.allCases[number - 1])
            return true
        }
        // The list of models has the keys while it is the chosen line; at its ends ↑ and ↓ go on.
        if rows.indices.contains(selected), case .models = rows[selected], models.key(event) { return true }
        switch event.code {
        case .up: move(-1)
        case .down: move(1)
        case .home, .pageUp: selected = firstInteractive(in: rows)
        case .end, .pageDown: selected = rows.lastIndex(where: \.isInteractive) ?? selected
        case .left: _ = cycle(-1)
        case .right: _ = cycle(1)
        case .enter, .character(" "): activate()
        default: break
        }
        return true
    }
}
