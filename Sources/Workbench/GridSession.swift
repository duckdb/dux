// One result as a grid shows it, without a view: the pages that are on screen, what is selected, what is
// folded out (nested values, maps of geometries), how wide the columns are, and each row described so
// that a view has only to draw it. The Mac's grid (`ResultGridViewController`) holds the same parts
// itself and draws them with AppKit; a grid on another toolkit (DUX for Windows) asks this for rows
// and tells it what the keyboard and the pointer did. The rules are the ones the Mac's grid has; the
// shared pieces (`GridSelection`, `InlineNestedGrid`, `GeometryCells`, `ResultPageCache`, `CellText`,
// `NestedFormatter`) are used as they are.
import DuckDBEngine
import Foundation
import Geometry

/// The measures a grid's columns are fitted with. Characters are counted, not measured: close
/// enough, and it takes microseconds for hundreds of columns.
public struct GridMetrics: Sendable, Equatable {
    /// The width of a character of a cell, on average, and of one of a column's name in the header.
    public var character = 7.2
    public var headerCharacter = 7.6
    /// What a cell has beside its text (the margins).
    public var padding = 18.0
    /// The room of the mark that folds a nested value out, and of that and the sketch before a geometry's label.
    public var nestedLead = 18.0
    public var geometryLead = 18.0 + GeometryCells.sketchWidth + 6
    /// A fitted column is between these; a header alone asks for a width between `headerRange`.
    public var minimum = 56.0
    public var limit = 340.0
    public var headerRange = 70.0...260.0
    /// What a hand can make of a column.
    public var handRange = 36.0...4000.0
    /// The limit of a column fitted by a double click on its divider.
    public var handFitLimit = 1200.0

    public init() {}
}

@MainActor public final class GridSession {
    /// The rows of the first page that the columns are fitted to, at most.
    public nonisolated static let fitRows = 200
    /// The visible rows that columns grow to while scrolling, at most.
    public nonisolated static let growRows = 120
    /// The selection's numbers are said for this many cells at most (and only when all are loaded).
    public nonisolated static let aggregateLimit = 20_000
    /// The most cells one map is given.
    public nonisolated static let mapCellLimit = 5_000

    public let base: ResultHandle
    public private(set) var handle: ResultHandle
    public private(set) var cache: ResultPageCache
    public let nested: InlineNestedGrid
    public let geometry: GeometryCells
    public let metrics: GridMetrics
    public var columns: [ResultColumn] { handle.columns }
    public var rowCount: Int { handle.rowCount }

    public private(set) var selection: GridSelection?
    /// The line of the focused cell's folded-out value that has the focus; `nil` for the cell itself.
    public private(set) var focusedChild: Int?
    /// The row on whose number the drag began (whole rows).
    private var gutterRow: Int?

    public private(set) var widths: [Double]
    private var userSized: Set<Int> = []
    public private(set) var widthsFitted = false

    /// Rows changed (as they lie in the handle), or with `nil` anything may have: draw again.
    public var onChange: ((Range<Int>?) -> Void)?
    /// The widths of columns changed.
    public var onWidths: (() -> Void)?
    /// A page could not be read.
    public var onFailure: ((String) -> Void)?
    /// Counts every change, so that a view knows whether what it has drawn is the latest.
    public private(set) var revision = 0

    public init(handle: ResultHandle, metrics: GridMetrics = GridMetrics()) {
        base = handle
        self.handle = handle
        self.metrics = metrics
        cache = ResultPageCache(handle: handle)
        nested = InlineNestedGrid(handle: handle)
        geometry = GeometryCells(handle: handle)
        widths = handle.columns.map { GridSession.headerWidth($0, metrics) }
        connect()
    }

    private func connect() {
        cache.onLoad = { [weak self] rows in self?.loaded(rows) }
        cache.onFailure = { [weak self] error in self?.onFailure?((error as? LocalizedError)?.errorDescription ?? String(describing: error)) }
        nested.rowID = { [weak self] row in self?.cache.rowID(row: row) }
        geometry.rowID = { [weak self] row in self?.cache.rowID(row: row) }
        nested.onChange = { [weak self] cell in
            guard let self else { return }
            if let cell { self.growToNested(cell) }
            self.changed(cell.map { $0.row..<($0.row + 1) })
        }
        geometry.onChange = { [weak self] rows in self?.changed(rows) }
    }

