// What is under the editor: the result of the tab in front as a grid (or what a statement
// did, or its error), with its line of status, the earlier results to step through, the
// Column Explorer beside it and the Execution view in its place.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public protocol ResultsPaneDelegate: AnyObject {
    func resultsPaneCancelRun(_ pane: ResultsPane)
    func resultsPane(_ pane: ResultsPane, selectStatement index: Int)
    func resultsPane(_ pane: ResultsPane, view entry: ResultEntry?)
    func resultsPane(_ pane: ResultsPane, step direction: Int)
    func resultsPane(_ pane: ResultsPane, allowRemotePreviews allow: Bool)
    func resultsPane(_ pane: ResultsPane, installExtension name: String)
    func resultsPaneRunAbove(_ pane: ResultsPane)
    func resultsPaneWantsFocus(_ pane: ResultsPane)
    func resultsPaneDidFinish(_ pane: ResultsPane)
    func resultsPaneShowEarlier(_ pane: ResultsPane)
}

/// The statistics of a result's columns, one card for each: the Column Explorer.
@MainActor
public final class ColumnExplorer {
    public let model: StatisticsModel
    private var scroll = 0
    private var cardRows: [Int: Int] = [:]
    public var selectedColumn: Int?
    public var onSelect: ((Int) -> Void)?

    public init(model: StatisticsModel? = nil) {
        let model = model ?? StatisticsModel()
        self.model = model
        model.onChange = { TUI.shared.setNeedsDisplay() }
    }

    private static let bars: [Character] = [" ", "▁", "▂", "▃", "▄", "▅", "▆", "▇", "█"]

