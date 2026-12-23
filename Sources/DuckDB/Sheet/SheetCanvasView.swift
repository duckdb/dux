// The grid of the sheet: letters and names of the columns, numbers of the rows, the cells, the
// selection with its fill handle, and the outlines of what a formula refers to. It is drawn by
// hand, one view for everything on screen: it lies in the scrolled document over what is
// visible and is moved along, so that a table of a hundred million rows costs what a small one does.
import AppKit
import DuckDBEngine
import Workbench

/// The document behind the grid: as large as the whole sheet, and empty.
final class SheetDocumentView: NSView {
    override var isFlipped: Bool { true }
    override class var isCompatibleWithResponsiveScrolling: Bool { false }
}

@MainActor
protocol SheetCanvasDelegate: AnyObject {
    func canvas(_ canvas: SheetCanvasView, beginEditing cell: GridCell, with text: String?)
    /// A click on a cell while a formula is typed: true when it was taken as a reference.
    func canvas(_ canvas: SheetCanvasView, pointAt selection: GridSelection) -> Bool
    /// The typing in a cell ends; false when it cannot (the formula has a mistake).
    func canvasEndEditing(_ canvas: SheetCanvasView) -> Bool
    func canvasSelectionDidChange(_ canvas: SheetCanvasView)
    func canvas(_ canvas: SheetCanvasView, sortBy column: Int)
    func canvas(_ canvas: SheetCanvasView, addColumnAt rect: NSRect)
    func canvas(_ canvas: SheetCanvasView, renameColumn column: Int)
    func canvas(_ canvas: SheetCanvasView, fillFrom: GridSelection, to: GridSelection)
    func canvas(_ canvas: SheetCanvasView, perform command: SheetCommand)
    func canvas(_ canvas: SheetCanvasView, menuFor target: SheetCanvasView.Hit) -> NSMenu?
}

/// "Undo" and "Redo" as the Edit menu sends them to whatever has the keyboard. AppKit's text views answer to both
/// without declaring them, so the menu and the sheet share this name for the two.
@objc protocol UndoActions {
    func undo(_ sender: Any?)
    func redo(_ sender: Any?)
}

enum SheetCommand { case clear, copy, cut, paste, fillDown, fillRight, undo, redo, selectAll, addRow }

final class SheetCanvasView: NSView, UndoActions {
    static let rowHeight: CGFloat = 22
    static let headerHeight: CGFloat = 40
    static let lettersHeight: CGFloat = 16
    static let newColumnWidth: CGFloat = 96
    static let widths: ClosedRange<CGFloat> = 48...900

    enum Hit: Equatable {
        case cell(GridCell)
        case column(Int)
        case columnEdge(Int)
        case newColumn
        case row(Int)
        case corner
        case fillHandle
        case nothing
    }

    struct Outline { var rect: (columns: ClosedRange<Int>, rows: ClosedRange<Int>?); var color: NSColor }

    let model: SheetModel
    weak var delegate: SheetCanvasDelegate?
    weak var scrollView: NSScrollView?

    /// Rows of the view; the one after the last is where a new row is typed, the column after the last a new column.
    private(set) var selection = GridSelection(anchor: GridCell(row: 0, column: 0))
    var outlines: [Outline] = [] { didSet { needsDisplay = true } }
    /// What was typed and is not written yet.
    var pending: [GridCell: String] = [:] { didSet { needsDisplay = true } }
    var isEditing = false { didSet { needsDisplay = true } }

    private(set) var widthOfColumns: [CGFloat] = []
    private var edges: [CGFloat] = [0]
    private var fillTarget: GridSelection?

    init(model: SheetModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(true)
        setAccessibilityRole(.table)
    }
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { true }
    override func becomeFirstResponder() -> Bool { needsDisplay = true; return true }
    override func resignFirstResponder() -> Bool { needsDisplay = true; return true }

    // MARK: geometry

    private var offset: NSPoint { frame.origin }
    var gutterWidth: CGFloat { GridGutter.width(rowCount: model.rowCount + 1) }
    private var columnCount: Int { model.columns.count }

