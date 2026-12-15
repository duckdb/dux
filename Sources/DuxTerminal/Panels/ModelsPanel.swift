// The models of Ask: which one answers, and getting, pausing, using and deleting them. The
// list (`ModelsList`) stands in a panel of its own (DuckDB > Models…) and in the Ask pane of
// Settings; both are the Mac app's list of models (Sources/DuckDB/Ask/ModelsViews.swift) on
// the same `ModelSetupModel`. About, the smallest of the panels, is here too.
import Assistant
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

/// Workbench's sentences say "this Mac"; the program runs on another kind of computer.
enum PanelWords {
    static func forThisComputer(_ text: String) -> String {
        text.replacingOccurrences(of: "this Mac’s", with: "this computer’s").replacingOccurrences(of: "this Mac's", with: "this computer's")
            .replacingOccurrences(of: "this Mac", with: "this computer").replacingOccurrences(of: "This Mac", with: "This computer")
            .replacingOccurrences(of: "another Mac", with: "another computer").replacingOccurrences(of: "a Mac", with: "a computer")
    }

    /// A bar of `width` cells, `fraction` of it filled.
    static func bar(_ fraction: Double, width: Int) -> (filled: String, rest: String) {
        let filled = max(0, min(width, Int((fraction * Double(width)).rounded())))
        return (String(repeating: "█", count: filled), String(repeating: "░", count: width - filled))
    }
}

@MainActor
public final class ModelsList {
    private let environment: AppEnvironment
    private let setup: ModelSetupModel?
    private var token: UUID?
    public private(set) var selected = 0
    private var scroll = 0
    /// Why a file could not be imported, until the next thing happens.
    private var message: String?
    private var lastHeight = 1

    public init(environment: AppEnvironment) {
        self.environment = environment
        setup = environment.modelSetup
        setup?.start()
        token = setup?.observe { TUI.shared.setNeedsDisplay() }
    }

    /// The list is gone from the screen.
    public func detach() {
        if let token { setup?.stopObserving(token) }
        token = nil
    }

    public static let missingHelper = "The model’s helper (llama-server) is not in this build, so there is no model to ask. The SQL editor and the terminal work as always."

    private var rows: [ModelSetupModel.Row] { setup?.rows ?? [] }

    private struct Action {
        var title: String
        var isEnabled = true
        var run: @MainActor () -> Void
    }

    /// What can be done with a model in the state it is in: as the Mac app's row has its two buttons.
    private func actions(for row: ModelSetupModel.Row) -> (primary: Action?, secondary: Action?) {
        guard let setup else { return (nil, nil) }
        let id = row.id
        let download = { setup.download(id) }
        let cancel = Action(title: "Cancel Download") { Task { await setup.delete(id) } }
        switch row.state {
        case .notDownloaded:
            return (Action(title: "Download", isEnabled: row.fits, run: download), nil)
        case .downloading(_, _, let paused):
            let primary = paused ? (row.canDownload ? Action(title: "Resume", run: download) : nil) : Action(title: "Pause") { setup.pause(id) }
            return (primary, cancel)
        case .verifying:
            return (nil, nil)
        case .ready:
            let use = row.isChosen || !row.fits ? nil : Action(title: "Use") { setup.choose(id) }
            let name = row.entry.name
            let delete = Action(title: "Delete") {
                TUI.shared.present(AlertModal(title: "Delete the model “\(name)”?",
                                              message: row.entry.isImported ? "Its file is removed from the folder of models." : "Its file is removed. You can download it again later.",
                                              buttons: ["Delete", "Cancel"], defaultIndex: 1) { choice in
                    if choice == 0 { Task { await setup.delete(id) } }
                })
            }
            return (use, delete)
        case .failed(_, let received):
            let primary = row.canDownload ? Action(title: received > 0 ? "Resume" : "Try Again", run: download) : nil
            return (primary, received > 0 ? cancel : nil)
        }
    }