    private func changed(_ rows: Range<Int>?) {
        revision += 1
        onChange?(rows)
    }

    /// The same result in another order (sorted): what is folded out and the maps stay with their rows, the
    /// selection stays where it is on screen, cut to the result.
    public func show(_ handle: ResultHandle) {
        guard handle !== self.handle else { return }
        cache.cancel()
        self.handle = handle
        cache = ResultPageCache(handle: handle)
        nested.show(handle)
        geometry.show(handle)
        connect()
        selection = selection?.clamped(rowCount: handle.rowCount, columnCount: handle.columns.count)
        focusedChild = nil
        changed(nil)
    }

    // MARK: rows

    /// The rows a view shows: their pages are read (with a margin of half a page around them).
    public func want(rows: Range<Int>) {
        guard let wanted = RowRanges.wanted(visible: rows, rowCount: rowCount, margin: cache.pageSize / 2) else { return }
        cache.want(rows: wanted)
    }

    private func loaded(_ rows: Range<Int>) {
        geometry.examine(rowCount: rowCount) { [cache] row, column in cache.text(row: row, column: column) }
        if !widthsFitted, rows.lowerBound == 0 { fitWidthsToFirstRows() }
        changed(rows)
    }

    static func scalarKind(of column: ResultColumn) -> ScalarKind {
        if column.typeName.uppercased() == "JSON" { return .json }
        switch column.typeClass {
        case .number: return .number
        case .text: return .string
        case .boolean: return .boolean
        case .temporal: return .temporal
        case .binary: return .blob
        case .nested, .other: return .other
        }
    }