    /// The size of the whole sheet with its headers.
    var sheetSize: NSSize {
        NSSize(width: gutterWidth + (edges.last ?? 0) + (model.isEditable ? Self.newColumnWidth : 0) + 24,
               height: Self.headerHeight + CGFloat(model.rowCount + (model.isEditable ? 1 : 0)) * Self.rowHeight + 20)
    }

    /// The last row and column that can be selected.
    private var lastRow: Int { max(0, model.rowCount - (model.isEditable ? 0 : 1)) }
    private var lastColumn: Int { max(0, columnCount - (model.isEditable ? 0 : 1)) }

    func setWidths(_ widths: [CGFloat]) {
        widthOfColumns = widths
        edges = widths.reduce(into: [0]) { $0.append($0.last! + $1) }
        needsDisplay = true
    }

    private func x(ofColumn column: Int) -> CGFloat {
        gutterWidth - offset.x + (column < edges.count ? edges[column] : (edges.last ?? 0) + CGFloat(column - edges.count + 1) * Self.newColumnWidth)
    }
    private func y(ofRow row: Int) -> CGFloat { Self.headerHeight - offset.y + CGFloat(row) * Self.rowHeight }

    func rect(ofRow row: Int, column: Int) -> NSRect {
        NSRect(x: x(ofColumn: column), y: y(ofRow: row), width: column < widthOfColumns.count ? widthOfColumns[column] : Self.newColumnWidth, height: Self.rowHeight)
    }
    private func rect(of selection: GridSelection) -> NSRect {
        rect(ofRow: selection.rows.lowerBound, column: selection.columns.lowerBound).union(rect(ofRow: selection.rows.upperBound, column: selection.columns.upperBound))
    }

    /// The rows on screen, with the one for a new row.
    var visibleRows: Range<Int> {
        let first = max(0, Int(offset.y / Self.rowHeight)), count = Int((bounds.height - Self.headerHeight) / Self.rowHeight) + 2
        let end = model.rowCount + (model.isEditable ? 1 : 0)
        return min(first, end)..<min(first + max(0, count), end)
    }
    private var visibleColumns: Range<Int> {
        let left = offset.x, right = offset.x + bounds.width - gutterWidth
        guard columnCount > 0, !widthOfColumns.isEmpty else { return 0..<0 }
        var low = 0, high = widthOfColumns.count
        while low < high { let middle = (low + high) / 2; if edges[middle + 1] <= left { low = middle + 1 } else { high = middle } }
        var end = low
        while end < widthOfColumns.count, edges[end] < right { end += 1 }
        return low..<end
    }

    private func column(at x: CGFloat) -> Int {
        let inside = x - gutterWidth + offset.x
        if inside <= 0 { return 0 }
        var low = 0, high = widthOfColumns.count
        while low < high { let middle = (low + high) / 2; if edges[middle + 1] <= inside { low = middle + 1 } else { high = middle } }
        return min(low, lastColumn)
    }
    private func row(at y: CGFloat) -> Int { min(max(0, Int(floor((y - Self.headerHeight + offset.y) / Self.rowHeight))), lastRow) }

    func hit(_ point: NSPoint) -> Hit {
        guard columnCount > 0 else { return .nothing }
        let right = x(ofColumn: columnCount) + (model.isEditable ? Self.newColumnWidth : 0), bottom = y(ofRow: lastRow + 1)
        if point.y < Self.headerHeight {
            if point.x < gutterWidth { return .corner }
            for column in visibleColumns where abs(point.x - x(ofColumn: column + 1)) <= 4 { return .columnEdge(column) }
            if point.x >= right { return .nothing }
            return point.x >= x(ofColumn: columnCount) ? .newColumn : .column(column(at: point.x))
        }
        if point.y >= bottom { return .nothing }
        if point.x < gutterWidth { return .row(row(at: point.y)) }
        if model.isEditable, !isEditing, handleRect.insetBy(dx: -3, dy: -3).contains(point) { return .fillHandle }
        return point.x >= right ? .nothing : .cell(GridCell(row: row(at: point.y), column: column(at: point.x)))
    }