    /// The lines of one card.
    private func lines(of card: ColumnCard, width: Int, theme: Theme, background: Color) -> [[(String, Style)]] {
        let quiet = Style(fg: theme.secondary, bg: background)
        let faint = Style(fg: theme.tertiary, bg: background)
        var lines: [[(String, Style)]] = []
        let type = card.column.shortTypeName.lowercased()
        let name = TextWidth.truncated(card.column.name, to: max(4, width - TextWidth.of(type) - 2))
        lines.append([(name, Style(fg: theme.text, bg: background, .bold)), (String(repeating: " ", count: max(1, width - TextWidth.of(name) - TextWidth.of(type))), quiet), (type, faint)])
        guard let summary = card.summary else {
            lines.append([("…", faint)])
            return lines
        }
        var facts: [String] = []
        facts.append(summary.nullCount == 0 ? "no nulls" : "\(Words.percent(summary.nullFraction)) null")
        facts.append("\(summary.isDistinctCountExact ? "" : "~")\(Words.compact(summary.approximateDistinctCount)) distinct")
        lines.append([(TextWidth.truncated(facts.joined(separator: " · "), to: width), quiet)])
        if let range = card.rangeText { lines.append([(TextWidth.truncated(range, to: width), quiet)]) }
        if let mean = summary.mean { lines.append([(TextWidth.truncated("mean \(Words.number(mean))", to: width), quiet)]) }
        if let histogram = card.histogram, !histogram.bins.isEmpty {
            let most = max(1, histogram.bins.map(\.count).max() ?? 1)
            var text = ""
            for bin in histogram.bins.prefix(width) {
                let level = bin.count == 0 ? 0 : max(1, Int((Double(bin.count) / Double(most) * 8).rounded()))
                text.append(Self.bars[level])
            }
            lines.append([(text, Style(fg: theme.accent, bg: background))])
        } else if let top = card.topValues, !top.entries.isEmpty {
            let most = max(1, top.entries.map(\.count).max() ?? 1)
            for entry in top.entries.prefix(5) {
                let count = Words.compact(entry.count)
                let barWidth = max(1, Int(Double(entry.count) / Double(most) * 8))
                let label = TextWidth.truncated(entry.value.map { CellText.oneLine($0, limit: 40) } ?? "NULL", to: max(4, width - 10 - count.count))
                lines.append([(String(repeating: "▇", count: barWidth) + String(repeating: " ", count: 9 - barWidth), Style(fg: theme.accent, bg: background)),
                              (label, entry.value == nil ? faint : quiet), (" " + count, faint)])
            }
            if top.otherCount > 0 { lines.append([("         other " + Words.compact(top.otherCount), faint)]) }
        }
        return lines
    }

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, title: String = "Columns") {
        let background = theme.chrome
        let quiet = Style(fg: theme.secondary, bg: background)
        canvas.fill(rect, quiet)
        guard rect.width > 12, rect.height > 2 else { return }
        var area = rect.inset(left: 1, right: 1)
        let head = area.takeTop(1)
        canvas.put(title, x: head.x, y: head.y, style: Style(fg: theme.text, bg: background, .bold))
        if !model.basis.isEmpty { canvas.putRight(TextWidth.truncated(model.basis, to: head.width - TextWidth.of(title) - 2), right: head.maxX, y: head.y, style: Style(fg: theme.tertiary, bg: background)) }
        switch model.phase {
        case .unavailable(let why), .failed(let why):
            for (index, line) in TextWidth.wrapped(why, to: area.width).enumerated() where index < area.height {
                canvas.put(line, x: area.x, y: area.y + 1 + index, style: quiet)
            }
            return
        case .idle where model.cards.isEmpty:
            canvas.put("No result to describe", x: area.x, y: area.y + 1, style: Style(fg: theme.tertiary, bg: background))
            return
        default: break
        }
        let clip = canvas.clipped(to: area)
        var y = area.y + 1 - scroll
        cardRows = [:]
        var firstVisible: Int?, lastVisible = 0
        for card in model.cards {
            let isSelected = selectedColumn == card.index
            let cardBackground = isSelected ? theme.selectionQuiet : background
            let lines = lines(of: card, width: area.width - 1, theme: theme, background: cardBackground)
            cardRows[card.index] = y - area.y + scroll
            if y + lines.count > area.y, y < area.maxY {
                if firstVisible == nil { firstVisible = card.index }
                lastVisible = card.index
                if isSelected { clip.fill(Rect(x: area.x - 1, y: y, width: area.width + 2, height: lines.count), Style(fg: theme.text, bg: cardBackground)) }
                for (offset, line) in lines.enumerated() { clip.put(line, x: area.x, y: y + offset) }
                let index = card.index
                clip.hit(Rect(x: area.x - 1, y: y, width: area.width + 2, height: lines.count)) { [weak self] event in
                    guard case .down(.left) = event.kind, let self else { return false }
                    self.selectedColumn = index
                    self.onSelect?(index)
                    return true
                }
            }
            y += lines.count + 1
        }
        let total = y - area.y + scroll
        scroll = max(0, min(scroll, max(0, total - area.height)))
        // Histograms are made for the cards that are looked at.
        if let firstVisible { model.visibleColumns = firstVisible..<(lastVisible + 1) }
        if case .loading = model.phase { canvas.put(TUI.shared.spinner, x: head.x + TextWidth.of(title) + 1, y: head.y, style: Style(fg: theme.accent, bg: background)) }
        canvas.hit(rect) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll = max(0, self.scroll + dy * 3)
            return true
        }
    }

    /// Brings a column's card into view.
    public func reveal(column: Int) {
        selectedColumn = column
        if let row = cardRows[column] { scroll = max(0, row - 2) }
    }

    public func scroll(by rows: Int) { scroll = max(0, scroll + rows) }
}

/// How a statement was executed: its operators as a tree, with their times and rows.
@MainActor
final class ExecutionView {
    private var scroll = 0

