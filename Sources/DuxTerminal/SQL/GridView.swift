// A result as a grid: the header with the columns' names and types, the rows as they are
// read (`ResultPageCache`: a large result opens at once), a selection of cells that can be
// copied, sorting by a click on a header. The same grid shows a result in the SQL editor
// and under an answer in Ask.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class GridView {
    public private(set) var slot: ResultSlot?
    private var handle: ResultHandle?
    private var cache: ResultPageCache?
    public var selection: GridSelection?
    private var topRow = 0
    private var firstColumn = 0
    private var widths: [Int] = []
    private var widthsAreMeasured = false
    private var bodyRect = Rect.zero
    private var visibleColumns: [(index: Int, x: Int, width: Int)] = []
    public var isFocused = false
    public var isDimmed = false
    /// Space, Return or a double click on a cell.
    public var onInspect: ((ResultHandle, Int, Int) -> Void)?
    public var onFocusRequest: (() -> Void)?
    /// Esc with nothing else to close.
    public var onEscape: (() -> Void)?
    /// After the selection changed (the Column Explorer follows it).
    public var onSelectionChange: (() -> Void)?
    /// One line to say (a copy that was refused, how much was copied).
    public var onNote: ((String) -> Void)?
    private var sortTask: Task<Void, Never>?

    public init() {}

    public var rowCount: Int { handle?.rowCount ?? 0 }
    public var columns: [ResultColumn] { handle?.columns ?? [] }
    public var currentHandle: ResultHandle? { handle }

    /// Shows a result (or none). The same result in another order keeps the place.
    public func show(_ slot: ResultSlot?) {
        let new = slot?.current
        if let new, let old = handle, new === old, self.slot === slot { return }
        let sameSlot = slot != nil && self.slot === slot
        self.slot = slot
        handle = new
        cache?.cancel()
        cache = new.map { ResultPageCache(handle: $0) }
        cache?.onLoad = { [weak self] rows in
            guard let self else { return }
            if !self.widthsAreMeasured, rows.lowerBound == 0 { self.measure() }
            TUI.shared.setNeedsDisplay()
        }
        slot?.onViewChange = { [weak self, weak slot] in
            guard let self, let slot, self.slot === slot else { return }
            self.show(slot)
            TUI.shared.setNeedsDisplay()
        }
        if !sameSlot {
            topRow = 0
            firstColumn = 0
            selection = nil
            widthsAreMeasured = false
            widths = columns.map { min(40, max(4, TextWidth.of($0.name), TextWidth.of(Self.typeLabel($0)))) }
        } else {
            selection = selection?.clamped(rowCount: rowCount, columnCount: columns.count)
        }
        cache?.want(rows: 0..<min(rowCount, 200))
    }

    private static func typeLabel(_ column: ResultColumn) -> String { column.shortTypeName.lowercased() }

    /// The widths of the columns: what their names and the first rows need, within limits.
    private func measure() {
        guard let cache else { return }
        var measured = columns.map { max(4, TextWidth.of($0.name) + 2, TextWidth.of(Self.typeLabel($0))) }
        let sample = min(rowCount, 200)
        for row in 0..<sample {
            for column in 0..<columns.count {
                guard case .some(let value) = cache.text(row: row, column: column) else { continue }
                let width = value.map { TextWidth.of(CellText.oneLine($0, limit: 60)) } ?? 4
                if width > measured[column] { measured[column] = width }
            }
        }
        widths = measured.map { min(48, $0) }
        widthsAreMeasured = sample > 0 && cache.isLoaded(row: 0)
    }

    private var gutterWidth: Int { max(3, Words.count(max(1, rowCount)).count + 1) }

    // MARK: drawing

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        guard let cache, rect.height >= 3, rect.width > 8 else {
            canvas.fill(rect, theme.base)
            return
        }
        let base = theme.base
        let dim = { (style: Style) -> Style in self.isDimmed ? style.with(fg: theme.tertiary) : style }
        canvas.fill(rect, base)
        var area = rect
        let header = area.takeTop(2)
        bodyRect = area
        let gutter = gutterWidth
        // Which columns fit, from the first one shown.
        firstColumn = max(0, min(firstColumn, max(0, columns.count - 1)))
        visibleColumns = []
        var x = rect.x + gutter + 1
        var index = firstColumn
        while index < columns.count, x < rect.maxX {
            let width = min(widths[index], max(4, rect.maxX - x))
            visibleColumns.append((index, x, width))
            x += width + 2
            index += 1
        }
        topRow = max(0, min(topRow, max(0, rowCount - area.height)))
        cache.want(rows: topRow..<min(rowCount, topRow + area.height + 40))

        // The header: names, with how the result is sorted; under them the types.
        let headStyle = Style(fg: theme.text, bg: theme.chrome, .bold)
        canvas.fill(header, Style(fg: theme.secondary, bg: theme.chrome))
        let clip = canvas.clipped(to: rect)
        for column in visibleColumns {
            let info = columns[column.index]
            let indicator: String
            switch slot?.sort.indicator(for: column.index) ?? .none {
            case .ascending: indicator = " ▲"
            case .descending: indicator = " ▼"
            case .none: indicator = ""
            }
            let isSelectedColumn = selection.map { $0.columns.contains(column.index) } ?? false
            let name = TextWidth.truncated(info.name, to: max(1, column.width - TextWidth.of(indicator))) + indicator
            let nameX = info.alignment == .trailing ? column.x + column.width - TextWidth.of(name) : column.x
            clip.put(name, x: nameX, y: header.y, style: isSelectedColumn && isFocused ? headStyle.with(fg: theme.accent) : headStyle)
            let type = TextWidth.truncated(Self.typeLabel(info), to: column.width)
            clip.put(type, x: info.alignment == .trailing ? column.x + column.width - TextWidth.of(type) : column.x, y: header.y + 1,
                     style: Style(fg: theme.tertiary, bg: theme.chrome))
            let columnIndex = column.index
            canvas.hit(Rect(x: column.x - 1, y: header.y, width: column.width + 2, height: 2)) { [weak self] event in
                guard let self else { return false }
                if case .down(.left) = event.kind {
                    self.onFocusRequest?()
                    self.sort(by: columnIndex)
                    return true
                }
                return false
            }
        }
        if slot?.isSorting == true { clip.put(TUI.shared.spinner, x: rect.x + 1, y: header.y, style: Style(fg: theme.accent, bg: theme.chrome)) }

        // The rows.
        for line in 0..<area.height {
            let row = topRow + line
            guard row < rowCount else { break }
            let y = area.y + line
            let isFocusRow = selection.map { $0.rows.contains(row) } ?? false
            clip.put(TextWidth.padded(Words.count(row + 1), to: gutter, trailing: true), x: rect.x, y: y,
                     style: Style(fg: isFocusRow && isFocused ? theme.secondary : theme.tertiary, bg: theme.background))
            for column in visibleColumns {
                let info = columns[column.index]
                let isSelected = selection?.contains(row: row, column: column.index) ?? false
                let isFocusCell = selection.map { $0.focus.row == row && $0.focus.column == column.index } ?? false
                var style = dim(base)
                var shown: String
                switch cache.text(row: row, column: column.index) {
                case .none:
                    shown = "…"
                    style = style.with(fg: theme.tertiary)
                case .some(.none):
                    shown = "NULL"
                    style = Style(fg: theme.tertiary, bg: theme.background, .italic)
                case .some(.some(let value)):
                    shown = CellText.oneLine(value, limit: column.width + 8)
                    if info.typeClass == .number { style = style.with(fg: isDimmed ? theme.tertiary : theme.text) }
                }
                if isSelected {
                    style.bg = isFocused ? (isFocusCell ? theme.selection : theme.selection.mixed(with: theme.background, 0.45)) : theme.selectionQuiet
                    if isFocused { style.fg = theme.accentText }
                }
                let cut = TextWidth.truncated(shown, to: column.width)
                if isSelected { clip.fill(Rect(x: column.x - 1, y: y, width: column.width + 2, height: 1), style) }
                clip.put(cut, x: info.alignment == .trailing ? column.x + column.width - TextWidth.of(cut) : column.x, y: y, style: style)
            }
        }
        // More columns to the left or the right: marked in the header's corners.
        if firstColumn > 0 { clip.put("◂", x: rect.x + gutter, y: header.y, style: Style(fg: theme.accent, bg: theme.chrome)) }
        if let last = visibleColumns.last, last.index < columns.count - 1 || last.x + widths[last.index] > rect.maxX {
            clip.put("▸", x: rect.maxX - 1, y: header.y, style: Style(fg: theme.accent, bg: theme.chrome))
        }
        // Where the rows are, when there are more than fit: a mark at the right edge.
        if rowCount > area.height, area.height > 2 {
            let position = area.y + Int(Double(topRow) / Double(max(1, rowCount - area.height)) * Double(area.height - 1))
            clip.put("┃", x: rect.maxX - 1, y: position, style: Style(fg: theme.tertiary, bg: theme.background))
        }

        canvas.hit(area) { [weak self] event in
            guard let self else { return false }
            switch event.kind {
            case .down(let button):
                self.onFocusRequest?()
                guard let cell = self.cell(at: event.position) else { return true }
                if button == .right {
                    if !(self.selection?.contains(row: cell.row, column: cell.column) ?? false) { self.select(GridSelection(anchor: cell)) }
                    self.showMenu(at: event.position)
                    return true
                }
                if event.position.x < rect.x + gutter {
                    // The row's number: the whole row.
                    self.select(GridSelection.rows(cell.row...cell.row, columnCount: self.columns.count))
                } else if event.modifiers.contains(.shift), let current = self.selection {
                    self.select(GridSelection(anchor: current.anchor, focus: cell))
                } else {
                    self.select(GridSelection(anchor: cell))
                    if event.clicks >= 2, let handle = self.handle { self.onInspect?(handle, cell.row, cell.column) }
                }
                return true
            case .drag(.left):
                guard let current = self.selection, let cell = self.cell(at: event.position, clamped: true) else { return true }
                self.select(GridSelection(anchor: current.anchor, focus: cell), reveal: true)
                return true
            case .wheel(let dx, let dy):
                if event.modifiers.contains(.shift) || dx != 0 {
                    self.firstColumn = max(0, min(self.columns.count - 1, self.firstColumn + (dx != 0 ? dx : dy)))
                } else {
                    self.topRow = max(0, min(max(0, self.rowCount - area.height), self.topRow + dy * 3))
                }
                return true
            default: return false
            }
        }
    }

    private func cell(at point: Point, clamped: Bool = false) -> GridCell? {
        guard rowCount > 0, !columns.isEmpty else { return nil }
        var row = topRow + point.y - bodyRect.y
        if clamped { row = max(0, min(rowCount - 1, row)) }
        guard row >= 0, row < rowCount else { return nil }
        var column = visibleColumns.first { point.x >= $0.x - 1 && point.x < $0.x + $0.width + 1 }?.index
        if column == nil {
            if let first = visibleColumns.first, point.x < first.x { column = first.index } else { column = visibleColumns.last?.index }
        }
        return column.map { GridCell(row: row, column: $0) }
    }

    private func select(_ new: GridSelection?, reveal: Bool = true) {
        selection = new
        if reveal, let focus = new?.focus { self.reveal(focus) }
        onSelectionChange?()
    }

    private func reveal(_ cell: GridCell) {
        let height = max(1, bodyRect.height)
        if cell.row < topRow { topRow = cell.row }
        if cell.row >= topRow + height { topRow = cell.row - height + 1 }
        if cell.column < firstColumn { firstColumn = cell.column }
        // To the right: move on until the column is among those that fit whole.
        var guardCount = 0
        while guardCount < columns.count, cell.column > firstColumn {
            var x = gutterWidth + 1
            var fits = false
            for index in firstColumn..<columns.count {
                x += widths[index] + 2
                if index == cell.column { fits = x - 2 <= bodyRect.width; break }
                if x > bodyRect.width { break }
            }
            if fits { break }
            firstColumn += 1
            guardCount += 1
        }
    }

    /// Shows a column (the Column Explorer's card was clicked).
    public func selectColumn(_ column: Int) {
        guard columns.indices.contains(column) else { return }
        select(GridSelection.column(column, rowCount: rowCount), reveal: false)
        reveal(GridCell(row: topRow, column: column))
    }

    private func sort(by column: Int) {
        guard let slot, !slot.isSorting else { return }
        sortTask = Task { [weak self] in
            await slot.toggleSort(column: column)
            guard let self, self.slot === slot else { return }
            self.show(slot)
            TUI.shared.setNeedsDisplay()
        }
        TUI.shared.setNeedsDisplay()
    }

    // MARK: keys

    public func key(_ event: KeyEvent) -> Bool {
        guard rowCount > 0, !columns.isEmpty else {
            if event.is(.escape) { onEscape?(); return true }
            return false
        }
        let extending = event.modifiers.contains(.shift)
        let toEdge = event.modifiers.contains(.ctrl) || event.modifiers.contains(.command) || event.modifiers.contains(.alt)
        let current = selection ?? GridSelection(anchor: GridCell(row: topRow, column: firstColumn))
        let page = max(1, bodyRect.height - 1)
        func move(_ rows: Int, _ columns: Int) {
            select(current.moved(rows: rows, columns: columns, extending: extending, rowCount: rowCount, columnCount: self.columns.count))
        }
        switch event.code {
        case .up: move(toEdge ? -rowCount : -1, 0)
        case .down: move(toEdge ? rowCount : 1, 0)
        case .left: move(0, toEdge ? -columns.count : -1)
        case .right: move(0, toEdge ? columns.count : 1)
        case .pageUp: move(-page, 0)
        case .pageDown: move(page, 0)
        case .home: move(event.modifiers.contains(.ctrl) ? -rowCount : 0, -columns.count)
        case .end: move(event.modifiers.contains(.ctrl) ? rowCount : 0, columns.count)
        case .enter, .character(" "):
            guard event.modifiers.isEmpty, let handle else { return false }
            if selection == nil { select(current) }
            onInspect?(handle, current.focus.row, current.focus.column)
        case .escape:
            if selection != nil, !(selection?.isSingleCell ?? true) { select(GridSelection(anchor: current.focus)) } else { onEscape?() }
        case .character("s") where event.modifiers.isEmpty:
            sort(by: current.focus.column)
        default: return false
        }
        return true
    }

    public func selectAll() {
        select(GridSelection.all(rowCount: rowCount, columnCount: columns.count), reveal: false)
    }

    // MARK: copying

    public var canCopy: Bool { selection != nil && handle != nil }

    public func copy(as format: ExportFormat = .tsv, includeHeader: Bool = false) {
        guard let selection, let handle else { return }
        guard selection.cellCount <= ResultExport.cellLimit else {
            onNote?("\(Words.count(selection.cellCount)) cells are too many to copy at once. Write the result to a file with COPY (…) TO 'file.csv'.")
            return
        }
        let columns = Array(handle.columns[selection.columns])
        Task { [weak self] in
            do {
                let rows = try await ResultExport.cells(of: selection, in: handle)
                let text: String
                if format == .tsv, selection.isSingleCell {
                    // One cell: its whole value, not what fits a page.
                    text = (try await ResultExport.wholeText(row: selection.focus.row, column: selection.focus.column, of: handle)) ?? ""
                } else {
                    text = ResultExport.text(format, columns: columns, rows: rows, includeHeader: includeHeader)
                }
                TUI.shared.copy(text)
                self?.onNote?(selection.isSingleCell ? "Copied the cell" : "Copied \(Words.rows(selection.rows.count)) of \(Words.columns(selection.columns.count))")
            } catch {
                self?.onNote?("Could not copy: \(error.localizedDescription)")
            }
            TUI.shared.setNeedsDisplay()
        }
    }

    /// What a right click offers.
    public var menuItems: [MenuItem] {
        let enabled = canCopy
        return [
            MenuItem("Copy", shortcut: "Ctrl+C", isEnabled: enabled) { [weak self] in self?.copy() },
            MenuItem("Copy with Column Names", isEnabled: enabled) { [weak self] in self?.copy(as: .tsv, includeHeader: true) },
            MenuItem("Copy as CSV", isEnabled: enabled) { [weak self] in self?.copy(as: .csv, includeHeader: true) },
            MenuItem("Copy as Markdown", isEnabled: enabled) { [weak self] in self?.copy(as: .markdown, includeHeader: true) },
            MenuItem("Copy as SQL INSERT", isEnabled: enabled) { [weak self] in self?.copy(as: .sqlInsert, includeHeader: true) },
            .separator,
            MenuItem("Show Value", shortcut: "Space", isEnabled: selection != nil) { [weak self] in
                guard let self, let handle = self.handle, let focus = self.selection?.focus else { return }
                self.onInspect?(handle, focus.row, focus.column)
            },
            MenuItem("Select All", shortcut: "Ctrl+A", isEnabled: rowCount > 0) { [weak self] in self?.selectAll() },
        ]
    }

    private func showMenu(at point: Point) {
        TUI.shared.present(MenuModal(items: menuItems, at: point))
    }
}