    private var handleRect: NSRect {
        guard selection.rows.upperBound < model.rowCount, selection.columns.upperBound < columnCount else { return .zero }
        let rect = rect(of: selection)
        return NSRect(x: rect.maxX - 4, y: rect.maxY - 4, width: 7, height: 7)
    }

    // MARK: selecting

    func select(_ new: GridSelection, reveal: Bool = true) {
        let clamped = new.clamped(rowCount: lastRow + 1, columnCount: lastColumn + 1) ?? new
        let changed = clamped != selection
        selection = clamped
        if reveal { self.reveal(clamped.focus) }
        needsDisplay = true
        if changed { delegate?.canvasSelectionDidChange(self); NSAccessibility.post(element: self, notification: .selectedCellsChanged) }
    }

    /// Scrolls so that a cell is on screen, clear of the headers.
    func reveal(_ cell: GridCell) {
        guard let scrollView, columnCount > 0 else { return }
        let clip = scrollView.contentView
        var origin = clip.bounds.origin
        let top = CGFloat(cell.row) * Self.rowHeight, viewHeight = clip.bounds.height - Self.headerHeight
        if top < origin.y { origin.y = top } else if top + Self.rowHeight > origin.y + viewHeight { origin.y = top + Self.rowHeight - viewHeight }
        let left = cell.column < edges.count ? edges[cell.column] : edges.last ?? 0
        let width = cell.column < widthOfColumns.count ? widthOfColumns[cell.column] : Self.newColumnWidth, viewWidth = clip.bounds.width - gutterWidth
        if left < origin.x || width > viewWidth { origin.x = left } else if left + width > origin.x + viewWidth { origin.x = left + width - viewWidth }
        guard origin != clip.bounds.origin else { return }
        clip.scroll(to: origin)
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: drawing

    static let cellFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .medium)
    private static let smallFont = NSFont.systemFont(ofSize: 10)
    private static let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular)

    private func draw(_ text: String, in rect: NSRect, font: NSFont, color: NSColor, alignment: NSTextAlignment = .left) {
        guard rect.width > 2 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        style.alignment = alignment
        let height = ceil(font.ascender - font.descender + font.leading)
        (text as NSString).draw(with: NSRect(x: rect.minX, y: rect.minY + floor((rect.height - height) / 2), width: rect.width, height: height),
                                options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        guard columnCount > 0 else { return }
        let rows = visibleRows, columns = visibleColumns, gutter = gutterWidth
        let accent = NSColor.controlAccentColor, line = NSColor.separatorColor
        let isActive = window?.isKeyWindow == true && (window?.firstResponder === self || isEditing)
        let cells = NSRect(x: gutter, y: Self.headerHeight, width: bounds.width - gutter, height: bounds.height - Self.headerHeight)

        NSGraphicsContext.saveGraphicsState()
        cells.clip()
        // Beside and below the table.
        let right = x(ofColumn: columnCount), bottom = y(ofRow: model.rowCount)
        NSColor.windowBackgroundColor.setFill()
        NSRect(x: right, y: cells.minY, width: max(0, cells.maxX - right), height: cells.height).fill()
        NSRect(x: cells.minX, y: bottom, width: cells.width, height: max(0, cells.maxY - bottom)).fill()

        for row in rows {
            let y = y(ofRow: row)
            for column in columns where row < model.rowCount || pending[GridCell(row: row, column: column)] != nil { drawCell(row, column) }
            line.setFill()
            NSRect(x: gutter, y: y + Self.rowHeight - 1, width: min(right, cells.maxX) - gutter, height: 1).fill(using: .sourceOver)
            if model.isEditable, let text = pending[GridCell(row: row, column: columnCount)] { draw(text, in: rect(ofRow: row, column: columnCount).insetBy(dx: 6, dy: 0), font: Self.cellFont, color: .secondaryLabelColor) }
        }
        line.setFill()
        for column in columns { NSRect(x: x(ofColumn: column + 1) - 1, y: cells.minY, width: 1, height: y(ofRow: rows.upperBound) - cells.minY).fill(using: .sourceOver) }

        // What the formula being typed refers to.
        for outline in outlines {
            let last = outline.rect.rows ?? 0...max(0, model.rowCount - 1)
            guard outline.rect.columns.upperBound <= columnCount else { continue }
            let area = rect(ofRow: last.lowerBound, column: outline.rect.columns.lowerBound).union(rect(ofRow: last.upperBound, column: outline.rect.columns.upperBound))
                .intersection(cells.insetBy(dx: -4, dy: -4))
            guard !area.isEmpty else { continue }
            outline.color.withAlphaComponent(0.10).setFill()
            area.fill(using: .sourceOver)
            outline.color.setStroke()
            NSBezierPath(rect: area.insetBy(dx: 1, dy: 1)).stroke()
        }

        // The selection.
        let area = rect(of: selection).intersection(cells.insetBy(dx: -6, dy: -6))
        let mark = isActive ? accent : NSColor.tertiaryLabelColor
        if !area.isEmpty {
            if !selection.isSingleCell {
                mark.withAlphaComponent(0.13).setFill()
                area.fill(using: .sourceOver)
            }
            mark.setStroke()
            let border = NSBezierPath(rect: area.insetBy(dx: 0.5, dy: 0.5).offsetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = selection.isSingleCell ? 2 : 1.5
            border.stroke()
        }
        if !selection.isSingleCell {
            let anchor = NSBezierPath(rect: rect(ofRow: selection.anchor.row, column: selection.anchor.column).insetBy(dx: 1, dy: 1))
            anchor.lineWidth = 1
            anchor.stroke()
        }
        if let fillTarget {
            let path = NSBezierPath(rect: rect(of: fillTarget).insetBy(dx: 0.5, dy: 0.5))
            path.setLineDash([4, 3], count: 2, phase: 0)
            path.lineWidth = 1.5
            path.stroke()
        }
        if model.isEditable, !isEditing, handleRect != .zero {
            NSColor.textBackgroundColor.setFill()
            handleRect.insetBy(dx: -1, dy: -1).fill()
            mark.setFill()
            handleRect.fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        drawHeaders(rows, columns, mark)
    }

    private func drawCell(_ row: Int, _ column: Int) {
        let rect = rect(ofRow: row, column: column), info = model.columns[column]
        let inner = rect.insetBy(dx: 6, dy: 0)
        let alignment: NSTextAlignment = info.typeClass == .number ? .right : .left
        if let text = pending[GridCell(row: row, column: column)] {
            draw(CellText.oneLine(text), in: inner, font: Self.cellFont, color: .secondaryLabelColor, alignment: alignment)
            return
        }
        switch model.cell(row: row, column: column) {
        case .loading:
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: NSRect(x: inner.minX, y: rect.midY - 3, width: min(40, inner.width), height: 6), xRadius: 3, yRadius: 3).fill()
        case .empty: break
        // (A text of no characters is not an empty cell.)
        case .text("", _): draw("\"\"", in: inner, font: Self.cellFont, color: .quaternaryLabelColor)
        case .text(let text, let isCut): draw(CellText.oneLine(text, truncated: isCut), in: inner, font: Self.cellFont, color: info.isGenerated ? .secondaryLabelColor : .labelColor, alignment: alignment)
        }
        guard !model.book.isEmpty, let own = model.sheetRow(row), model.book.region(row: own, column: column) != nil else { return }
        // The corner of a cell that is calculated; red when it could not be.
        let corner = NSBezierPath()
        corner.move(to: NSPoint(x: rect.minX, y: rect.minY))
        corner.line(to: NSPoint(x: rect.minX + 6, y: rect.minY))
        corner.line(to: NSPoint(x: rect.minX, y: rect.minY + 6))
        corner.close()
        let isFailed = model.formulaError(row: row, column: column) != nil
        (!isFailed ? NSColor.controlAccentColor.withAlphaComponent(0.7) : NSColor.systemRed).setFill()
        corner.fill()
        if isFailed { draw("⚠︎", in: inner, font: Self.cellFont, color: WorkbenchTheme.errorText, alignment: .center) }
    }

    private func drawHeaders(_ rows: Range<Int>, _ columns: Range<Int>, _ mark: NSColor) {
        let gutter = gutterWidth, back = NSColor.windowBackgroundColor, line = NSColor.separatorColor
        back.setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight).fill()
        NSRect(x: 0, y: 0, width: gutter, height: bounds.height).fill()

        NSGraphicsContext.saveGraphicsState()
        NSRect(x: 0, y: Self.headerHeight, width: gutter, height: bounds.height).clip()
        for row in rows {
            let rect = NSRect(x: 0, y: y(ofRow: row), width: gutter, height: Self.rowHeight), isSelected = selection.rows.contains(row)
            if isSelected { mark.withAlphaComponent(0.18).setFill(); rect.fill(using: .sourceOver) }
            let text = row == model.rowCount ? "+" : model.sheetRow(row).map { Words.count($0 + 1) } ?? ""
            draw(text, in: rect.insetBy(dx: 8, dy: 0), font: Self.gutterFont, color: isSelected ? .labelColor : .secondaryLabelColor, alignment: row == model.rowCount ? .center : .right)
            line.setFill()
            NSRect(x: 0, y: rect.maxY - 1, width: gutter, height: 1).fill(using: .sourceOver)
        }
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        NSRect(x: gutter, y: 0, width: bounds.width - gutter, height: Self.headerHeight).clip()
        for column in columns {
            let rect = NSRect(x: x(ofColumn: column), y: 0, width: widthOfColumns[column], height: Self.headerHeight), isSelected = selection.columns.contains(column)
            if isSelected { mark.withAlphaComponent(0.18).setFill(); rect.fill(using: .sourceOver) }
            draw(SheetAddress.letters(column), in: NSRect(x: rect.minX, y: 1, width: rect.width, height: Self.lettersHeight), font: Self.smallFont, color: isSelected ? .labelColor : .secondaryLabelColor, alignment: .center)
            let info = model.columns[column]
            var name = NSRect(x: rect.minX + 6, y: Self.lettersHeight, width: rect.width - 12, height: Self.headerHeight - Self.lettersHeight - 3)
            if let sort = model.sort, sort.column == column {
                draw(sort.ascending ? "▲" : "▼", in: NSRect(x: name.maxX - 10, y: name.minY, width: 12, height: name.height), font: NSFont.systemFont(ofSize: 8), color: .controlAccentColor)
                name.size.width -= 14
            }
            let taken = ceil((info.name as NSString).size(withAttributes: [.font: Self.nameFont]).width)
            draw(info.name, in: name, font: Self.nameFont, color: .labelColor)
            let left = name.width - taken - 6
            if left > 24 { draw(info.typeName, in: NSRect(x: name.minX + taken + 6, y: name.minY + 1, width: left, height: name.height), font: Self.smallFont, color: .tertiaryLabelColor) }
            line.setFill()
            NSRect(x: rect.maxX - 1, y: 0, width: 1, height: Self.headerHeight).fill(using: .sourceOver)
        }
        if model.isEditable {
            let rect = NSRect(x: x(ofColumn: columnCount), y: 0, width: Self.newColumnWidth, height: Self.headerHeight)
            if rect.minX < bounds.width { draw("+ Column", in: rect, font: NSFont.systemFont(ofSize: 11), color: .secondaryLabelColor, alignment: .center) }
        }
        NSGraphicsContext.restoreGraphicsState()

        back.setFill()
        NSRect(x: 0, y: 0, width: gutter, height: Self.headerHeight).fill()
        line.setFill()
        NSRect(x: 0, y: Self.headerHeight - 1, width: bounds.width, height: 1).fill(using: .sourceOver)
        NSRect(x: gutter - 1, y: 0, width: 1, height: bounds.height).fill(using: .sourceOver)
    }

    // MARK: the pointer

    private enum Drag { case cells, rows(Int), columns(Int), width(Int, start: CGFloat, from: CGFloat), fill(GridSelection), pointing(GridCell) }
    private var drag: Drag?
    private var dragTimer: Timer?
    private var dragPoint = NSPoint.zero

    override func resetCursorRects() {
        addCursorRect(NSRect(x: gutterWidth, y: Self.headerHeight, width: bounds.width, height: bounds.height), cursor: .arrow)
        for column in visibleColumns { addCursorRect(NSRect(x: x(ofColumn: column + 1) - 4, y: 0, width: 8, height: Self.headerHeight), cursor: .resizeLeftRight) }
        if model.isEditable, handleRect != .zero { addCursorRect(handleRect.insetBy(dx: -3, dy: -3), cursor: .crosshair) }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { false }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil), hit = hit(point)
        let extends = event.modifierFlags.contains(.shift)
        if isEditing {
            // While a formula is typed a click names a cell.
            if case .cell(let cell) = hit, cell.row < model.rowCount, cell.column < columnCount, delegate?.canvas(self, pointAt: GridSelection(anchor: cell)) == true { drag = .pointing(cell); return }
            if case .column(let column) = hit, let whole = GridSelection.column(column, rowCount: model.rowCount), delegate?.canvas(self, pointAt: whole) == true { return }
            guard delegate?.canvasEndEditing(self) != false else { return }
        }
        window?.makeFirstResponder(self)
        switch hit {
        case .cell(let cell):
            select(extends ? GridSelection(anchor: selection.anchor, focus: cell) : GridSelection(anchor: cell), reveal: false)
            if event.clickCount == 2, !extends { delegate?.canvas(self, beginEditing: cell, with: nil); return }
            drag = .cells
        // The "+" under the last row's number.
        case .row(let row) where row >= model.rowCount && !extends: delegate?.canvas(self, perform: .addRow)
        case .row(let row):
            let from = extends ? selection.anchor.row : row
            if let rows = GridSelection.rows(row...row, columnCount: columnCount) { select(GridSelection(anchor: GridCell(row: from, column: 0), focus: rows.focus), reveal: false) }
            drag = .rows(from)
        case .column(let column):
            if event.clickCount == 2 { delegate?.canvas(self, renameColumn: column); return }
            let from = extends ? selection.anchor.column : column
            select(GridSelection(anchor: GridCell(row: 0, column: from), focus: GridCell(row: max(0, model.rowCount - 1), column: column)), reveal: false)
            drag = .columns(from)
        case .columnEdge(let column):
            if event.clickCount == 2 { fit(column); return }
            drag = .width(column, start: widthOfColumns[column], from: point.x)
        case .corner: delegate?.canvas(self, perform: .selectAll)
        case .newColumn: delegate?.canvas(self, addColumnAt: NSRect(x: x(ofColumn: columnCount), y: 0, width: Self.newColumnWidth, height: Self.headerHeight))
        case .fillHandle:
            if event.clickCount == 2 {
                // To the end of the table.
                if selection.rows.upperBound < model.rowCount - 1 {
                    delegate?.canvas(self, fillFrom: selection, to: GridSelection(anchor: GridCell(row: selection.rows.lowerBound, column: selection.columns.lowerBound), focus: GridCell(row: model.rowCount - 1, column: selection.columns.upperBound)))
                }
                return
            }
            drag = .fill(selection)
        case .nothing: break
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard drag != nil else { return }
        dragPoint = convert(event.locationInWindow, from: nil)
        follow()
        // At the edge the sheet scrolls on for as long as the button is held.
        let inside = NSRect(x: gutterWidth, y: Self.headerHeight, width: bounds.width - gutterWidth, height: bounds.height - Self.headerHeight).contains(dragPoint)
        if inside { dragTimer?.invalidate(); dragTimer = nil } else if dragTimer == nil {
            dragTimer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.follow() } }
        }
    }

    private func follow() {
        guard let drag else { return }
        func near(_ point: NSPoint) -> GridCell {
            var cell = GridCell(row: row(at: point.y), column: column(at: point.x))
            if point.y < Self.headerHeight { cell.row = max(0, visibleRows.lowerBound - 1) }
            if point.x < gutterWidth { cell.column = max(0, visibleColumns.lowerBound - 1) }
            return cell
        }
        let cell = near(dragPoint)
        switch drag {
        case .cells: select(GridSelection(anchor: selection.anchor, focus: cell))
        case .rows(let from): if columnCount > 0 { select(GridSelection(anchor: GridCell(row: from, column: 0), focus: GridCell(row: cell.row, column: columnCount - 1)), reveal: false); reveal(GridCell(row: cell.row, column: visibleColumns.lowerBound)) }
        case .columns(let from): select(GridSelection(anchor: GridCell(row: 0, column: from), focus: GridCell(row: max(0, model.rowCount - 1), column: min(cell.column, columnCount - 1))), reveal: false)
        case .width(let column, let start, let from):
            var widths = widthOfColumns
            widths[column] = min(max(start + dragPoint.x - from, Self.widths.lowerBound), Self.widths.upperBound)
            setWidths(widths)
            (scrollView?.documentView as? SheetDocumentView)?.setFrameSize(sheetSize)
        case .fill(let from):
            // Along the direction in which the pointer has gone further.
            let inside = GridCell(row: min(cell.row, model.rowCount - 1), column: min(cell.column, columnCount - 1))
            let down = max(inside.row - from.rows.upperBound, from.rows.lowerBound - inside.row), across = inside.column - from.columns.upperBound
            if down <= 0, across <= 0 { fillTarget = nil } else if down >= across {
                fillTarget = GridSelection(anchor: GridCell(row: min(from.rows.lowerBound, inside.row), column: from.columns.lowerBound), focus: GridCell(row: max(from.rows.upperBound, inside.row), column: from.columns.upperBound))
            } else { fillTarget = GridSelection(anchor: GridCell(row: from.rows.lowerBound, column: from.columns.lowerBound), focus: GridCell(row: from.rows.upperBound, column: inside.column)) }
            reveal(inside)
            needsDisplay = true
        case .pointing(let from):
            guard cell.row < model.rowCount, cell.column < columnCount else { return }
            _ = delegate?.canvas(self, pointAt: GridSelection(anchor: from, focus: cell))
            reveal(cell)
        }
    }

    override func mouseUp(with event: NSEvent) {
        dragTimer?.invalidate()
        dragTimer = nil
        if case .fill(let from) = drag, let target = fillTarget { delegate?.canvas(self, fillFrom: from, to: target) }
        if case .width = drag { window?.invalidateCursorRects(for: self) }
        fillTarget = nil
        drag = nil
        needsDisplay = true
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard !isEditing || delegate?.canvasEndEditing(self) != false else { return nil }
        let hit = hit(convert(event.locationInWindow, from: nil))
        window?.makeFirstResponder(self)
        switch hit {
        case .cell(let cell) where !selection.contains(row: cell.row, column: cell.column): select(GridSelection(anchor: cell), reveal: false)
        case .row(let row) where !(selection.rows.contains(row) && selection.columns.count == columnCount): if let rows = GridSelection.rows(row...row, columnCount: columnCount) { select(rows, reveal: false) }
        case .column(let column) where !(selection.columns.contains(column) && selection.rows.count >= model.rowCount): if let whole = GridSelection.column(column, rowCount: model.rowCount) { select(whole, reveal: false) }
        default: break
        }
        return delegate?.canvas(self, menuFor: hit)
    }

    /// As wide as what is on screen of the column needs.
    func fit(_ column: Int) {
        var widths = widthOfColumns
        widths[column] = Self.width(of: column, in: model, rows: visibleRows)
        setWidths(widths)
        (scrollView?.documentView as? SheetDocumentView)?.setFrameSize(sheetSize)
    }

    static func width(of column: Int, in model: SheetModel, rows: Range<Int>) -> CGFloat {
        let info = model.columns[column]
        let name = ceil((info.name as NSString).size(withAttributes: [.font: nameFont]).width), type = ceil((info.typeName as NSString).size(withAttributes: [.font: smallFont]).width)
        var width = name + min(type, 60) + 26
        for row in rows where row < model.rowCount {
            guard case .text(let text, _) = model.cell(row: row, column: column) else { continue }
            width = max(width, ceil((CellText.oneLine(text, limit: 60) as NSString).size(withAttributes: [.font: cellFont]).width) + 16)
        }
        return min(max(width, 64), 320)
    }

    // MARK: keys

    override func keyDown(with event: NSEvent) {
        guard columnCount > 0 else { return super.keyDown(with: event) }
        let shift = event.modifierFlags.contains(.shift), command = event.modifierFlags.contains(.command), option = event.modifierFlags.contains(.option)
        func move(_ rows: Int, _ columns: Int) {
            select(selection.moved(rows: rows, columns: columns, extending: shift, rowCount: lastRow + 1, columnCount: lastColumn + 1))
        }
        let end = max(0, model.rowCount - 1), page = max(1, Int((bounds.height - Self.headerHeight) / Self.rowHeight) - 1)
        switch event.specialKey {
        case .upArrow?: move(command ? -model.rowCount - 1 : -1, 0)
        case .downArrow?: command ? move(end - selection.focus.row, 0) : move(1, 0)
        case .leftArrow?: move(0, command ? -columnCount - 1 : -1)
        case .rightArrow?: command ? move(0, columnCount - 1 - selection.focus.column) : move(0, 1)
        case .pageUp?: move(-page, 0)
        case .pageDown?: move(page, 0)
        case .home?: move(-model.rowCount - 1, 0)
        case .end?: move(end - selection.focus.row, 0)
        case .tab?, .backTab?: selection = GridSelection(anchor: selection.anchor); shift || event.specialKey == .backTab ? select(selection.moved(rows: 0, columns: -1, extending: false, rowCount: lastRow + 1, columnCount: lastColumn + 1)) : move(0, 1)
        case .carriageReturn?, .enter?, .newline?:
            selection = GridSelection(anchor: selection.anchor)
            select(selection.moved(rows: shift ? -1 : 1, columns: 0, extending: false, rowCount: lastRow + 1, columnCount: lastColumn + 1))
        case .delete?, .deleteForward?, .backspace?: delegate?.canvas(self, perform: .clear)
        case .f2?: delegate?.canvas(self, beginEditing: selection.anchor, with: nil)
        default:
            // Typing begins a new value. (Composed characters, an accent or Japanese, are typed into the editor from the start.)
            guard !command, !event.modifierFlags.contains(.control), let characters = event.characters, let first = characters.unicodeScalars.first, first.value >= 32, first.value != 127, !(0xF700...0xF8FF).contains(first.value) else {
                if option, event.characters?.isEmpty == true { delegate?.canvas(self, beginEditing: selection.anchor, with: ""); return }
                return super.keyDown(with: event)
            }
            delegate?.canvas(self, beginEditing: selection.anchor, with: characters)
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .option, .control]) == .command, let key = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        switch key {
        case "d": delegate?.canvas(self, perform: .fillDown)
        case "r": delegate?.canvas(self, perform: .fillRight)
        case "z": delegate?.canvas(self, perform: event.modifierFlags.contains(.shift) ? .redo : .undo)
        default: return super.performKeyEquivalent(with: event)
        }
        return true
    }

    // (The Edit menu's commands come here through the responder chain.)
    @objc func copy(_ sender: Any?) { delegate?.canvas(self, perform: .copy) }
    @objc func cut(_ sender: Any?) { delegate?.canvas(self, perform: .cut) }
    @objc func paste(_ sender: Any?) { delegate?.canvas(self, perform: .paste) }
    @objc func delete(_ sender: Any?) { delegate?.canvas(self, perform: .clear) }
    @objc override func selectAll(_ sender: Any?) { delegate?.canvas(self, perform: .selectAll) }
    @objc func undo(_ sender: Any?) { delegate?.canvas(self, perform: .undo) }
    @objc func redo(_ sender: Any?) { delegate?.canvas(self, perform: .redo) }

    // MARK: accessibility

    override func accessibilityLabel() -> String? { model.target.map { "Sheet of \($0.name)" } ?? "Sheet" }
    override func accessibilityValue() -> Any? {
        let cell = selection.focus
        guard cell.row < model.rowCount, cell.column < columnCount else { return "New" }
        var text = "empty"
        if case .text(let value, _) = model.cell(row: cell.row, column: cell.column) { text = value }
        return "\(SheetAddress.cell(row: model.sheetRow(cell.row) ?? cell.row, column: cell.column)), \(model.columns[cell.column].name): \(text)"
    }
}