    func draw(_ canvas: Canvas, in rect: Rect, trace: ExecutionTrace?, note: String?, theme: Theme) {
        let base = theme.base
        canvas.fill(rect, base)
        guard let trace else {
            let text = KeyWords.forTerminal(note ?? "Nothing was run yet.\nRun a statement to see how DuckDB executed it.")
            for (index, line) in TextWidth.wrapped(text, to: rect.width - 4).enumerated() where index < rect.height - 1 {
                canvas.put(line, x: rect.x + 2, y: rect.y + 1 + index, style: theme.quiet)
            }
            return
        }
        let rows = OperatorTree.rows(of: trace)
        var area = rect.inset(left: 1, right: 1)
        let head = area.takeTop(2)
        canvas.put(trace.title, x: head.x, y: head.y, style: base.bold)
        canvas.put(TextWidth.truncated(trace.caption, to: head.width), x: head.x, y: head.y + 1, style: theme.quiet)
        let timeWidth = 9, rowsWidth = 12, barWidth = 10
        let nameWidth = max(12, area.width - timeWidth - rowsWidth - barWidth - 4)
        scroll = max(0, min(scroll, max(0, rows.count - (area.height - 1))))
        canvas.put(TextWidth.padded("Operator", to: nameWidth) + TextWidth.padded(trace.isEstimated ? "" : "Time", to: timeWidth + barWidth + 2, trailing: false)
                   + TextWidth.padded(trace.isEstimated ? "Estimated rows" : "Rows", to: rowsWidth + 2, trailing: true), x: area.x, y: area.y, style: theme.faint)
        for line in 0..<(area.height - 1) {
            let index = scroll + line
            guard index < rows.count else { break }
            let row = rows[index]
            let y = area.y + 1 + line
            var prefix = ""
            for depth in 0..<row.depth { prefix += row.guides.contains(depth) ? "│ " : "  " }
            if row.isBranch { prefix = String(prefix.dropLast(2)) + (row.isLastBranch ? "└ " : "├ ") }
            var x = area.x
            x += canvas.put(prefix, x: x, y: y, style: theme.faint)
            let nameRoom = max(4, nameWidth - TextWidth.of(prefix) - 1)
            let name = TextWidth.truncated(row.name, to: nameRoom)
            x += canvas.put(name, x: x, y: y, style: row.isSlow ? Style(fg: theme.warning, bg: theme.background, .bold) : base.bold)
            if !row.summary.isEmpty, nameRoom - TextWidth.of(name) > 6 {
                canvas.put(" " + TextWidth.truncated(row.summary, to: nameRoom - TextWidth.of(name) - 1), x: x, y: y, style: theme.faint)
            }
            var column = area.x + nameWidth
            if !trace.isEstimated {
                let filled = Int((row.fraction * Double(barWidth)).rounded())
                canvas.put(String(repeating: "█", count: filled), x: column, y: y, style: Style(fg: row.isSlow ? theme.warning : theme.accent, bg: theme.background))
                canvas.put(String(repeating: "░", count: barWidth - filled), x: column + filled, y: y, style: theme.line)
                column += barWidth + 1
                canvas.put(TextWidth.padded(Words.elapsed(row.seconds), to: timeWidth, trailing: true), x: column, y: y, style: theme.quiet)
                column += timeWidth + 1
            } else {
                column += barWidth + timeWidth + 2
            }
            let count = trace.isEstimated ? row.estimatedRows.map(Words.count) ?? "" : Words.count(row.rows)
            canvas.put(TextWidth.padded(count, to: rowsWidth, trailing: true), x: column, y: y, style: theme.quiet)
        }
        canvas.hit(rect) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll = max(0, self.scroll + dy * 3)
            return true
        }
    }

    func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .up: scroll = max(0, scroll - 1)
        case .down: scroll += 1
        case .pageUp: scroll = max(0, scroll - 10)
        case .pageDown: scroll += 10
        case .home: scroll = 0
        default: return false
        }
        return true
    }
}

@MainActor
public final class ResultsPane {
    public enum Mode { case results, execution }

    public weak var delegate: ResultsPaneDelegate?
    public let grid = GridView()
    public let explorer = ColumnExplorer()
    private let execution = ExecutionView()
    public var mode = Mode.results
    /// The Column Explorer is wanted (it shows when there is room and a result).
    public var isExplorerWanted = true
    public var isFocused = false { didSet { grid.isFocused = isFocused } }
    private var state = ResultPaneState(body: .empty)
    private var progress: RunProgressState?
    private var history: ResultHistory?
    private var transientNote: (text: String, until: TimeInterval)?
    private var errorButtons: [(title: String, action: () -> Void)] = []

    public init() {
        grid.onFocusRequest = { [weak self] in
            guard let self else { return }
            self.delegate?.resultsPaneWantsFocus(self)
        }
        grid.onEscape = { [weak self] in
            guard let self else { return }
            // Back to the latest result, when an earlier one is shown; else back to the text.
            if self.state.isHistorical { self.delegate?.resultsPane(self, view: nil) } else { self.delegate?.resultsPaneDidFinish(self) }
        }
        grid.onInspect = { handle, row, column in TUI.shared.present(CellInspector(handle: handle, row: row, column: column)) }
        grid.onNote = { [weak self] text in self?.say(text) }
        grid.onSelectionChange = { [weak self] in
            guard let self, let column = self.grid.selection?.focus.column else { return }
            self.explorer.reveal(column: column)
        }
        explorer.onSelect = { [weak self] column in self?.grid.selectColumn(column) }
    }