    /// The lines of one row under its first (the name, with the buttons): text and style.
    private func details(of row: ModelSetupModel.Row, width: Int, theme: Theme, background: Color) -> [[(String, Style)]] {
        var lines: [[(String, Style)]] = []
        lines.append([(TextWidth.truncated(row.facts, to: width), Style(fg: theme.secondary, bg: background))])
        for line in TextWidth.wrapped(row.terms, to: width).prefix(3) { lines.append([(line, Style(fg: theme.tertiary, bg: background))]) }
        var isFailure = false
        if case .failed = row.state { isFailure = true }
        let statusStyle = Style(fg: isFailure || !row.fits ? theme.error : theme.secondary, bg: background)
        let status = PanelWords.forThisComputer(row.status)
        if let fraction = row.state.fraction {
            let bar = PanelWords.bar(fraction, width: min(24, max(8, width / 3)))
            lines.append([(bar.filled, Style(fg: theme.accent, bg: background)), (bar.rest, Style(fg: theme.separator, bg: background)),
                          (" " + TextWidth.truncated(status, to: max(4, width - TextWidth.of(bar.filled + bar.rest) - 1)), statusStyle)])
        } else if row.state == .verifying {
            lines.append([(TUI.shared.spinner + " ", Style(fg: theme.accent, bg: background)), (status, statusStyle)])
        } else if !status.isEmpty {
            for line in TextWidth.wrapped(status, to: width).prefix(2) { lines.append([(line, row.state.isReady && row.isChosen ? Style(fg: theme.success, bg: background) : statusStyle)]) }
        }
        return lines
    }