    private static func beginsContainer(_ text: String) -> Bool {
        text.utf8.first(where: { $0 > 32 }).map { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") } ?? false
    }

    /// Whether the cell has something to fold out in place.
    public func canExpand(_ cell: GridCell) -> Bool {
        guard columns.indices.contains(cell.column) else { return false }
        if geometry.isGeometry(column: cell.column) {
            guard case .some(.some) = cache.text(row: cell.row, column: cell.column) else { return false }
            return true
        }
        guard columns[cell.column].typeClass == .nested else { return false }
        if nested.isExpanded(cell) { return true }
        if let value = cache.nested(row: cell.row, column: cell.column) {
            // (The JSON of a VARIANT of which the page carries the beginning: an object or array has content.)
            if case .scalar(let text, .variant) = value, value.isCut(at: .page) { return GridSession.beginsContainer(text) }
            return NestedOutline.hasChildren(value)
        }
        guard case .some(.some(let text)) = cache.text(row: cell.row, column: cell.column), columns[cell.column].typeName == "JSON" else { return false }
        if cache.isCut(row: cell.row, column: cell.column) { return GridSession.beginsContainer(text) }
        return NestedOutline.hasChildren(.scalar(text: text, kind: .json))
    }

    /// The value of a cell as the page has it, and whether that is only a part of it.
    public func valueForInspection(at cell: GridCell) -> (value: NestedValue, isPartial: Bool)? {
        guard columns.indices.contains(cell.column), case .some(let text) = cache.text(row: cell.row, column: cell.column) else { return nil }
        let column = columns[cell.column]
        if let value = cache.nested(row: cell.row, column: cell.column) {
            // (A VARIANT column's cell is its JSON already; one inside a list or a struct is read for it.)
            return (value, value != .null && (value.isCut(at: .page) || (column.containsVariant && !column.isVariant)))
        }
        if let text {
            // The page says when it carries only the beginning of the text.
            return (.scalar(text: text, kind: GridSession.scalarKind(of: column)), cache.isCut(row: cell.row, column: cell.column) || column.containsVariant)
        }
        return (.null, false)
    }

    private static func runs(_ runs: [NestedRun]) -> [[String]] { runs.map { [$0.role.rawValue, $0.text] } }

    /// A row as a view draws it, or `nil` while its page is not here. `columns` are the ones in sight.
    ///
    /// `r` the row, `id` the row of the result, `n` its number as it is written, `cells` one for each of
    /// `columns`: `null` for NULL, a text, or for a nested value or a geometry an object:
    /// `t` the text (what is spoken and what a narrow view shows), `runs` the summary in runs of `[role, text]`,
    /// `x` it can be folded out, `o` it is, `head` what the cell says on its first line while it is folded out,
    /// `lines` the lines under it (`d` depth, `runs`, `c` has children, `e` is open, `m` shows more when chosen),
    /// `g` a geometry: `label`, `spoken`, `sketch` (`w`, `h`, `dots`, `lines`, `polygons` as flat lists of x, y),
    /// `wait` while it is being read. `extra` is how many lines the row has under it, `map` the open map:
    /// `column`, `height`.
    public func row(_ row: Int, columns shown: Range<Int>) -> [String: Any]? {
        guard row >= 0, row < rowCount, cache.isLoaded(row: row) else { return nil }
        var cells: [Any] = []
        cells.reserveCapacity(shown.count)
        for column in shown where columns.indices.contains(column) {
            cells.append(cell(GridCell(row: row, column: column)))
        }
        var out: [String: Any] = ["r": row, "n": Words.count(row + 1), "cells": cells]
        if let id = cache.rowID(row: row) { out["id"] = id }
        let extra = nested.lineCount(row: row)
        if extra > 0 { out["extra"] = extra }
        if let map = geometry.map(row: row) { out["map"] = ["column": map.column, "height": map.height] }
        return out
    }

    private func cell(_ cell: GridCell) -> Any {
        guard case .some(.some(let text)) = cache.text(row: cell.row, column: cell.column) else { return NSNull() }
        let column = columns[cell.column]
        let truncated = cache.isCut(row: cell.row, column: cell.column)
        if geometry.isGeometry(column: cell.column) {
            var out: [String: Any] = ["x": true]
            if geometry.isMapOpen(cell) { out["o"] = true }
            if let content = geometry.content(row: cell.row, column: cell.column) {
                out["t"] = content.label
                var described: [String: Any] = ["label": content.label, "spoken": content.spoken]
                if let sketch = content.sketch {
                    described["sketch"] = ["w": sketch.width, "h": sketch.height, "dots": sketch.dots.flatMap { [$0.x, $0.y] },
                                           "lines": sketch.lines.map { $0.flatMap { [$0.x, $0.y] } },
                                           "polygons": sketch.polygons.map { $0.map { $0.flatMap { [$0.x, $0.y] } } }] as [String: Any]
                }
                out["g"] = described
            } else {
                out["t"] = ""
                out["wait"] = true
            }
            return out
        }
        guard column.typeClass == .nested else { return CellText.oneLine(text, truncated: truncated) }
        let expandable = canExpand(cell)
        let value = cache.nested(row: cell.row, column: cell.column)
        guard expandable || value != nil else { return CellText.oneLine(text, truncated: truncated) }
        var out: [String: Any] = [:]
        // (As many characters as the column can show, as the Mac's cell asks for.)
        let budget = min(300, max(8, Int((widths[cell.column] - metrics.padding - metrics.nestedLead) / 6.4)))
        if let value {
            let summary = NestedFormatter.standard.summary(value, budget: budget)
            out["runs"] = GridSession.runs(summary)
            out["t"] = summary.plainText
        } else {
            out["t"] = CellText.oneLine(text, truncated: truncated)
        }
        if expandable { out["x"] = true }
        if nested.isExpanded(cell) {
            out["o"] = true
            out["head"] = nested.header(cell) ?? column.shortTypeName
            out["lines"] = nested.lines(cell).map { line -> [String: Any] in
                var described: [String: Any] = ["d": line.depth, "runs": GridSession.runs(line.text)]
                if line.hasChildren { described["c"] = true }
                if line.isExpanded { described["e"] = true }
                if line.isMore { described["m"] = true }
                return described
            }
        }
        return out
    }

    // MARK: folding out

    /// Folds a cell (or a line under it) out or in; a geometry's map. False when there was nothing to do.
    @discardableResult
    public func toggle(_ cell: GridCell, child: Int? = nil, all: Bool = false) -> Bool {
        guard columns.indices.contains(cell.column) else { return false }
        if child == nil, geometry.isGeometry(column: cell.column) {
            guard canExpand(cell), geometry.toggleMap(cell) else { return false }
            changed(cell.row..<(cell.row + 1))
            return true
        }
        if let child {
            let lines = nested.lines(cell)
            guard lines.indices.contains(child), lines[child].hasChildren || lines[child].isMore else { return false }
            nested.toggleChild(cell, at: child, all: all)
            return true
        }
        guard columns[cell.column].typeClass == .nested, canExpand(cell), let source = valueForInspection(at: cell) else { return false }
        nested.toggleRoot(cell, value: source.value, isPartial: source.isPartial, all: all)
        if !nested.isExpanded(cell), selection?.focus == cell { focusedChild = nil }
        return true
    }

    public func setMapHeight(_ height: Double, row: Int) {
        geometry.setMapHeight(height, row: row)
        changed(row..<(row + 1))
    }

    /// The right and the left arrow on a nested value, as in an outline: right folds out what is focused
    /// (with `all`, every level inside it too), left folds it in, and on a line that has nothing to fold in
    /// goes to the line it belongs to. `false` when there was nothing to do: the arrow then moves on.
    public func fold(opening: Bool, all: Bool) -> Bool {
        guard let cell = selection?.focus, columns.indices.contains(cell.column) else { return false }
        if geometry.isGeometry(column: cell.column) { return geometry.isMapOpen(cell) != opening && toggle(cell) }
        guard columns[cell.column].typeClass == .nested else { return false }
        let lines = nested.lines(cell)
        if let child = focusedChild, lines.indices.contains(child) {
            let line = lines[child]
            if opening {
                guard line.isMore || (line.hasChildren && (all || !line.isExpanded)) else { return false }
                return toggle(cell, child: child, all: all)
            }
            if line.hasChildren, line.isExpanded { return toggle(cell, child: child) }
            focusedChild = lines[..<child].lastIndex { $0.depth < line.depth && !$0.isMore }
            changed(cell.row..<(cell.row + 1))
            return true
        }
        let isExpanded = nested.isExpanded(cell)
        if opening { return (all || !isExpanded) && toggle(cell, all: all) }
        return isExpanded && toggle(cell)
    }

    // MARK: the selection

    private func select(_ next: GridSelection?) {
        guard next != selection else { return }
        selection = next
        changed(nil)
    }

    public func clearSelection() {
        focusedChild = nil
        select(nil)
    }

    public func selectAll() {
        focusedChild = nil
        select(GridSelection.all(rowCount: rowCount, columnCount: columns.count))
    }

    /// A whole column (a card of the Column Explorer).
    public func select(column: Int) {
        guard columns.indices.contains(column) else { return }
        focusedChild = nil
        select(GridSelection.column(column, rowCount: rowCount))
    }

    /// The pointer went down on a cell (`column` -1: on the row's number), on a line under it (`child`).
    public func pointerDown(row: Int, column: Int, child: Int? = nil, extending: Bool) {
        guard row >= 0, row < rowCount, column < columns.count, !columns.isEmpty else { clearSelection(); return }
        gutterRow = nil
        var next: GridSelection?
        if column < 0 {
            if extending, let selection { next = GridSelection.rows(min(selection.anchor.row, row)...max(selection.anchor.row, row), columnCount: columns.count) } else {
                next = GridSelection.rows(row...row, columnCount: columns.count)
                gutterRow = row
            }
            focusedChild = nil
        } else {
            let cell = GridCell(row: row, column: column)
            if extending, let selection { next = GridSelection(anchor: selection.anchor, focus: cell) } else { next = GridSelection(anchor: cell) }
            focusedChild = extending ? nil : child.flatMap { nested.lines(cell).indices.contains($0) ? $0 : nil }
        }
        revision += 1
        selection = next
        onChange?(nil)
    }

    /// The pointer is dragged to a cell (`column` -1: the row numbers).
    public func pointerDragged(row: Int, column: Int) {
        guard let selection, rowCount > 0 else { return }
        let row = min(max(row, 0), rowCount - 1)
        focusedChild = nil
        select(selection.dragged(toRow: row, tableColumn: column + 1, columnCount: columns.count, gutterRow: gutterRow))
    }

    /// A click with the other button: outside the selection it selects the cell under it first.
    public func contextClick(row: Int, column: Int) {
        guard row >= 0, row < rowCount, column >= 0, column < columns.count else { return }
        if selection?.contains(row: row, column: column) != true { pointerDown(row: row, column: column, extending: false) }
    }

    /// An arrow: to the next cell; inside a folded-out value up and down go through its lines first.
    public func move(rows: Int, columns columnDelta: Int, extending: Bool, firstVisibleRow: Int = 0) {
        guard rowCount > 0, !columns.isEmpty else { return }
        let current = selection ?? GridSelection(anchor: GridCell(row: max(0, min(firstVisibleRow, rowCount - 1)), column: 0))
        if selection != nil, !extending, columnDelta == 0, abs(rows) == 1 {
            let count = nested.lines(current.focus).count
            let nextChild = (focusedChild ?? -1) + rows
            if (0..<count).contains(nextChild) || nextChild == -1 && focusedChild != nil {
                focusedChild = nextChild < 0 ? nil : nextChild
                changed(current.focus.row..<(current.focus.row + 1))
                return
            }
        }
        if rows == 1, !extending, columnDelta == 0, current.focus.row == rowCount - 1, focusedChild != nil { return }
        let next = selection == nil ? current : current.moved(rows: rows, columns: columnDelta, extending: extending, rowCount: rowCount, columnCount: columns.count)
        focusedChild = nil
        if !extending, rows == -1, columnDelta == 0, next.focus != current.focus, let last = nested.lines(next.focus).indices.last { focusedChild = last }
        revision += 1
        selection = next
        onChange?(nil)
    }

    public enum KeyOutcome: String, Sendable {
        /// The key was the grid's and is done.
        case done
        /// The focused cell's value is to be shown whole.
        case inspect
        /// Escape: a copy that runs is to stop, or the latest result to come back.
        case escape
        /// Not a key of the grid.
        case none
    }

    /// A key, by its name: Left, Right, Up, Down, PageUp, PageDown, Home, End, Space, Enter, Escape, A.
    /// `command` is the key that goes to an edge with an arrow (Ctrl on Windows, Command on a Mac), `option`
    /// the one that folds every level out (Alt, Option). `pageRows` is how many rows a page is.
    public func key(_ name: String, shift: Bool = false, command: Bool = false, option: Bool = false, pageRows: Int = 20, firstVisibleRow: Int = 0) -> KeyOutcome {
        switch name {
        case "Left", "Right":
            // (The plain arrows fold a nested value out and in before they move on; with Option, every level.)
            if !shift, !command, fold(opening: name == "Right", all: option) { return .done }
            let step = command ? columns.count : 1
            move(rows: 0, columns: name == "Right" ? step : -step, extending: shift, firstVisibleRow: firstVisibleRow)
        case "Up": move(rows: command ? -rowCount : -1, columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "Down": move(rows: command ? rowCount : 1, columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "PageUp": move(rows: -max(1, pageRows - 1), columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "PageDown": move(rows: max(1, pageRows - 1), columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "Home": move(rows: -rowCount, columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "End": move(rows: rowCount, columns: 0, extending: shift, firstVisibleRow: firstVisibleRow)
        case "A" where command:
            selectAll()
        case "Space", "Enter":
            guard let cell = selection?.focus else { return .none }
            // (A value with nothing inside, in a nested column too, is shown whole.)
            let folds = columns[cell.column].typeClass == .nested || geometry.isGeometry(column: cell.column)
            if !folds || !toggle(cell, child: focusedChild) { return .inspect }
        case "Escape": return .escape
        default: return .none
        }
        return .done
    }

    /// What the status line says of the selection: "row 12", or "3 × 2 cells · count 6 · sum …".
    public var selectionSummary: String {
        guard let selection else { return "" }
        if selection.isSingleCell { return "row \(Words.count(selection.focus.row + 1))" }
        var text = "\(Words.count(selection.rows.count)) × \(Words.count(selection.columns.count)) cells"
        guard selection.cellCount <= GridSession.aggregateLimit else { return text }
        var values: [String?] = []
        values.reserveCapacity(selection.cellCount)
        for row in selection.rows {
            for column in selection.columns {
                guard case .some(let value) = cache.text(row: row, column: column) else { return text }
                values.append(value)
            }
        }
        let numeric = selection.columns.allSatisfy { columns[$0].typeClass == .number }
        text += " · " + SelectionAggregate.summary(values: values, numeric: numeric)
        return text
    }

    // MARK: widths

    static func headerWidth(_ column: ResultColumn, _ metrics: GridMetrics) -> Double {
        let name = Double(CellText.length(column.name, upTo: 80)) * metrics.headerCharacter
        let type = Double(CellText.length(column.shortTypeName, upTo: 80)) * 6.2
        return (max(name, type) + metrics.padding + 14).rounded(.up).clamped(to: metrics.headerRange)
    }

    /// The width a column needs for a cell, from its characters.
    private func neededWidth(row: Int, column: Int) -> Double {
        var characters = 0
        if geometry.isGeometry(column: column) {
            // (What the cell shows is the sketch and a short label, not the text of the value.)
            guard case .some(.some) = cache.text(row: row, column: column) else { return 4 * metrics.character + metrics.padding }
            characters = geometry.knownContent(row: row, column: column).map { CellText.length($0.label, upTo: 80) } ?? 20
            return Double(characters) * metrics.character + metrics.padding + metrics.geometryLead
        }
        if let value = cache.nested(row: row, column: column) {
            characters = value == .null ? 4 : NestedFormatter.standard.oneLine(value, budget: 80).plainText.count
        } else if case .some(.some(let text)) = cache.text(row: row, column: column) {
            characters = CellText.length(text, upTo: 80)
        }
        return Double(characters) * metrics.character + metrics.padding + (columns[column].typeClass == .nested ? metrics.nestedLead : 0)
    }

    /// The widths of the columns from the first rows that are loaded (up to 200 of them).
    private func fitWidthsToFirstRows() {
        widthsFitted = true
        let sample = min(cache.rowCount, cache.pageSize, GridSession.fitRows)
        var changed = false
        for index in columns.indices where !userSized.contains(index) {
            var widest = 0.0
            for row in 0..<sample { widest = max(widest, neededWidth(row: row, column: index)) }
            let fitted = min(max(GridSession.headerWidth(columns[index], metrics), widest, metrics.minimum), metrics.limit).rounded(.up)
            if fitted != widths[index] { widths[index] = fitted; changed = true }
        }
        if changed { onWidths?() }
    }

    /// Scrolling brought longer values on screen than the first rows had: the columns in sight grow to them,
    /// up to the limit. Never narrower than they are, and never a column sized by hand.
    public func growWidths(rows: Range<Int>, columns shown: Range<Int>) {
        guard widthsFitted, !rows.isEmpty, cache.isLoaded(row: rows.lowerBound) else { return }
        var changed = false
        for index in shown where columns.indices.contains(index) && widths[index] < metrics.limit && !userSized.contains(index) {
            var widest = 0.0
            for row in rows.prefix(GridSession.growRows) { widest = max(widest, neededWidth(row: row, column: index)) }
            let wanted = min(widest, metrics.limit).rounded(.up)
            if wanted > widths[index] + 1 { widths[index] = wanted; changed = true }
        }
        if changed { onWidths?() }
    }

    /// A value that was folded out makes its column as wide as its lines, up to the limit.
    private func growToNested(_ cell: GridCell) {
        guard columns.indices.contains(cell.column), !userSized.contains(cell.column), widths[cell.column] < metrics.limit else { return }
        var widest = 0.0
        for line in nested.lines(cell).prefix(200) {
            widest = max(widest, Double(CellText.length(line.text.plainText, upTo: 80)) * metrics.character + Double(line.depth) * 10 + metrics.padding + metrics.nestedLead)
        }
        let wanted = min(widest, metrics.limit).rounded(.up)
        if wanted > widths[cell.column] + 1 {
            widths[cell.column] = wanted
            onWidths?()
        }
    }

    /// A divider was dragged: the column is the hand's from now on.
    public func setWidth(_ width: Double, column: Int) {
        guard columns.indices.contains(column) else { return }
        userSized.insert(column)
        widths[column] = width.clamped(to: metrics.handRange).rounded()
        revision += 1
        onWidths?()
    }

    /// A double click on a divider: as wide as the header and the rows in sight need. `measure` gives the
    /// width of a text in the cell's font, when the view has one; without it characters are counted.
    public func fitWidth(column: Int, rows: Range<Int>, measure: ((String) -> Double)? = nil) {
        guard columns.indices.contains(column) else { return }
        var widest = GridSession.headerWidth(columns[column], metrics)
        for row in rows where cache.isLoaded(row: row) {
            if let measure, !geometry.isGeometry(column: column), case .some(.some(let text)) = cache.text(row: row, column: column) {
                let shown = cache.nested(row: row, column: column).map { NestedFormatter.standard.oneLine($0, budget: 400).plainText } ?? String(CellText.head(text, limit: 400).text)
                widest = max(widest, measure(shown) + metrics.padding + (columns[column].typeClass == .nested ? metrics.nestedLead : 0))
            } else {
                widest = max(widest, neededWidth(row: row, column: column))
            }
        }
        userSized.insert(column)
        widths[column] = min(max(widest, metrics.minimum), metrics.handFitLimit).rounded(.up)
        revision += 1
        onWidths?()
    }

    // MARK: maps

    /// The geometry columns the selection touches.
    public var selectedGeometryColumns: [Int] {
        guard let selection else { return [] }
        return selection.columns.filter { geometry.isGeometry(column: $0) }
    }

    /// What a window of several geometries is called.
    public nonisolated static func mapTitle(count: Int, column: String, skipped: Int, cut: Bool) -> String {
        var title = "Map: \(Words.count(count)) \(count == 1 ? "geometry" : "geometries") of \(column)"
        if cut { title += " (the first of the selection)" }
        if skipped > 0 { title += ", \(Words.count(skipped)) not drawn" }
        return title
    }

    public struct MapContent: Sendable {
        public var items: [(geometry: Geometry, title: String)]
        public var crs: String?
        public var title: String
    }

    /// The geometries of the selected cells, for one map: at most `mapCellLimit` cells, the first of the
    /// selection; `nil` when the selection holds none that can be drawn.
    public func selectedGeometries() async -> MapContent? {
        guard let selection else { return nil }
        let selected = selectedGeometryColumns
        guard let first = selected.first else { return nil }
        let rowLimit = max(1, GridSession.mapCellLimit / selected.count)
        let rows = selection.rows.lowerBound..<min(selection.rows.upperBound + 1, selection.rows.lowerBound + rowLimit)
        let cut = rows.count < selection.rows.count
        let names = columns
        var items: [(geometry: Geometry, title: String)] = []
        var skipped = 0
        for column in selected {
            guard let read = try? await geometry.geometries(rows: rows, column: column) else { continue }
            skipped += read.skipped
            for found in read.found { items.append((found.geometry, "\(names[column].name), row \(Words.count(found.row + 1))")) }
        }
        guard !items.isEmpty else { return nil }
        let title = items.count == 1 ? "Map: " + items[0].title
            : GridSession.mapTitle(count: items.count, column: selected.count == 1 ? names[first].name : "\(Words.count(selected.count)) columns", skipped: skipped, cut: cut)
        return MapContent(items: items, crs: geometry.columns[first]?.crs, title: title)
    }

    public enum MapRead: Sendable {
        case geometry(MapContent)
        /// What the map's place says instead: "NULL", "… is more than is read for a map", why it cannot be read.
        case note(String)
    }

    /// The geometry of one cell, for the map under its row or a window.
    public func geometryForMap(_ cell: GridCell) async -> MapRead {
        guard columns.indices.contains(cell.column) else { return .note("NULL") }
        let name = columns[cell.column].name
        do {
            guard let found = try await geometry.geometry(row: cell.row, column: cell.column) else { return .note("NULL") }
            let title = "\(name), row \(Words.count(cell.row + 1))"
            return .geometry(MapContent(items: [(found, title)], crs: geometry.columns[cell.column]?.crs, title: "Map: " + title))
        } catch GeometryCells.ReadError.tooLarge(let bytes) {
            return .note("\(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) is more than is read for a map")
        } catch {
            return .note("Cannot draw: " + ((error as? LocalizedError)?.errorDescription ?? String(describing: error)))
        }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}

// MARK: - a value shown whole

/// The whole value of one cell, as an inspector shows it: what it is called, a line about it, and either
/// its text or an outline of what is inside. The Mac's inspector (`CellInspectorViewController`) shows
/// the same with AppKit; the words are the same.
@MainActor public final class CellInspection {
    public struct Line {
        public let node: NestedNode
        public let depth: Int
        public var isOpen = false
        public var runs: [NestedRun] {
            guard !node.isNote, !node.label.isEmpty else { return node.label + node.preview }
            return node.label + [NestedRun(": ", .punctuation)] + node.preview
        }
    }

    public let column: ResultColumn
    public let columnIndex: Int
    public let row: Int
    public private(set) var value: NestedValue
    public private(set) var isPartial: Bool
    public private(set) var readFailed = false
    public private(set) var lines: [Line] = []
    private let handle: ResultHandle?
    /// The whole value arrived (or could not be read).
    public var onChange: (() -> Void)?

    public init(column: ResultColumn, columnIndex: Int, row: Int, value: NestedValue, isPartial: Bool, handle: ResultHandle?) {
        self.column = column
        self.columnIndex = columnIndex
        self.row = row
        self.value = value
        self.isPartial = isPartial && handle != nil
        self.handle = handle
        build()
        guard self.isPartial, let handle else { return }
        Task { [weak self] in
            let whole = try? await handle.inspectedCell(row: row, column: columnIndex)
            guard let self else { return }
            if let whole { self.value = whole } else { self.readFailed = true }
            self.isPartial = false
            self.build()
            self.onChange?()
        }
    }

    private var hasNativeContainer: Bool {
        switch value {
        case .list, .structure, .map, .union: return true
        case .null, .scalar, .truncated: return false
        }
    }

    public var title: String { column.name }

    /// "STRUCT(a INTEGER) · row 3 · 2 fields"
    public var detail: String {
        var parts = [column.typeName.count > 60 ? column.shortTypeName : column.typeName, "row \(Words.count(row + 1))"]
        switch value {
        case .scalar(let text, _): parts.append("\(Words.count(text.utf16.count)) characters")
        case .list(_, let count): parts.append(count == 1 ? "1 element" : "\(Words.count(count)) elements")
        case .map(_, let count): parts.append(count == 1 ? "1 entry" : "\(Words.count(count)) entries")
        case .structure(let fields): parts.append(fields.count == 1 ? "1 field" : "\(fields.count) fields")
        case .union(let tag, _): parts.append("member \(tag)")
        case .null, .truncated: break
        }
        if readFailed { parts.append("could not read the whole value") }
        else if isPartial { parts.append("reading the whole value…") }
        else if value.isCut(at: .cell) { parts.append("too large to show whole") }
        return parts.joined(separator: " · ")
    }

    public var isNull: Bool { value == .null }
    /// Whether the value is shown as an outline (it has something inside).
    public var isOutline: Bool { !lines.isEmpty }

    /// The text of a value that is not an outline: laid out over lines when it is a bracketed value.
    public var text: String {
        switch value {
        case .null: return "NULL"
        case .scalar(let text, let kind):
            if kind == .json || kind == .variant { return text }
            return ValueLayout.pretty(text) ?? text
        default: return value.sqlText
        }
    }

    private func build() {
        let nodes = NestedOutline.rows(column: column.name, value: value)
        lines = nodes.map { Line(node: $0, depth: 0) }
        guard hasNativeContainer, !column.containsVariant, column.typeName.range(of: "JSON", options: .caseInsensitive) == nil else { return }
        // A small value is open whole; of a larger one the first level, when that is short.
        if NestedOutline.rowCount(nodes, limit: 60) <= 60 {
            var index = 0
            while index < lines.count {
                if lines[index].node.isContainer, !lines[index].isOpen { open(index) }
                index += 1
            }
        } else if nodes.count <= 12 {
            for index in lines.indices.reversed() where lines[index].node.isContainer { open(index) }
        }
    }

    private func open(_ index: Int) {
        lines[index].isOpen = true
        let depth = lines[index].depth + 1
        lines.insert(contentsOf: lines[index].node.children.map { Line(node: $0, depth: depth) }, at: index + 1)
    }

    /// Opens or closes a line of the outline.
    public func toggle(_ index: Int) {
        guard lines.indices.contains(index), lines[index].node.isContainer else { return }
        if lines[index].isOpen {
            var end = index + 1
            while end < lines.count, lines[end].depth > lines[index].depth { end += 1 }
            lines.removeSubrange((index + 1)..<end)
            lines[index].isOpen = false
        } else {
            open(index)
        }
    }

    /// What "Copy value" copies: the chosen line's value, or the whole cell (text as it is, a nested value in SQL).
    public func copyValue(line: Int?) async -> String {
        if let line, lines.indices.contains(line) { return lines[line].node.copyText }
        switch value {
        case .scalar(let text, let kind) where !isPartial && (kind != .variant || handle == nil) && text.utf16.count < NestedBounds.cell.textLength: return text
        case .null: return "NULL"
        default:
            guard let handle else { return value.sqlText }
            if hasNativeContainer { return (try? await ResultExport.wholeSQLText(row: row, column: columnIndex, of: handle)) ?? value.sqlText }
            return ((try? await ResultExport.wholeText(row: row, column: columnIndex, of: handle)) ?? nil) ?? value.sqlText
        }
    }

    /// What "Copy path" copies: the expression that leads to the chosen line, starting at the column.
    public func copyPath(line: Int?) -> String {
        if let line, lines.indices.contains(line) { return lines[line].node.path }
        return SQLText.quoted(column.name)
    }
}