    /// One line in the status place for a few seconds.
    public func say(_ text: String) {
        transientNote = (text, ProcessInfo.processInfo.systemUptime + 5)
        TUI.shared.setNeedsDisplay()
    }

    public func show(_ state: ResultPaneState, progress: RunProgressState?, history: ResultHistory?) {
        self.state = state
        self.progress = progress
        self.history = history
        if case .grid(let slot) = state.body {
            grid.show(slot)
            grid.isDimmed = state.isDimmed
            explorer.model.show(slot.current)
        } else {
            grid.show(nil)
            explorer.model.show(nil)
        }
        explorer.model.isActive = isExplorerShown
    }

    private var hasGrid: Bool {
        if case .grid = state.body { return true }
        return false
    }
    private var isExplorerShown: Bool { isExplorerWanted && hasGrid && mode == .results }

    public var visibleHandle: ResultHandle? { hasGrid ? grid.currentHandle : nil }

    // MARK: drawing

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        guard rect.height >= 3 else {
            canvas.fill(rect, theme.base)
            return
        }
        var area = rect
        let head = area.takeTop(1)
        let status = area.takeBottom(1)
        drawHead(canvas, head, theme)
        var banner = Rect.zero
        if state.banner != nil, area.height > 3 { banner = area.takeTop(1) }
        if let text = state.banner, !banner.isEmpty {
            let style = Style(fg: state.bannerStyle == .error ? theme.error : theme.warning, bg: theme.raised)
            canvas.fill(banner, style)
            canvas.put(" " + TextWidth.truncated(KeyWords.forTerminal(text), to: banner.width - 30), x: banner.x, y: banner.y, style: style)
            if state.remoteConsent != nil {
                Panel.buttons(canvas, ["Allow", "Not Now"], selected: nil, defaultIndex: 0, right: banner.maxX - 1, y: banner.y, theme: theme) { [weak self] index in
                    guard let self else { return }
                    self.delegate?.resultsPane(self, allowRemotePreviews: index == 0)
                }
            }
        }
        explorer.model.isActive = isExplorerShown
        if mode == .execution {
            execution.draw(canvas, in: area, trace: state.trace, note: state.traceNote, theme: theme)
        } else {
            var body = area
            if isExplorerShown, body.width >= 70 {
                let side = body.takeRight(min(38, max(28, body.width / 3)))
                explorer.draw(canvas, in: side, theme: theme)
            }
            drawBody(canvas, body, theme)
        }
        drawStatus(canvas, status, theme)
    }

    private func drawHead(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        let style = Style(fg: theme.secondary, bg: theme.chrome)
        canvas.fill(rect, style)
        var x = rect.x + 1
        let title = state.paneTitle
        if !title.isEmpty {
            let titleStyle: Style
            switch state.body {
            case .error: titleStyle = Style(fg: theme.error, bg: theme.chrome, .bold)
            default: titleStyle = Style(fg: state.source == .preview && !state.isHistorical ? theme.accent : theme.text, bg: theme.chrome, .bold)
            }
            x += canvas.put(title, x: x, y: rect.y, style: titleStyle) + 2
        }
        if state.isPreviewing || state.isRunning { x += canvas.put(TUI.shared.spinner + " ", x: x, y: rect.y, style: Style(fg: theme.accent, bg: theme.chrome)) }
        // The earlier results of the tab: step through them, or list them.
        if let history, !history.entries.isEmpty {
            let count = history.entries.count
            let position = history.viewed.flatMap { viewed in history.entries.firstIndex { $0 === viewed } }
            let label = position.map { "\($0 + 1) of \(count)" } ?? "\(count) earlier"
            let older = Rect(x: x, y: rect.y, width: 3, height: 1)
            canvas.put(" ◂ ", x: older.x, y: rect.y, style: Style(fg: theme.accent, bg: theme.chrome))
            canvas.onClick(older) { [weak self] in
                guard let self else { return }
                self.delegate?.resultsPane(self, step: 1)
            }
            x += 3
            let list = Rect(x: x, y: rect.y, width: TextWidth.of(label), height: 1)
            canvas.put(label, x: x, y: rect.y, style: Style(fg: theme.text, bg: theme.chrome).underlined)
            canvas.onClick(list) { [weak self] in
                guard let self else { return }
                self.delegate?.resultsPaneShowEarlier(self)
            }
            x += list.width
            let newer = Rect(x: x, y: rect.y, width: 3, height: 1)
            canvas.put(" ▸ ", x: newer.x, y: rect.y, style: Style(fg: position == nil ? theme.tertiary : theme.accent, bg: theme.chrome))
            canvas.onClick(newer) { [weak self] in
                guard let self else { return }
                self.delegate?.resultsPane(self, step: -1)
            }
            x += 3
            if state.isHistorical {
                let latest = " Latest "
                let latestRect = Rect(x: x + 1, y: rect.y, width: TextWidth.of(latest), height: 1)
                canvas.put(latest, x: latestRect.x, y: rect.y, style: theme.button(isDefault: false, isFocused: false))
                canvas.onClick(latestRect) { [weak self] in
                    guard let self else { return }
                    self.delegate?.resultsPane(self, view: nil)
                }
            }
        }
        // Results | Execution, at the right.
        var right = rect.maxX - 1
        for (title, value) in [("Execution", Mode.execution), ("Results", Mode.results)] {
            let label = " " + title + " "
            right -= TextWidth.of(label)
            let isOn = mode == value
            canvas.put(label, x: right, y: rect.y, style: isOn ? Style(fg: theme.text, bg: theme.selectionQuiet, .bold) : style)
            canvas.onClick(Rect(x: right, y: rect.y, width: TextWidth.of(label), height: 1)) { [weak self] in
                self?.mode = value
                TUI.shared.setNeedsDisplay()
            }
        }
    }

    private func drawBody(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        errorButtons = []
        switch state.body {
        case .grid:
            grid.draw(canvas, in: rect, theme: theme)
        case .empty:
            canvas.fill(rect, theme.base)
            canvas.hit(rect) { [weak self] event in
                guard case .down = event.kind, let self else { return false }
                self.delegate?.resultsPaneWantsFocus(self)
                return true
            }
        case .running:
            canvas.fill(rect, theme.base)
            let y = rect.y + rect.height / 2
            canvas.putCentered(TUI.shared.spinner + " " + progressText, in: rect, y: y, style: theme.quiet)
            let cancel = " Cancel "
            let button = Rect(x: rect.x + (rect.width - TextWidth.of(cancel)) / 2, y: y + 2, width: TextWidth.of(cancel), height: 1)
            if button.y < rect.maxY {
                canvas.put(cancel, x: button.x, y: button.y, style: theme.button(isDefault: false, isFocused: false))
                canvas.onClick(button) { [weak self] in
                    guard let self else { return }
                    self.delegate?.resultsPaneCancelRun(self)
                }
            }
        case .message(let text):
            canvas.fill(rect, theme.base)
            canvas.putCentered(text, in: rect, y: rect.y + rect.height / 2, style: theme.base)
        case .error(let error):
            canvas.fill(rect, theme.base)
            var y = rect.y + 1
            let x = rect.x + 2
            let width = rect.width - 4
            canvas.put(TextWidth.truncated(error.title, to: width), x: x, y: y, style: Style(fg: theme.error, bg: theme.background, .bold))
            y += 1
            canvas.put(TextWidth.truncated(error.kind, to: width), x: x, y: y, style: theme.quiet)
            y += 2
            for line in TextWidth.wrapped(error.message, to: width) where y < rect.maxY - 2 {
                canvas.put(line, x: x, y: y, style: theme.base)
                y += 1
            }
            if let context = error.context, y + 3 < rect.maxY {
                y += 1
                for line in context.text.split(separator: "\n", omittingEmptySubsequences: false) {
                    canvas.put(TextWidth.truncated(String(line), to: width), x: x, y: y, style: Style(fg: theme.codeText, bg: theme.background))
                    y += 1
                }
            }
            var buttons: [(String, () -> Void)] = []
            if let name = error.installExtension {
                buttons.append(("Install “\(name)”…", { [weak self] in
                    guard let self else { return }
                    self.delegate?.resultsPane(self, installExtension: name)
                }))
            }
            if error.canRunAbove {
                buttons.append(("Run Statements Above First", { [weak self] in
                    guard let self else { return }
                    self.delegate?.resultsPaneRunAbove(self)
                }))
            }
            errorButtons = buttons.map { (title: $0.0, action: $0.1) }
            if !buttons.isEmpty, y + 1 < rect.maxY {
                var bx = x
                for (title, action) in buttons {
                    let label = " " + title + " "
                    canvas.put(label, x: bx, y: y + 1, style: theme.button(isDefault: true, isFocused: false))
                    canvas.onClick(Rect(x: bx, y: y + 1, width: TextWidth.of(label), height: 1), action)
                    bx += TextWidth.of(label) + 2
                }
            }
        }
    }

    private var progressText: String {
        guard let progress else { return "Running…" }
        var text = "Running… \(Words.elapsed(progress.elapsed))"
        if case .determinate(let fraction) = progress.bar { text += " · \(Int(fraction * 100))%" }
        if progress.rowsProcessed > 0 { text += " · \(Words.compact(Int(clamping: progress.rowsProcessed))) rows" }
        return text
    }

    private func drawStatus(_ canvas: Canvas, _ rect: Rect, _ theme: Theme) {
        let style = Style(fg: theme.secondary, bg: theme.chrome)
        canvas.fill(rect, style)
        var text = KeyWords.forTerminal(state.status)
        if state.isRunning, state.body.isRunning == false { text = progressText + (text.isEmpty ? "" : " · " + text) }
        if let note = transientNote {
            if note.until > ProcessInfo.processInfo.systemUptime { text = note.text } else { transientNote = nil }
        }
        // A run of several statements: step through them.
        var right = rect.maxX - 1
        if state.statementCount > 1 {
            let label = " ‹ \(state.statementIndex + 1)/\(state.statementCount) › "
            right -= TextWidth.of(label)
            canvas.put(label, x: right, y: rect.y, style: Style(fg: theme.accent, bg: theme.chrome))
            let half = TextWidth.of(label) / 2
            canvas.onClick(Rect(x: right, y: rect.y, width: half, height: 1)) { [weak self] in
                guard let self, self.state.statementIndex > 0 else { return }
                self.delegate?.resultsPane(self, selectStatement: self.state.statementIndex - 1)
            }
            canvas.onClick(Rect(x: right + half, y: rect.y, width: TextWidth.of(label) - half, height: 1)) { [weak self] in
                guard let self, self.state.statementIndex + 1 < self.state.statementCount else { return }
                self.delegate?.resultsPane(self, selectStatement: self.state.statementIndex + 1)
            }
        }
        if let selection = grid.selection, hasGrid, mode == .results, !selection.isSingleCell {
            let label = "\(Words.rows(selection.rows.count)) × \(Words.columns(selection.columns.count)) selected  "
            right -= TextWidth.of(label)
            canvas.put(label, x: right, y: rect.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
        }
        canvas.put(" " + TextWidth.truncated(text, to: max(0, right - rect.x - 2)), x: rect.x, y: rect.y, style: style)
    }

    // MARK: keys

    public func key(_ event: KeyEvent) -> Bool {
        if event.isCharacter("["), state.statementCount > 1, state.statementIndex > 0 {
            delegate?.resultsPane(self, selectStatement: state.statementIndex - 1)
            return true
        }
        if event.isCharacter("]"), state.statementCount > 1, state.statementIndex + 1 < state.statementCount {
            delegate?.resultsPane(self, selectStatement: state.statementIndex + 1)
            return true
        }
        if mode == .execution {
            if event.is(.escape) { mode = .results; return true }
            return execution.key(event)
        }
        if hasGrid { return grid.key(event) }
        if event.is(.escape) {
            if state.isHistorical { delegate?.resultsPane(self, view: nil) } else { delegate?.resultsPaneDidFinish(self) }
            return true
        }
        if event.is(.enter), let first = errorButtons.first {
            first.action()
            return true
        }
        return false
    }
}

private extension ResultPaneState.Body {
    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}
