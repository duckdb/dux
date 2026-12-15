// Two parts of a database window that are small: the summary of a table (what a click on a
// table in the sidebar shows) and the window's hold on its terminal.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

/// The summary of a table or view: its first rows, the statistics of its columns, and its
/// definition. A tab of its own beside the query tabs; the next table clicked takes it.
@MainActor
final class SummaryView {
    private enum Section { case rows, definition }
    private let model: TableSummaryModel
    private let syntax: SQLSyntax
    private let grid = GridView()
    private let explorer: ColumnExplorer
    private var section = Section.rows
    private var definitionScroll = 0
    /// The buttons under the name, as the Mac's summary has them. "Query": a query tab on the
    /// object, and the summary's tab stays. "Keep": the summary's tab becomes a query tab.
    /// "Summarize": SUMMARIZE, run in a query tab.
    var onQuery: (() -> Void)?
    var onKeep: (() -> Void)?
    var onSummarize: (() -> Void)?
    /// Something to say in the window's line of notes (what was copied).
    var onNote: ((String) -> Void)?

    init(model: TableSummaryModel, syntax: SQLSyntax) {
        self.model = model
        self.syntax = syntax
        explorer = ColumnExplorer(model: model.statistics)
        grid.onInspect = { handle, row, column in TUI.shared.present(CellInspector(handle: handle, row: row, column: column)) }
        explorer.onSelect = { [weak self] column in self?.grid.selectColumn(column) }
        grid.onSelectionChange = { [weak self] in
            guard let self, let column = self.grid.selection?.focus.column else { return }
            self.explorer.reveal(column: column)
        }
    }

    private var rowCountText: String {
        switch model.rowCount {
        case .unknown: return ""
        case .estimate(let rows): return "about \(Words.rows(rows))"
        case .counting(let estimate): return estimate.map { "about \(Words.rows($0)), counting…" } ?? "counting…"
        case .exact(let rows): return Words.rows(rows)
        }
    }