    /// How many rows the whole list takes at `width`, for a place that gives it what it needs.
    public func preferredHeight(width: Int, theme: Theme) -> Int {
        guard setup != nil else { return TextWidth.wrapped(Self.missingHelper, to: max(8, width)).count }
        let lines = rows.reduce(0) { $0 + 2 + details(of: $1, width: max(8, width - 3), theme: theme, background: theme.raised).count }
        return max(3, lines) + 2
    }

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, isFocused: Bool) {
        let background = theme.raised
        let quiet = Style(fg: theme.secondary, bg: background)
        canvas.fill(rect, quiet)
        guard rect.width > 20, rect.height > 0 else { return }
        guard let setup else {
            for (index, line) in TextWidth.wrapped(Self.missingHelper, to: rect.width).enumerated() where index < rect.height {
                canvas.put(line, x: rect.x, y: rect.y + index, style: quiet)
            }
            return
        }
        var area = rect
        // Under the list: what could not be done, and how much memory there is.
        let foot = area.height > 4 ? area.takeBottom(1) : .zero
        if !foot.isEmpty {
            if let problem = message ?? setup.problem {
                canvas.put(TextWidth.truncated(PanelWords.forThisComputer(problem), to: foot.width), x: foot.x, y: foot.y, style: Style(fg: theme.error, bg: background))
            } else {
                canvas.put(TextWidth.truncated(PanelWords.forThisComputer(setup.memoryLine), to: foot.width), x: foot.x, y: foot.y, style: Style(fg: theme.tertiary, bg: background))
            }
        }
        lastHeight = area.height
        let rows = self.rows
        guard !rows.isEmpty else {
            let words = setup.isLoaded ? PanelWords.forThisComputer(setup.smallMacNote ?? "No models are listed.") : "Looking for models…"
            for (index, line) in TextWidth.wrapped(words, to: area.width).enumerated() where index < area.height {
                canvas.put(line, x: area.x, y: area.y + index, style: quiet)
            }
            return
        }
        selected = max(0, min(selected, rows.count - 1))
        // Where each row begins, in lines; the chosen one is kept in view.
        let width = area.width - 3
        var tops: [Int] = []
        var heights: [Int] = []
        var total = 0
        var detailLines: [[[(String, Style)]]] = []
        for row in rows {
            let lines = details(of: row, width: width, theme: theme, background: background)
            detailLines.append(lines)
            tops.append(total)
            heights.append(1 + lines.count)
            total += 2 + lines.count
        }
        if tops[selected] < scroll { scroll = tops[selected] }
        if tops[selected] + heights[selected] > scroll + area.height { scroll = tops[selected] + heights[selected] - area.height }
        scroll = max(0, min(scroll, max(0, total - 1 - area.height)))
        let clip = canvas.clipped(to: area)
        for (index, row) in rows.enumerated() {
            let y = area.y + tops[index] - scroll
            guard y + heights[index] > area.y, y < area.maxY else { continue }
            let isSelected = index == selected
            let x = area.x + 2
            clip.put(isSelected ? "▸" : " ", x: area.x, y: y, style: Style(fg: isFocused ? theme.accent : theme.tertiary, bg: background))
            // The buttons, at the right of the name's line.
            let (primary, secondary) = actions(for: row)
            var right = area.maxX
            for (action, isPrimary) in [(secondary, false), (primary, true)] {
                guard let action else { continue }
                let label = " " + action.title + " "
                right -= TextWidth.of(label)
                let style: Style = !action.isEnabled ? Style(fg: theme.tertiary, bg: theme.separator)
                    : theme.button(isDefault: isPrimary, isFocused: isPrimary && isSelected && isFocused)
                clip.put(label, x: right, y: y, style: style)
                if action.isEnabled {
                    clip.onClick(Rect(x: right, y: y, width: TextWidth.of(label), height: 1)) { [weak self] in
                        self?.selected = index
                        self?.message = nil
                        action.run()
                    }
                }
                right -= 1
            }
            var column = x
            column += clip.put(TextWidth.truncated(row.entry.name, to: max(4, right - x - 1)), x: column, y: y, style: Style(fg: theme.text, bg: background, .bold))
            if column + 6 < right {
                column += clip.put(TextWidth.truncated("  " + row.entry.publisher, to: right - column - 1), x: column, y: y, style: Style(fg: theme.tertiary, bg: background))
            }
            if row.isRecommended, column + 8 < right {
                clip.put(TextWidth.truncated("  Recommended for this computer", to: right - column - 1), x: column, y: y, style: Style(fg: theme.accent, bg: background))
            }
            for (offset, line) in detailLines[index].enumerated() { clip.put(line, x: x, y: y + 1 + offset) }
            clip.hit(Rect(x: area.x, y: y, width: area.width, height: heights[index])) { [weak self] event in
                guard case .down(.left) = event.kind, let self else { return false }
                self.selected = index
                return true
            }
        }
        canvas.hit(area) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll = max(0, self.scroll + dy * 3)
            return true
        }
    }

    /// The names of what Return and Delete do with the chosen row, for a line of hints.
    public var hints: [String] {
        guard rows.indices.contains(selected) else { return [] }
        let (primary, secondary) = actions(for: rows[selected])
        return [primary.flatMap { $0.isEnabled ? "Return: \($0.title)" : nil }, secondary.map { "Del: \($0.title)" }].compactMap { $0 }
    }

    /// ↑ and ↓ choose a model (false at the list's ends, so that a pane can go on to its
    /// next line), Return does what the row's first button does, Delete (or Backspace) what
    /// its second does, I imports a file.
    public func key(_ event: KeyEvent) -> Bool {
        guard setup != nil else { return false }
        let rows = self.rows
        switch event.code {
        case .up:
            guard selected > 0 else { return false }
            selected -= 1
        case .down:
            guard selected + 1 < rows.count else { return false }
            selected += 1
        case .home: selected = 0
        case .end: selected = max(0, rows.count - 1)
        case .enter, .character(" "):
            guard event.modifiers.isEmpty, rows.indices.contains(selected), let action = actions(for: rows[selected]).primary, action.isEnabled else { return false }
            message = nil
            action.run()
        case .delete, .backspace:
            guard rows.indices.contains(selected), let action = actions(for: rows[selected]).secondary else { return false }
            message = nil
            action.run()
        case .character(let character) where event.modifiers.isEmpty && (character == "i" || character == "I"):
            importFile()
        default: return false
        }
        return true
    }

    /// Import a Model File…: a GGUF file that is on this computer is copied into the folder of models.
    public func importFile() {
        guard let setup else { return }
        TUI.shared.present(FileDialog(title: "Choose a model file (GGUF).", mode: .open(multiple: false, folders: false), start: environment.home, action: "Import",
                                      home: environment.home) { [weak self] files, _ in
            guard let file = files.first else { return }
            Task { [weak self] in
                let problem = await setup.importModel(at: file)
                self?.message = problem
                TUI.shared.setNeedsDisplay()
            }
        })
    }
}