/// The whole value of one cell, laid out when it is nested: Space on a cell.
@MainActor
public final class CellInspector: Modal {
    private let title: String
    private var lines: [String] = ["Reading the value…"]
    private var text = ""
    private var scroll = 0
    private var height = 10

    public init(handle: ResultHandle, row: Int, column: Int) {
        let info = handle.columns[column]
        title = "\(info.name) · \(info.typeName) · row \(Words.count(row + 1))"
        super.init()
        Task { [weak self] in
            let value: String?
            do { value = try await ResultExport.wholeText(row: row, column: column, of: handle) } catch { value = "The value could not be read: \(error.localizedDescription)" }
            guard let self else { return }
            self.text = value ?? "NULL"
            self.lines = []
            TUI.shared.setNeedsDisplay()
        }
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 100)
        if lines.isEmpty {
            let shown = ValueLayout.pretty(text) ?? text
            lines = TextWidth.wrapped(shown.replacingOccurrences(of: "\t", with: "    "), to: width - 4)
        }
        let inner = Panel.draw(canvas, in: bounds, width: width, height: min(bounds.height - 2, max(7, lines.count + 4)), title: title, theme: theme)
        height = inner.height - 2
        scroll = max(0, min(scroll, max(0, lines.count - height)))
        for row in 0..<height {
            guard scroll + row < lines.count else { break }
            canvas.put(lines[scroll + row], x: inner.x, y: inner.y + row, style: Style(fg: theme.codeText, bg: theme.raised))
        }
        let more = lines.count > height ? "↑↓ scroll · " : ""
        canvas.put(more + "\(Words.count(text.count)) characters", x: inner.x, y: inner.maxY - 1, style: Style(fg: theme.tertiary, bg: theme.raised))
        Panel.buttons(canvas, ["Copy", "Close"], selected: nil, defaultIndex: 1, right: inner.maxX, y: inner.maxY - 1, theme: theme) { [weak self] index in
            guard let self else { return }
            if index == 0 { TUI.shared.copy(self.text) }
            self.dismiss()
        }
        canvas.hit(inner) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.scroll += dy * 3
            return true
        }
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .escape, .enter, .character(" "): dismiss()
        case .up: scroll -= 1
        case .down: scroll += 1
        case .pageUp: scroll -= height
        case .pageDown: scroll += height
        case .home: scroll = 0
        case .end: scroll = lines.count
        case .character("c"):
            TUI.shared.copy(text)
            dismiss()
        default: break
        }
        return true
    }
}