    func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, isFocused: Bool) {
        canvas.fill(rect, theme.base)
        guard let target = model.target, rect.height > 4 else { return }
        var area = rect
        // The name with the facts, the comment when there is one, the buttons.
        let head = area.takeTop(model.comment == nil ? 2 : 3)
        var x = head.x + 1
        x += canvas.put(target.kind == .view ? "◫ " : "▦ ", x: x, y: head.y, style: Style(fg: theme.accent, bg: theme.background))
        x += canvas.put(target.qualifiedName, x: x, y: head.y, style: theme.base.bold)
        let facts = [target.kind == .view ? "view" : "table", Words.columns(target.columns.count), rowCountText].filter { !$0.isEmpty }.joined(separator: " · ")
        canvas.put("  " + facts, x: x, y: head.y, style: theme.quiet)
        if let comment = model.comment { canvas.put(TextWidth.truncated(comment, to: head.width - 2), x: head.x + 1, y: head.y + 1, style: theme.quiet) }
        // First rows | Definition.
        var right = head.maxX - 1
        for (title, value) in [("Definition", Section.definition), ("First Rows", Section.rows)] {
            let label = " " + title + " "
            right -= TextWidth.of(label)
            canvas.put(label, x: right, y: head.y, style: section == value ? Style(fg: theme.text, bg: theme.selectionQuiet, .bold) : theme.quiet)
            canvas.onClick(Rect(x: right, y: head.y, width: TextWidth.of(label), height: 1)) { [weak self] in
                self?.section = value
                TUI.shared.setNeedsDisplay()
            }
        }
        drawButtons(canvas, x: head.x + 1, right: head.maxX - 1, y: head.maxY - 1, target: target, theme: theme)
        model.statistics.isActive = section == .rows
        switch section {
        case .definition:
            let text = model.definition ?? (model.definitionState == .loading ? "Reading the definition…" : "There is no definition to show.")
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            definitionScroll = max(0, min(definitionScroll, max(0, lines.count - area.height)))
            canvas.fill(area, theme.codeStyle)
            for row in 0..<area.height where definitionScroll + row < lines.count {
                canvas.put(TextWidth.truncated(lines[definitionScroll + row].replacingOccurrences(of: "\t", with: "    "), to: area.width - 2), x: area.x + 1, y: area.y + row, style: theme.codeStyle)
            }
            canvas.hit(area) { [weak self] event in
                guard case .wheel(_, let dy) = event.kind, let self else { return false }
                self.definitionScroll = max(0, self.definitionScroll + dy * 3)
                return true
            }
        case .rows:
            if area.width >= 70 {
                explorer.draw(canvas, in: area.takeRight(min(38, max(28, area.width / 3))), theme: theme, title: model.profileBasis.isEmpty ? "Columns" : "Columns")
            }
            switch model.rowsState {
            case .ready:
                grid.show(model.rows)
                grid.isFocused = isFocused
                grid.draw(canvas, in: area, theme: theme)
            case .loading, .idle:
                canvas.putCentered(TUI.shared.spinner + " Reading the first rows…", in: area, y: area.y + area.height / 2, style: theme.quiet)
            case .notPreviewed(let why):
                canvas.putCentered(TextWidth.truncated(KeyWords.forTerminal(why), to: area.width - 4), in: area, y: area.y + area.height / 2 - 1, style: theme.quiet)
                let label = " Read It Anyway "
                let button = Rect(x: area.x + (area.width - TextWidth.of(label)) / 2, y: area.y + area.height / 2 + 1, width: TextWidth.of(label), height: 1)
                canvas.put(label, x: button.x, y: button.y, style: theme.button(isDefault: true, isFocused: false))
                canvas.onClick(button) { [weak self] in self?.model.runAnyway() }
            case .failed(let why):
                for (index, line) in TextWidth.wrapped(why, to: area.width - 4).enumerated() where index < area.height - 2 {
                    canvas.put(line, x: area.x + 2, y: area.y + 1 + index, style: Style(fg: theme.error, bg: theme.background))
                }
            }
        }
    }

    /// Query, Copy Name, Copy SELECT, Summarize from the left; Keep at the right. In a pane
    /// too narrow for all of them the ones that fit are drawn, Keep first.
    private func drawButtons(_ canvas: Canvas, x: Int, right: Int, y: Int, target: TableSummaryTarget, theme: Theme) {
        let syntax = self.syntax
        let keep = " Keep "
        var limit = right
        if right - x >= TextWidth.of(keep) {
            limit = right - TextWidth.of(keep)
            canvas.put(keep, x: limit, y: y, style: theme.button(isDefault: false, isFocused: false))
            canvas.onClick(Rect(x: limit, y: y, width: TextWidth.of(keep), height: 1)) { [weak self] in self?.onKeep?() }
            limit -= 2
        }
        let actions: [(String, () -> Void)] = [
            ("Query", { [weak self] in self?.onQuery?() }),
            ("Copy Name", { [weak self] in
                TUI.shared.copy(target.sqlName(syntax: syntax))
                self?.onNote?("Copied the name")
            }),
            ("Copy SELECT", { [weak self] in
                TUI.shared.copy(SQLText.select(columns: target.columns.map(\.name), from: target.sqlName(syntax: syntax), syntax: syntax))
                self?.onNote?("Copied the statement")
            }),
            ("Summarize", { [weak self] in self?.onSummarize?() }),
        ]
        var at = x
        for (title, action) in actions {
            let label = " " + title + " "
            let width = TextWidth.of(label)
            guard at + width <= limit else { break }
            canvas.put(label, x: at, y: y, style: theme.button(isDefault: false, isFocused: false))
            canvas.onClick(Rect(x: at, y: y, width: width, height: 1), action)
            at += width + 1
        }
    }

    func key(_ event: KeyEvent) -> Bool {
        if event.is(.tab) {
            section = section == .rows ? .definition : .rows
            return true
        }
        if section == .definition {
            switch event.code {
            case .up: definitionScroll = max(0, definitionScroll - 1)
            case .down: definitionScroll += 1
            case .pageUp: definitionScroll = max(0, definitionScroll - 10)
            case .pageDown: definitionScroll += 10
            default: return false
            }
            return true
        }
        return grid.key(event)
    }

    var gridView: GridView { grid }
}

/// The terminal of a window in Terminal mode: the DuckDB command line client, with what
/// went wrong when it could not be started.
@MainActor
final class TerminalHost {
    private(set) var pane: TerminalPane?
    private(set) var problem: String?

    init(executable: String, arguments: [String], directory: String?, preamble: String?, onExit: @escaping (String?) -> Void) {
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "DuckDB"
        if environment["LANG"] == nil, environment["LC_ALL"] == nil { environment["LANG"] = "C.UTF-8" }
        do {
            let pane = try TerminalPane(executable: executable, arguments: arguments, environment: environment, directory: directory, preamble: preamble, theme: TUI.shared.theme)
            pane.onExit = onExit
            self.pane = pane
        } catch {
            problem = "\(error.localizedDescription)"
        }
    }

    var isRunning: Bool { pane?.isRunning ?? false }

    func draw(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        pane?.draw(canvas, in: rect, theme: theme, isFocused: true)
    }

    func key(_ event: KeyEvent) -> Bool { pane?.key(event) ?? false }
    func paste(_ text: String) { pane?.paste(text) }
    func clear() { pane?.clear() }

    /// Ends the client and waits until it has let go of the file.
    func end() async {
        guard let pane else { return }
        pane.onExit = nil
        await pane.hangUp()
        self.pane = nil
    }
}