/// DuckDB > Models…: the list, in a panel of its own.
@MainActor
public final class ModelsPanel: Modal {
    private let environment: AppEnvironment
    private let list: ModelsList
    static let about = "\(AppEnvironment.name) answers with a model that runs on this computer. Nothing you ask and nothing in your data is sent anywhere. A larger model answers better and needs more memory."

    public init(environment: AppEnvironment) {
        self.environment = environment
        list = ModelsList(environment: environment)
        super.init()
    }

    public override func didDismiss() { list.detach() }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 96)
        let about = TextWidth.wrapped(Self.about, to: width - 4)
        let wanted = list.preferredHeight(width: width - 4, theme: theme) + about.count + 6
        var inner = Panel.draw(canvas, in: bounds, width: width, height: min(bounds.height - 2, max(14, wanted)), title: "Models", theme: theme)
        for line in about {
            let row = inner.takeTop(1)
            canvas.put(line, x: row.x, y: row.y, style: Style(fg: theme.secondary, bg: theme.raised))
        }
        _ = inner.takeTop(1)
        let foot = inner.takeBottom(1)
        _ = inner.takeBottom(1)
        list.draw(canvas, in: inner, theme: theme, isFocused: true)
        let hints = (list.hints + ["? help"]).joined(separator: " · ")
        canvas.put(TextWidth.truncated(hints, to: max(0, foot.width - 36)), x: foot.x, y: foot.y, style: Style(fg: theme.tertiary, bg: theme.raised))
        var titles = ["Done"]
        if environment.modelSetup != nil { titles.insert("Import a Model File…", at: 0) }
        Panel.buttons(canvas, titles, selected: nil, defaultIndex: titles.count - 1, right: foot.maxX, y: foot.y, theme: theme) { [weak self] index in
            guard let self else { return }
            if index == titles.count - 1 { self.dismiss() } else { self.list.importFile() }
        }
    }

    public override func key(_ event: KeyEvent) -> Bool {
        if event.is(.escape) {
            dismiss()
            return true
        }
        if event.is(.function(1)) || event.text == "?" {
            TUI.shared.present(HelpPanel(environment: environment, link: HelpPlace.models.link))
            return true
        }
        _ = list.key(event)
        return true
    }
}

/// DUX > About DUX.
@MainActor
public final class AboutPanel: Modal {
    private let environment: AppEnvironment

    public init(environment: AppEnvironment) {
        self.environment = environment
        super.init()
    }

    /// What the panel says, line by line (the first is the name).
    var lines: [String] {
        let duckdb = environment.engine.libraryVersion
        return [
            AppEnvironment.name,
            "The DuckDB User eXperience, in a terminal",
            "",
            "Version \(AppEnvironment.version) · DuckDB \(duckdb.hasPrefix("v") ? String(duckdb.dropFirst()) : duckdb)",
            "",
            "Everything runs on this computer. No telemetry.",
            "This is the terminal interface of the Mac app: the same windows, drawn with characters.",
        ]
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 64)
        var shown: [(String, Style)] = []
        for (index, line) in lines.enumerated() {
            let style = index == 0 ? Style(fg: theme.text, bg: theme.raised, .bold) : Style(fg: index == 3 ? theme.text : theme.secondary, bg: theme.raised)
            if line.isEmpty { shown.append(("", style)) } else { for piece in TextWidth.wrapped(line, to: width - 4) { shown.append((piece, style)) } }
        }
        let inner = Panel.draw(canvas, in: bounds, width: width, height: shown.count + 4, title: nil, theme: theme)
        for (index, line) in shown.enumerated() where inner.y + index < inner.maxY - 1 {
            canvas.putCentered(line.0, in: inner, y: inner.y + index, style: line.1)
        }
        Panel.buttons(canvas, ["OK"], selected: nil, defaultIndex: 0, right: inner.maxX, y: inner.maxY - 1, theme: theme) { [weak self] _ in self?.dismiss() }
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .escape, .enter, .character(" "): dismiss()
        default: break
        }
        return true
    }
}
