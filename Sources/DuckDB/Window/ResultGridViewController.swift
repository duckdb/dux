// The result grid: a view-based NSTableView with one row per query row over a `ResultPageCache`.
// Cells draw their text themselves (no text fields), rows that are not loaded yet show a
// placeholder, and the selection is a rectangle of cells as in a spreadsheet, kept by the
// grid, not by the table (whose own row selection is off).
import AppKit
import DuckDBEngine
import Geometry
import GeometryViews
import Workbench

@MainActor
protocol ResultGridDelegate: AnyObject {
    /// A click on a column header: sort.
    func resultGrid(_ grid: ResultGridViewController, didClickHeaderOf column: Int)
    func resultGridSelectionDidChange(_ grid: ResultGridViewController)
    /// A page could not be read.
    func resultGrid(_ grid: ResultGridViewController, failedWith error: Error)
}

final class ResultGridViewController: NSViewController, NSTableViewDataSource, NSTableViewDelegate, NSMenuItemValidation {
    static let rowHeight: CGFloat = 22
    static let headerHeight: CGFloat = 36
    static let cellFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    private static let gutterIdentifier = NSUserInterfaceItemIdentifier("gutter")
    private static let cellIdentifier = NSUserInterfaceItemIdentifier("cell")

    weak var delegate: ResultGridDelegate?
    private let scrollView = NSScrollView()
    private let tableView = GridTableView()
    /// For checks: how many cells have views, and whether the cell of a row and a column of the result has one.
    var cellViewCountForChecks: Int {
        var count = 0
        tableView.enumerateAvailableRowViews { rowView, _ in
            for index in 0..<rowView.numberOfColumns where rowView.view(atColumn: index) != nil { count += 1 }
        }
        return count
    }
    func hasCellViewForChecks(row: Int, column: Int) -> Bool {
        tableView.view(atColumn: column + 1, row: row, makeIfNecessary: false) is GridCellView
    }
    /// For checks: how wide the columns are (the row numbers' column first).
    var columnWidths: [CGFloat] { tableView.tableColumns.map(\.width) }
    private var slot: ResultSlot?
    private var handle: ResultHandle?
    private(set) var cache: ResultPageCache?
    private var inlineGrid: InlineNestedGrid?
    /// The geometries of the result: the sketches of its cells and which rows have their map open. `nil` for a
    /// result that has no column that could hold any.
    private var geometryCells: GeometryCells?
    /// The maps that are open, by the row of the result; each is in its row's view while that row has one.
    private var mapHosts: [Int: InlineMapView] = [:]
    /// Rows that are higher than one line: with a value expanded, or with a map.
    private var hasTallRows: Bool { (inlineGrid?.extraLineCount ?? 0) > 0 || geometryCells?.hasOpenMaps == true }
    /// How many lines the rows take, the expanded values and the maps counted in lines.
    var displayedLineCount: Int {
        rowCount + (inlineGrid?.extraLineCount ?? 0) + Int(((geometryCells?.extraHeight ?? 0) / Double(Self.rowHeight)).rounded(.up))
    }
    var onExpansionChange: (() -> Void)?
    private var focusedChild: Int? {
        didSet { if focusedChild != oldValue { refreshSelection() } }
    }
    private var columns: [ResultColumn] = []
    private var widthsFitted = false
    /// Columns whose width the user set by hand: those are never fitted again.
    private var userSized: Set<NSUserInterfaceItemIdentifier> = []
    private var isFitting = false
    /// The table columns whose cells have views: those in sight and some way to both sides, besides the row
    /// numbers. A table view makes a view for every cell of a row it shows, in sight or not: with two thousand
    /// columns that was eighty thousand views in the window, a minute to show them and most of a gigabyte.
    private var viewedColumns: Range<Int> = 0..<0
    /// How far to both sides of what is in sight the cells have views.
    private static let columnReach: CGFloat = 1_200
    /// The table says it has no rows while many of its columns change: every change of a column goes through the rows that have views.
    private var holdsRowsBack = false
    /// Counts the changes of what the cells show (a new result, the rows that replace the
    /// ones shown meanwhile): a nested cell is the same as before when its place and this
    /// number are, without comparing the values.
    private var contentToken = 0
    /// The rows of the result before this one, shown until this one's first page has arrived.
    private var fallback: ResultPageCache?
    private var boundsObserver: NSObjectProtocol?
    private var frameObserver: NSObjectProtocol?
    private var popover: NSPopover?
    private let copying = SelectionCopy()
    private let copyProgress = CopyProgressView()
    private var copyProgressDelay: DispatchWorkItem?
    private(set) var selection: GridSelection? {
        didSet {
            guard selection != oldValue else { return }
            focusedChild = nil
            refreshSelection()
            delegate?.resultGridSelectionDidChange(self)
        }
    }

    deinit {
        if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
    }

    override func loadView() {
        tableView.grid = self
        tableView.dataSource = self
        tableView.delegate = self
        tableView.rowHeight = Self.rowHeight
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.usesAlternatingRowBackgroundColors = true
        tableView.gridStyleMask = []       // the cells draw their own hairline (see GridCellView)
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = true
        tableView.allowsColumnSelection = false
        tableView.allowsMultipleSelection = false
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.usesAutomaticRowHeights = false
        tableView.headerView = NSTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: Self.headerHeight))
        tableView.setAccessibilityLabel("Result rows")
        tableView.menu = makeMenu()

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.contentView.postsBoundsChangedNotifications = true
        boundsObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.wantVisibleRows() }
        }
        // (A scroller that comes or goes, a window that is resized: the maps in the rows are as wide as the grid shows.)
        scrollView.contentView.postsFrameChangedNotifications = true
        frameObserver = NotificationCenter.default.addObserver(forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.mapHosts.isEmpty else { return }
                self.placeMaps()
            }
        }
        // The scroll view under a strip that is only there while a long copy runs.
        let root = NSView()
        root.addSubview(scrollView)
        scrollView.pin(to: root)
        copyProgress.isHidden = true
        copyProgress.onCancel = { [weak self] in self?.copying.cancel() }
        root.addSubview(copyProgress)
        NSLayoutConstraint.activate([
            copyProgress.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            copyProgress.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -26),
            copyProgress.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -24),
        ])
        copying.onChange = { [weak self] in self?.copyStateChanged() }
        view = root
    }

    // MARK: the result

    /// Shows a result (or none). The same slot again only looks whether its order changed.
    func show(_ new: ResultSlot?) {
        _ = view
        let newHandle = new?.current
        if new === slot, newHandle === handle {
            refreshHeaders()
            return
        }
        // The same result in another order, or another result with the same columns (the next
        // preview of a query that is being typed): widths, the scroll position across and the
        // selection stay, and the old rows stay on screen until the new ones are there.
        let sameSlot = new === slot
        let sameColumns = sameSlot || (!columns.isEmpty && newHandle.map { $0.columns == columns } == true)
        fallback = sameColumns && !sameSlot ? cache : nil
        popover?.close()
        cache?.cancel()
        contentToken += 1
        let sameResult = new === slot
        slot = new
        handle = newHandle
        focusedChild = nil
        if sameSlot, let newHandle, let inlineGrid {
            // The same result in another order: what is expanded stays with its rows.
            inlineGrid.show(newHandle)
        } else {
            inlineGrid = newHandle.map { InlineNestedGrid(handle: $0) }
            inlineGrid?.rowID = { [weak self] row in
                guard let self else { return nil }
                // (In the result's own order a row is known by its place, before its page is there.)
                return self.cache?.rowID(row: row) ?? (self.handle === self.slot?.base ? row : nil)
            }
            inlineGrid?.onChange = { [weak self] cell in self?.expansionChanged(at: cell) }
        }
        if sameResult, let newHandle, let geometryCells {
            // The same result in another order: the sketches and the maps stay with their rows.
            geometryCells.show(newHandle)
        } else {
            for host in mapHosts.values { host.removeFromSuperview() }
            mapHosts = [:]
            geometryCells = newHandle.map { GeometryCells(handle: $0) }
            if geometryCells?.mayHaveGeometries != true { geometryCells = nil }
            geometryCells?.rowID = { [weak self] row in
                guard let self else { return nil }
                return self.cache?.rowID(row: row) ?? (self.handle === self.slot?.base ? row : nil)
            }
            geometryCells?.onChange = { [weak self] rows in self?.geometriesChanged(in: rows) }
        }
        if let newHandle {
            let cache = ResultPageCache(handle: newHandle)
            cache.onLoad = { [weak self, weak cache] rows in
                guard let self, cache === self.cache else { return }
                self.loaded(rows)
            }
            cache.onFailure = { [weak self] error in
                guard let self else { return }
                self.delegate?.resultGrid(self, failedWith: error)
            }
            self.cache = cache
        } else {
            cache = nil
        }
        if sameColumns {
            // (The same columns with another number of rows: the row numbers may need more room, or less.)
            if let gutter = tableView.tableColumns.first(where: { $0.identifier == Self.gutterIdentifier }) {
                let width = GridGutter.width(rowCount: cache?.rowCount ?? 0)
                if gutter.width != width {
                    gutter.minWidth = min(gutter.minWidth, width)
                    gutter.maxWidth = max(gutter.maxWidth, width)
                    gutter.width = width
                    gutter.minWidth = width
                    gutter.maxWidth = width
                }
            }
            let wasSorted = fallback == nil
            tableView.reloadData()
            if wasSorted { tableView.scrollRowToVisible(0) }
            selection = selection?.clamped(rowCount: rowCount, columnCount: columnCount)
            refreshHeaders()
        } else {
            columns = newHandle?.columns ?? []
            selection = nil
            widthsFitted = false
            userSized = []
            withoutRows(when: max(columns.count, tableView.numberOfColumns) > Self.manyColumns) {
                if columns.count > Self.manyColumns, (cache?.rowCount ?? 0) > 0 {
                    // (Very many columns are made once, with their widths, when the first rows are there: a table
                    // view goes through all its columns for each one it is given.)
                    removeColumns()
                } else {
                    rebuildColumns()
                    // (A result without rows has its widths at once: those its column names need.)
                    if cache?.rowCount == 0 { fitWidthsToFirstRows() }
                }
            }
            viewedColumns = columnsInReach()
            tableView.reloadData()
            if tableView.numberOfRows > 0 { tableView.scrollRowToVisible(0) }
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: scrollView.contentView.bounds.origin.y))
        }
        wantVisibleRows()
    }

    /// Where each table column is among them, by its name (asked for every cell).
    private var columnIndexes: [NSUserInterfaceItemIdentifier: Int] = [:]

    /// A nested column says its shape in short (STRUCT(a, b)[]); the tool tip has all of it.
    private func headerCell(for column: ResultColumn) -> GridHeaderCell {
        GridHeaderCell(name: column.name, type: column.nestedKind != nil ? column.shortTypeName : CatalogTree.shortType(column.typeName), alignment: column.alignment == .trailing ? .right : .left)
    }

    private func removeColumns() {
        for column in tableView.tableColumns.reversed() { tableView.removeTableColumn(column) }
        columnIndexes = [:]
    }

    /// - Parameter widths: how wide the columns of the result are to be, when that is known (else as wide as their names need).
    private func rebuildColumns(widths: [CGFloat]? = nil) {
        removeColumns()
        defer { for (index, column) in tableView.tableColumns.enumerated() { columnIndexes[column.identifier] = index } }
        guard handle != nil else { return }
        let gutter = NSTableColumn(identifier: Self.gutterIdentifier)
        gutter.width = GridGutter.width(rowCount: cache?.rowCount ?? 0)
        gutter.minWidth = gutter.width
        gutter.maxWidth = gutter.width
        gutter.resizingMask = []
        gutter.headerCell = GridHeaderCell(name: "", type: "", alignment: .right)
        tableView.addTableColumn(gutter)
        for (index, column) in columns.enumerated() {
            let tableColumn = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("c\(index)"))
            let header = headerCell(for: column)
            tableColumn.headerCell = header
            tableColumn.headerToolTip = "\(column.name)\n\(column.typeName)"
            tableColumn.width = widths.flatMap { $0.indices.contains(index) ? $0[index] : nil } ?? min(max(header.preferredWidth, 70), 260)
            tableColumn.minWidth = 36
            tableColumn.maxWidth = 4000
            tableColumn.resizingMask = .userResizingMask
            header.isPreview = isPreview
            tableView.addTableColumn(tableColumn)
        }
        // An empty last column takes the room that is left: without it the header view draws
        // the last column's title once more over the empty part.
        let filler = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("filler"))
        filler.headerCell = GridHeaderCell(name: "", type: "", alignment: .left)
        (filler.headerCell as? GridHeaderCell)?.isFiller = true
        filler.minWidth = 0
        filler.width = 10
        filler.maxWidth = 10_000
        filler.resizingMask = .autoresizingMask
        tableView.addTableColumn(filler)
        tableView.columnAutoresizingStyle = .lastColumnOnlyAutoresizingStyle
        tableView.sizeLastColumnToFit()
        refreshHeaders()
    }

    /// From this many columns on the rows are taken away while the columns change.
    private static let manyColumns = 60

    /// Changes the columns with no row in the table, when `many`; the caller reloads the rows afterwards.
    private func withoutRows(when many: Bool, _ change: () -> Void) {
        guard many, !holdsRowsBack else { return change() }
        holdsRowsBack = true
        tableView.reloadData()
        change()
        holdsRowsBack = false
    }

    /// The table columns in sight and `columnReach` to both sides of it.
    private func columnsInReach(_ reach: CGFloat = ResultGridViewController.columnReach) -> Range<Int> {
        var sight = tableView.visibleRect
        // (Before the table is in a window it has nothing in sight: what a window of the usual size would show.)
        if sight.width < 1 { sight = NSRect(x: 0, y: 0, width: 1_600, height: 1) }
        let indexes = tableView.columnIndexes(in: sight.insetBy(dx: -reach, dy: 0))
        guard let first = indexes.first, let last = indexes.last else { return 0..<0 }
        return first..<(last + 1)
    }

    /// After scrolling sideways, a change of widths or of the window's size: the cells that came into reach get
    /// their views and those that left it lose them. (Not at every step: when what is in sight comes near the edge.)
    private func updateViewedColumns() {
        guard !holdsRowsBack, tableView.numberOfColumns > 0 else { return }
        let needed = columnsInReach(Self.columnReach / 3)
        guard needed.lowerBound < viewedColumns.lowerBound || needed.upperBound > viewedColumns.upperBound else { return }
        let old = viewedColumns, new = columnsInReach()
        viewedColumns = new
        var changed = IndexSet(integersIn: old).symmetricDifference(IndexSet(integersIn: new))
        changed.remove(0)
        var rows = IndexSet()
        tableView.enumerateAvailableRowViews { _, row in rows.insert(row) }
        guard !changed.isEmpty, !rows.isEmpty else { return }
        tableView.reloadData(forRowIndexes: rows, columnIndexes: changed)
    }

    private func refreshHeaders() {
        let sort = slot?.sort ?? SortState()
        for (index, column) in tableView.tableColumns.enumerated() where index > 0 {
            (column.headerCell as? GridHeaderCell)?.indicator = sort.indicator(for: index - 1)
        }
        tableView.headerView?.needsDisplay = true
    }

    private var visibleRows: Range<Int> {
        let rows = tableView.rows(in: tableView.visibleRect)
        return rows.length > 0 ? rows.location..<(rows.location + rows.length) : 0..<0
    }

    private func wantVisibleRows() {
        guard let cache else { return }
        // Half a page above and below, so that slow scrolling never shows a placeholder. (RowRanges.wanted: the rows
        // on screen may still be those of the result that was shown before.)
        guard let rows = RowRanges.wanted(visible: visibleRows, rowCount: cache.rowCount, margin: cache.pageSize / 2) else { return }
        cache.want(rows: rows)
        if widthsFitted { growWidthsToVisibleRows() }
        updateViewedColumns()
        // (The maps are as wide as the grid shows: they follow it sideways.)
        if !mapHosts.isEmpty || geometryCells?.hasOpenMaps == true { placeMaps() }
    }

    private func loaded(_ rows: Range<Int>) {
        if fallback != nil {
            fallback = nil
            contentToken += 1
            for row in visibleRows { configureRow(row) }
        }
        if !widthsFitted, rows.lowerBound == 0 {
            if columns.count > Self.manyColumns {
                withoutRows(when: true) { fitWidthsToFirstRows() }
                viewedColumns = columnsInReach()
                tableView.reloadData()
            } else {
                fitWidthsToFirstRows()
                updateViewedColumns()
            }
            applyKeptOrigin()
        }
        // (In another order a row is known when its page is there: only now is it known which of these are expanded.)
        if let inlineGrid, inlineGrid.extraLineCount > 0, handle !== slot?.base { noteHeights(of: rows) }
        if let geometryCells {
            if geometryCells.hasOpenMaps, handle !== slot?.base { noteHeights(of: rows) }
            // (Whether a BLOB or a text column holds geometries is seen from the first rows.)
            if rows.lowerBound == 0, let cache { geometryCells.examine(rowCount: cache.rowCount) { cache.text(row: $0, column: $1) } }
        }
        // Every row that has a view, in sight or not: a grid inside something that scrolls (an answer with several
        // tables) has rows that were made while they were out of sight, and they are not made again when the outer
        // view brings them in. Left to the rows in sight, those stayed placeholders for good.
        var shown: [Int] = []
        tableView.enumerateAvailableRowViews { _, row in if rows.contains(row) { shown.append(row) } }
        guard !shown.isEmpty else { return }
        for row in shown { configureRow(row) }
        if widthsFitted { growWidthsToVisibleRows() }
        if geometryCells?.hasOpenMaps == true { placeMaps() }
    }

    /// The width a column needs for a cell, from its characters: close enough, and it takes
    /// microseconds for hundreds of columns.
    private func neededWidth(row: Int, column: Int, in cache: ResultPageCache) -> CGFloat {
        var characters = 0
        if let geometryCells, geometryCells.isGeometry(column: column) {
            // (What the cell shows is the sketch and a short label, not the text of the value.)
            guard case .some(.some) = cache.text(row: row, column: column) else { return 4 * 7.2 + 18 }
            characters = geometryCells.knownContent(row: row, column: column).map { CellText.length($0.label, upTo: 80) } ?? 20
            return CGFloat(characters) * 7.2 + 18 + GridCellView.geometryLead
        }
        if let nested = cache.nested(row: row, column: column) {
            characters = nested == .null ? 4 : NestedFormatter.standard.oneLine(nested, budget: 80).plainText.count
        } else if case .some(.some(let text)) = cache.text(row: row, column: column) {
            characters = CellText.length(text, upTo: 80)
        }
        return CGFloat(characters) * 7.2 + 18 + (columns[column].typeClass == .nested ? GridCellView.inspectWidth : 0)
    }

    /// The widths of the columns from the first rows that are loaded (up to 200 of them).
    private func fitWidthsToFirstRows() {
        guard let cache else { return }
        widthsFitted = true
        let sample = min(cache.rowCount, cache.pageSize, 200)
        isFitting = true
        defer { isFitting = false }
        var fitted: [CGFloat] = []
        fitted.reserveCapacity(columns.count)
        let tableColumns = tableView.tableColumns
        // (Without table columns yet, `show`: the widths their names need are asked of headers made for that.)
        let made = tableColumns.count == columns.count + 2
        for (index, column) in columns.enumerated() {
            let tableColumn = made ? tableColumns[index + 1] : nil
            if let tableColumn, userSized.contains(tableColumn.identifier) { fitted.append(tableColumn.width); continue }
            var widest: CGFloat = 0
            for row in 0..<sample { widest = max(widest, neededWidth(row: row, column: index, in: cache)) }
            let header = ((tableColumn?.headerCell as? GridHeaderCell) ?? headerCell(for: column)).preferredWidth
            fitted.append(ceil(min(max(header, widest, 56), Self.fittedWidthLimit)))
        }
        if columns.count > Self.manyColumns || !made {
            // (A table view goes through all its columns for every width that is set: with thousands of columns
            // they are made anew with their widths instead.)
            rebuildColumns(widths: fitted)
        } else {
            for (index, width) in fitted.enumerated() where tableColumns[index + 1].width != width { tableColumns[index + 1].width = width }
        }
        applyKeptWidths()
    }
    private static let fittedWidthLimit: CGFloat = 340

    /// Scrolling brought longer values on screen than the first rows had (V7): the columns
    /// that are visible grow to them, up to the limit. Never narrower than they are, and
    /// never a column the user sized by hand.
    private func growWidthsToVisibleRows() {
        guard let cache, !isFitting else { return }
        let rows = visibleRows
        guard !rows.isEmpty, cache.isLoaded(row: rows.lowerBound) else { return }
        isFitting = true
        defer { isFitting = false }
        for index in tableView.columnIndexes(in: tableView.visibleRect) where index > 0 && index <= columns.count {
            let tableColumn = tableView.tableColumns[index]
            guard tableColumn.width < Self.fittedWidthLimit, !userSized.contains(tableColumn.identifier) else { continue }
            var widest: CGFloat = 0
            for row in rows.prefix(120) { widest = max(widest, neededWidth(row: row, column: index - 1, in: cache)) }
            let wanted = ceil(min(widest, Self.fittedWidthLimit))
            if wanted > tableColumn.width + 1 { tableColumn.width = wanted }
        }
    }

    func tableViewColumnDidResize(_ notification: Notification) {
        guard !isFitting, let column = notification.userInfo?["NSTableColumn"] as? NSTableColumn, column.resizingMask.contains(.userResizingMask) else { return }
        // (The filler column follows the others; only a drag of a divider is the user's.)
        if NSApp.currentEvent?.type == .leftMouseDragged || NSApp.currentEvent?.type == .leftMouseUp { userSized.insert(column.identifier) }
    }

    // MARK: NSTableView

    func numberOfRows(in tableView: NSTableView) -> Int {
        holdsRowsBack ? 0 : rowCount
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        Self.rowHeight + CGFloat(inlineGrid?.lineCount(row: row) ?? 0) * GridCellView.treeLineHeight + CGFloat(geometryCells?.map(row: row)?.height ?? 0)
    }

    func tableView(_ tableView: NSTableView, didAdd rowView: NSTableRowView, forRow row: Int) {
        if geometryCells?.hasOpenMaps == true { placeMap(in: rowView, row: row) }
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        guard !mapHosts.isEmpty else { return }
        // (The view of a row that left the screen goes to another row: its map does not go with it.)
        for case let host as InlineMapView in rowView.subviews { host.removeFromSuperview() }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let tableColumn, let index = columnIndexes[tableColumn.identifier] else { return nil }
        // (No view for a cell far out of sight to the side: `viewedColumns`.)
        guard index == 0 || viewedColumns.contains(index) else { return nil }
        let cell = (tableView.makeView(withIdentifier: Self.cellIdentifier, owner: nil) as? GridCellView) ?? {
            let cell = GridCellView()
            cell.identifier = Self.cellIdentifier
            return cell
        }()
        configure(cell, row: row, tableColumn: index)
        return cell
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, didClick tableColumn: NSTableColumn) {
        guard let index = tableView.tableColumns.firstIndex(of: tableColumn), index > 0, index <= columns.count else { return }
        delegate?.resultGrid(self, didClickHeaderOf: index - 1)
    }

    /// A double click on a column's divider: the width of the widest loaded cell on screen.
    func tableView(_ tableView: NSTableView, sizeToFitWidthOfColumn column: Int) -> CGFloat {
        guard column > 0, column <= columns.count, let cache else { return tableView.tableColumns[column].width }
        var widest = (tableView.tableColumns[column].headerCell as? GridHeaderCell)?.preferredWidth ?? 60
        let attributes: [NSAttributedString.Key: Any] = [.font: Self.cellFont]
        for row in visibleRows {
            if let content = geometryCells?.knownContent(row: row, column: column - 1) {
                widest = max(widest, (content.label as NSString).size(withAttributes: attributes).width + 18 + GridCellView.geometryLead)
            } else if let nested = cache.nested(row: row, column: column - 1), nested != .null {
                widest = max(widest, NestedPalette.attributed(NestedFormatter.standard.oneLine(nested, budget: 400), font: Self.cellFont).size().width + 18)
            } else if case .some(.some(let text)) = cache.text(row: row, column: column - 1) {
                widest = max(widest, (String(text.prefix(400)) as NSString).size(withAttributes: attributes).width + 18)
            }
        }
        return min(ceil(widest) + (columns[column - 1].typeClass == .nested ? GridCellView.inspectWidth : 0), 1200)
    }

    private func configure(_ cell: GridCellView, row: Int, tableColumn: Int) {
        var disclosure: Bool?
        var lines: [InlineNestedLine] = []
        var header: String?
        var branchWidth: CGFloat?
        cell.alignment = .left
        if tableColumn == 0 {
            cell.content = .gutter(Words.count(row + 1))
            cell.alignment = .right
            cell.isSelected = selection.map { $0.rows.contains(row) && $0.rows.count < rowCount } ?? false
            cell.isFocus = false
        } else if tableColumn > columns.count {
            cell.content = .filler
            cell.isSelected = false
            cell.isFocus = false
        } else {
            let column = tableColumn - 1
            let address = GridCell(row: row, column: column)
            let current = cache?.isLoaded(row: row) == true
            let source = current ? cache : fallback
            let nested = source?.nested(row: row, column: column)
            // (Given to the cell once: a cell that is given what it shows already is not drawn again.)
            var content = GridCellView.Content.loading
            if let nested, nested != .null {
                content = .nested(NestedCell(row: row, column: column, token: contentToken, value: nested))
            } else {
                let isCut = source?.isCut(row: row, column: column) ?? false
                switch source?.text(row: row, column: column) {
                case .none: content = .loading
                case .some(.none): content = .null
                // A JSON object or array is said in short, as a struct or a list is; its text is its structure.
                case .some(.some(let text)) where columns[column].typeName == "JSON" && Self.beginsContainer(text):
                    content = .nested(NestedCell(row: row, column: column, token: contentToken, value: .scalar(text: isCut ? text + "…" : text, kind: .json)))
                case .some(.some(let text)): content = .text(CellText.oneLine(text, truncated: isCut))
                }
            }
            cell.alignment = columns[column].alignment == .trailing ? .right : .left
            if current, let geometryCells, geometryCells.isGeometry(column: column), case .text(let text) = content {
                // A geometry: its sketch and a label, when its bytes have been read; a moment before that, a placeholder.
                cell.alignment = .left
                if let known = geometryCells.content(row: row, column: column) {
                    content = .geometry(GeometryCell(row: row, column: column, token: contentToken, content: known))
                    if known.sketch?.isEmpty == false {
                        disclosure = geometryCells.isMapOpen(address)
                        branchWidth = GridCellView.geometryLead + 7
                    }
                } else {
                    content = .geometryPending(text)
                }
            } else if let inlineGrid, inlineGrid.isExpanded(address) {
                lines = inlineGrid.lines(address)
                header = inlineGrid.header(address)
                disclosure = true
            } else if current, columns[column].typeClass == .nested, canExpand(address, nested: nested) {
                disclosure = false
            }
            cell.content = content
            cell.isSelected = selection?.contains(row: row, column: column) ?? false
            cell.isFocus = selection?.focus == address
        }
        cell.branchWidth = branchWidth
        cell.setTree(lines, header: header, disclosure: disclosure, focusedChild: cell.isFocus ? focusedChild : nil)
    }

    private func configureRow(_ row: Int) {
        guard let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) else { return }
        let count = rowView.numberOfColumns
        var indexes = IndexSet(integersIn: viewedColumns)
        indexes.insert(0)
        for index in indexes where index < count {
            if let cell = rowView.view(atColumn: index) as? GridCellView { configure(cell, row: row, tableColumn: index) }
        }
    }

    private func refreshSelection() {
        for row in visibleRows { configureRow(row) }
    }

    // MARK: selection, keyboard and mouse (called by the table)

    var rowCount: Int { cache?.rowCount ?? 0 }
    var columnCount: Int { columns.count }

    fileprivate func mouseDown(row: Int, tableColumn: Int, child: Int? = nil, extending: Bool) {
        guard row >= 0, tableColumn >= 0, tableColumn <= columns.count else { selection = nil; return }
        gutterRow = nil
        if tableColumn == 0 {
            focusedChild = nil
            let anchorRow = extending ? (selection?.anchor.row ?? row) : row
            selection = GridSelection.rows(min(anchorRow, row)...max(anchorRow, row), columnCount: columnCount)
            gutterRow = anchorRow
            return
        }
        let cell = GridCell(row: row, column: tableColumn - 1)
        if extending, let selection {
            self.selection = GridSelection(anchor: selection.anchor, focus: cell)
        } else {
            selection = GridSelection(anchor: cell)
        }
        if !extending, let child, inlineGrid?.lines(cell).indices.contains(child) == true { focusedChild = child }
        else { focusedChild = nil }
    }

    fileprivate func mouseDragged(row: Int, tableColumn: Int) {
        guard let selection, row >= 0 else { return }
        self.selection = selection.dragged(toRow: row, tableColumn: tableColumn, columnCount: columnCount, gutterRow: gutterRow)
    }
    /// The row on whose number the click was that began the selection (whole rows), for the drag that follows.
    private var gutterRow: Int?

    fileprivate func move(rows: Int, columns: Int, extending: Bool) {
        guard rowCount > 0, columnCount > 0 else { return }
        let current = selection ?? GridSelection(anchor: GridCell(row: max(0, visibleRows.lowerBound), column: 0))
        if selection != nil, !extending, columns == 0, abs(rows) == 1, let inlineGrid {
            let count = inlineGrid.lines(current.focus).count
            let nextChild = (focusedChild ?? -1) + rows
            if (0..<count).contains(nextChild) || nextChild == -1 && focusedChild != nil {
                focusedChild = nextChild < 0 ? nil : nextChild
                scrollFocusIntoView(current.focus)
                return
            }
        }
        if rows == 1, !extending, columns == 0, current.focus.row == rowCount - 1, focusedChild != nil { return }
        let next = selection == nil ? current : current.moved(rows: rows, columns: columns, extending: extending, rowCount: rowCount, columnCount: columnCount)
        selection = next
        focusedChild = nil
        if !extending, rows == -1, columns == 0, next.focus != current.focus, let last = inlineGrid?.lines(next.focus).indices.last { focusedChild = last }
        scrollFocusIntoView(next.focus)
    }

    private func focusRect(_ cell: GridCell) -> NSRect {
        let frame = tableView.frameOfCell(atColumn: cell.column + 1, row: cell.row)
        let line = GridCellView.lineRect((focusedChild ?? -1) + 1, width: frame.width)
        return line.offsetBy(dx: frame.minX, dy: frame.minY)
    }

    private func scrollFocusIntoView(_ cell: GridCell) {
        tableView.scrollColumnToVisible(cell.column + 1)
        tableView.scrollToVisible(focusRect(cell))
    }

    fileprivate func movePage(_ direction: Int, extending: Bool) {
        let height = max(Self.rowHeight, tableView.visibleRect.height - Self.rowHeight)
        guard let selection, let inlineGrid, hasTallRows else {
            return move(rows: direction * Int(height / Self.rowHeight), columns: 0, extending: extending)
        }
        let y = min(max(focusRect(selection.focus).midY + CGFloat(direction) * height, tableView.rect(ofRow: 0).minY), tableView.rect(ofRow: rowCount - 1).maxY - 1)
        let row = tableView.row(at: NSPoint(x: 0, y: y))
        guard row >= 0 else { return }
        let cell = GridCell(row: row, column: selection.focus.column)
        self.selection = GridSelection(anchor: extending ? selection.anchor : cell, focus: cell)
        let index = GridCellView.displayLine(at: y - tableView.rect(ofRow: row).minY) - 1
        focusedChild = !extending && inlineGrid.lines(cell).indices.contains(index) ? index : nil
        scrollFocusIntoView(cell)
    }

    func selectAllCells() {
        selection = GridSelection.all(rowCount: rowCount, columnCount: columnCount)
    }

    /// The Column Explorer asks for a column: it is scrolled to and selected.
    func reveal(column: Int) {
        guard columns.indices.contains(column) else { return }
        tableView.scrollColumnToVisible(column + 1)
        selection = GridSelection.column(column, rowCount: rowCount)
    }

    /// The text of the selected cells if every one of them is loaded and they are few enough to
    /// add up at once (the status line's aggregates); else `nil`.
    func selectedValues(limit: Int = 20_000) -> (values: [String?], numeric: Bool)? {
        guard let selection, let cache, selection.cellCount > 1, selection.cellCount <= limit else { return nil }
        var values: [String?] = []
        values.reserveCapacity(selection.cellCount)
        for row in selection.rows {
            for column in selection.columns {
                guard case .some(let value) = cache.text(row: row, column: column) else { return nil }
                values.append(value)
            }
        }
        return (values, columns[selection.columns].allSatisfy { $0.typeClass == .number })
    }

    /// The rows are a live preview: the header is tinted, so that it does not look like a run's result.
    var isPreview = false {
        didSet {
            guard isPreview != oldValue else { return }
            for column in tableView.tableColumns { (column.headerCell as? GridHeaderCell)?.isPreview = isPreview }
            tableView.headerView?.needsDisplay = true
        }
    }

    /// Esc in the grid: back to the latest result when an older one is shown.
    var onEscape: (() -> Void)?

    /// The column the selection's focus is in.
    var focusedColumn: Int? { selection?.focus.column }

    func focus() {
        view.window?.makeFirstResponder(tableView)
    }

    /// For the checks: the keys go to the grid; a cell's value shows.
    var hasTheKeyboard: Bool { view.window?.firstResponder === tableView }
    func isTable(_ view: NSView) -> Bool { view === tableView }
    var isInspecting: Bool { popover?.isShown == true }
    var shownRows: Range<Int> { visibleRows }
    func closeInspector() { popover?.close() }

    // MARK: left and taken up again

    /// How the grid is left: where it is scrolled to, what is selected, and the widths the person gave its columns.
    var leftState: AskGridState? {
        guard handle != nil, isViewLoaded else { return nil }
        // (A grid that was given a state it has not yet come to, because its rows are not there: that state.)
        var origin = keptOrigin ?? scrollView.contentView.bounds.origin
        if keptOrigin == nil, hasTallRows {
            let row = tableView.row(at: NSPoint(x: 0, y: origin.y))
            if row >= 0 {
                let offset = min(origin.y - tableView.rect(ofRow: row).minY, Self.rowHeight - 1)
                origin.y = tableView.rect(ofRow: 0).minY + CGFloat(row) * Self.rowHeight + offset
            }
        }
        var widths = keptWidths.mapValues { Double($0) }
        for column in tableView.tableColumns where userSized.contains(column.identifier) {
            if let index = columnIndexes[column.identifier], index >= 1, index <= columns.count { widths[index - 1] = Double(column.width) }
        }
        return AskGridState(x: Double(max(0, origin.x)), y: Double(max(0, origin.y)), selection: selection, widths: widths)
    }

    /// Takes up the state another grid of the same result was left in. The widths and the selection at once (the
    /// widths again when the columns are made, which for very many is when the first rows are there); the place it
    /// was scrolled to when the first rows are there and the columns have their widths.
    func restore(_ state: AskGridState) {
        guard handle != nil else { return }
        keptWidths = (state.widths ?? [:]).reduce(into: [:]) { $0[$1.key] = CGFloat($1.value) }
        applyKeptWidths()
        selection = state.gridSelection?.clamped(rowCount: rowCount, columnCount: columnCount)
        keptOrigin = state.x > 0 || state.y > 0 ? NSPoint(x: state.x, y: state.y) : nil
        if widthsFitted { applyKeptOrigin() }
    }
    private var keptWidths: [Int: CGFloat] = [:]
    private var keptOrigin: NSPoint?

    /// The widths the person had given: the columns have them, and are the person's again (never fitted).
    private func applyKeptWidths() {
        guard !keptWidths.isEmpty, tableView.tableColumns.count == columns.count + 2 else { return }
        let fitting = isFitting
        isFitting = true
        for (index, width) in keptWidths where index >= 0 && index < columns.count {
            let column = tableView.tableColumns[index + 1]
            if column.width != width { column.width = width }
            userSized.insert(column.identifier)
        }
        isFitting = fitting
        keptWidths = [:]
    }

    private func applyKeptOrigin() {
        guard var origin = keptOrigin else { return }
        keptOrigin = nil
        view.layoutSubtreeIfNeeded()
        if hasTallRows, rowCount > 0 {
            let start = tableView.rect(ofRow: 0).minY
            let row = min(max(Int(floor((origin.y - start) / Self.rowHeight)), 0), rowCount - 1)
            origin.y += tableView.rect(ofRow: row).minY - start - CGFloat(row) * Self.rowHeight
        }
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        updateViewedColumns()
        wantVisibleRows()
    }

    var scrollOriginForChecks: NSPoint { scrollView.contentView.bounds.origin }
    /// As the person scrolls the grid.
    func scrollForChecks(to point: NSPoint) {
        scrollView.contentView.scroll(to: point)
        scrollView.reflectScrolledClipView(scrollView.contentView)
        wantVisibleRows()
    }
    /// As a drag of the divider behind a column.
    func setWidthForChecks(_ width: CGFloat, ofColumn column: Int) {
        guard tableView.tableColumns.indices.contains(column + 1) else { return }
        isFitting = true
        tableView.tableColumns[column + 1].width = width
        isFitting = false
        userSized.insert(tableView.tableColumns[column + 1].identifier)
    }
    /// As a click and a shift-click.
    /// The table asked anew for all its rows, as it is when a result arrives (measurements).
    func reloadForChecks() { tableView.reloadData() }
    /// What an expanded cell shows, a line each, indented by level; nothing for a cell that is collapsed.
    func linesForChecks(row: Int, column: Int) -> [String] {
        let cell = GridCell(row: row, column: column)
        guard let inlineGrid, inlineGrid.isExpanded(cell) else { return [] }
        return [inlineGrid.header(cell) ?? ""] + inlineGrid.lines(cell).map { String(repeating: "  ", count: $0.depth + 1) + $0.text.plainText }
    }
    var focusedChildForChecks: Int? { focusedChild }
    /// A key as the table gets it from the keyboard.
    func keyForChecks(_ code: UInt16, option: Bool = false) {
        guard let event = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: option ? [.option] : [], timestamp: 0, windowNumber: view.window?.windowNumber ?? 0,
                                           context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code) else { return }
        tableView.keyDown(with: event)
    }
    func heightForChecks(ofRow row: Int) -> CGFloat { tableView.rect(ofRow: row).height }

    func selectForChecks(_ new: GridSelection) { selection = new.clamped(rowCount: rowCount, columnCount: columnCount) }

    /// For screenshots and tests: scrolls so that `row` is the first visible one.
    func scroll(toRow row: Int, column: Int = 0) {
        guard rowCount > 0 else { return }
        let rect = tableView.rect(ofRow: min(max(0, row), rowCount - 1))
        var origin = NSPoint(x: 0, y: rect.minY - Self.headerHeight)
        if column > 0, column < tableView.numberOfColumns { origin.x = tableView.rect(ofColumn: column).minX }
        tableView.scroll(NSPoint(x: origin.x, y: origin.y))
        wantVisibleRows()
    }

    // MARK: copy

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, format) in ExportFormat.allCases.enumerated() {
            let item = menu.addItem(withTitle: format.menuTitle, action: #selector(copyAs(_:)), keyEquivalent: "")
            item.tag = index
            item.target = self
            if format == .tsv {
                let headers = menu.addItem(withTitle: "Copy with Column Names", action: #selector(copyWithHeaders(_:)), keyEquivalent: "")
                headers.target = self
            }
        }
        menu.addItem(.separator())
        let inspect = menu.addItem(withTitle: "Inspect Value", action: #selector(inspectValue(_:)), keyEquivalent: "")
        inspect.target = self
        let map = menu.addItem(withTitle: "Show on Map", action: #selector(showOnMap(_:)), keyEquivalent: "")
        map.target = self
        return menu
    }

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        switch menuItem.action {
        case #selector(copyAs(_:)) where ExportFormat.allCases.indices.contains(menuItem.tag) && ExportFormat.allCases[menuItem.tag] == .inList:
            return selection?.columns.count == 1
        case #selector(copyAs(_:)), #selector(copyWithHeaders(_:)), #selector(copy(_:)): return selection != nil
        case #selector(inspectValue(_:)): return selection != nil
        case #selector(showOnMap(_:)):
            // (Not in the menu of a result that has no geometries.)
            menuItem.isHidden = geometryCells?.columns.isEmpty != false
            return !selectedGeometryColumns.isEmpty
        default: return true
        }
    }

    @objc func copy(_ sender: Any?) {
        copySelection(.tsv, includeHeader: false)
    }

    @objc private func copyWithHeaders(_ sender: Any?) {
        copySelection(.tsv, includeHeader: true)
    }

    @objc private func copyAs(_ sender: NSMenuItem) {
        let format = ExportFormat.allCases[min(max(0, sender.tag), ExportFormat.allCases.count - 1)]
        copySelection(format, includeHeader: format == .csv)
    }

    /// The selection as text on the clipboard. The cells are read from the result (not from
    /// what happens to be cached) and written as text off the main thread; a copy that takes
    /// longer than a moment shows how far it is and can be stopped (the button, or Esc).
    private func copySelection(_ format: ExportFormat, includeHeader: Bool) {
        guard let selection, let handle else { return }
        copying.start(selection, of: handle, as: format, includeHeader: includeHeader) { [weak self] outcome in
            switch outcome {
            case .text(let text):
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
            case .cancelled:
                break
            case .tooManyCells, .tooMuchText, .failed:
                NSSound.beep()
                guard let self, let message = outcome.message else { return }
                let alert = NSAlert()
                alert.messageText = message.title
                alert.informativeText = message.detail
                if let window = self.view.window { alert.beginSheetModal(for: window) } else { alert.runModal() }
            }
        }
    }

    /// A copy is running (Esc stops it before it does anything else).
    var isCopying: Bool { copying.isRunning }
    func cancelCopy() { copying.cancel() }

    private func copyStateChanged() {
        guard copying.isRunning else {
            copyProgressDelay?.cancel()
            copyProgressDelay = nil
            copyProgress.isHidden = true
            return
        }
        copyProgress.show(copying.progressText, fraction: copying.fraction)
        // Most copies are done before anybody could read a word about them.
        guard copyProgress.isHidden, copyProgressDelay == nil else { return }
        let delay = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.copyProgressDelay = nil
            if self.copying.isRunning { self.copyProgress.isHidden = false }
        }
        copyProgressDelay = delay
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: delay)
    }

    /// For screenshots: the strip as it is in the middle of a long copy.
    func showCopyProgressForShots(done: Int, total: Int) {
        copyProgress.show("Copying \(Words.count(done)) of \(Words.rows(total))…", fraction: Double(done) / Double(max(1, total)))
        copyProgress.isHidden = false
    }

    // MARK: nested values

    /// A value was expanded or collapsed, or the lines of one arrived. Without a cell it is not known where
    /// (the order changed meanwhile): the rows on screen are measured again.
    private func expansionChanged(at cell: GridCell?) {
        let rows = cell.map { $0.row..<($0.row + 1) } ?? visibleRows
        if let cell {
            if selection?.focus == cell, let child = focusedChild, child >= (inlineGrid?.lines(cell).count ?? 0) { focusedChild = nil }
            fitExpandedColumn(at: cell)
        }
        noteHeights(of: rows)
        for row in rows { configureRow(row) }
        wantVisibleRows()
        onExpansionChange?()
    }

    private func noteHeights(of rows: Range<Int>) {
        guard !rows.isEmpty else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: rows))
        }
    }

    private func fitExpandedColumn(at cell: GridCell) {
        guard let lines = inlineGrid?.lines(cell), !lines.isEmpty,
              tableView.tableColumns.indices.contains(cell.column + 1) else { return }
        let column = tableView.tableColumns[cell.column + 1]
        guard !userSized.contains(column.identifier), column.width < Self.fittedWidthLimit else { return }
        var width = column.width
        let start = selection?.focus == cell ? min(focusedChild ?? 0, lines.count - 1) : 0
        for line in lines[start...].prefix(40) {
            let length = CellText.length(line.label.plainText, upTo: 60) + CellText.length(line.preview.plainText, upTo: 60)
            width = max(width, CGFloat(length) * 7.2 + GridCellView.levelIndent * CGFloat(line.depth + 1) + 38)
        }
        isFitting = true
        column.width = min(ceil(width), Self.fittedWidthLimit)
        isFitting = false
    }

    /// Whether a JSON text is an object or an array, by how it begins.
    private static func beginsContainer(_ text: String) -> Bool {
        text.utf8.first(where: { $0 > 32 }).map { $0 == UInt8(ascii: "{") || $0 == UInt8(ascii: "[") } ?? false
    }

    private func canExpand(_ address: GridCell, nested: NestedValue?) -> Bool {
        if inlineGrid?.isExpanded(address) == true { return true }
        if let nested {
            // (The JSON of a VARIANT of which the page carries the beginning: an object or array has content.)
            if case .scalar(let text, .variant) = nested, nested.isCut(at: .page) { return Self.beginsContainer(text) }
            return NestedOutline.hasChildren(nested)
        }
        guard let cache, case .some(.some(let text)) = cache.text(row: address.row, column: address.column) else { return false }
        guard columns[address.column].typeName == "JSON" else { return false }
        if cache.isCut(row: address.row, column: address.column) { return Self.beginsContainer(text) }
        return NestedOutline.hasChildren(.scalar(text: text, kind: .json))
    }

    @discardableResult
    func toggleExpansion(at cell: GridCell, child: Int? = nil, all: Bool = false) -> Bool {
        guard columns.indices.contains(cell.column) else { return false }
        if child == nil, geometryCells?.isGeometry(column: cell.column) == true { return toggleMap(at: cell) }
        guard let inlineGrid else { return false }
        if let child {
            let lines = inlineGrid.lines(cell)
            guard lines.indices.contains(child), lines[child].hasChildren || lines[child].isMore else { return false }
            inlineGrid.toggleChild(cell, at: child, all: all)
        } else {
            let nested = cache?.nested(row: cell.row, column: cell.column)
            guard columns[cell.column].typeClass == .nested, canExpand(cell, nested: nested), let source = valueForInspection(at: cell) else { return false }
            inlineGrid.toggleRoot(cell, value: source.value, isPartial: source.isPartial, all: all)
        }
        return true
    }

    fileprivate var focusedColumnIsNested: Bool {
        guard let column = selection?.focus.column, columns.indices.contains(column) else { return false }
        return columns[column].typeClass == .nested
    }

    fileprivate var focusedColumnIsGeometry: Bool {
        guard let column = selection?.focus.column else { return false }
        return geometryCells?.isGeometry(column: column) == true
    }

    fileprivate func toggleFocusedExpansion() -> Bool {
        guard let cell = selection?.focus else { return false }
        return toggleExpansion(at: cell, child: focusedChild)
    }

    /// The right and the left arrow on a nested value, as in an outline: right expands what is focused
    /// (with `all`, every level inside it too), left collapses it, and on a line that has nothing to
    /// collapse goes to the line it belongs to. `false` when there was nothing to do: the arrow then
    /// moves to the next cell.
    fileprivate func fold(opening: Bool, all: Bool) -> Bool {
        // (A geometry: right shows its map, left hides it.)
        if let cell = selection?.focus, let geometryCells, geometryCells.isGeometry(column: cell.column) {
            return geometryCells.isMapOpen(cell) != opening && toggleMap(at: cell)
        }
        guard let cell = selection?.focus, let inlineGrid, focusedColumnIsNested else { return false }
        let lines = inlineGrid.lines(cell)
        if let child = focusedChild, lines.indices.contains(child) {
            let line = lines[child]
            if opening {
                guard line.isMore || (line.hasChildren && (all || !line.isExpanded)) else { return false }
                return toggleExpansion(at: cell, child: child, all: all)
            }
            if line.hasChildren, line.isExpanded { return toggleExpansion(at: cell, child: child) }
            focusedChild = lines[..<child].lastIndex { $0.depth < line.depth && !$0.isMore }
            scrollFocusIntoView(cell)
            return true
        }
        let isExpanded = inlineGrid.isExpanded(cell)
        if opening { return (all || !isExpanded) && toggleExpansion(at: cell, all: all) }
        return isExpanded && toggleExpansion(at: cell)
    }

    // MARK: geometries

    /// Sketches arrived for these rows; without rows, any row may show something else (a column turned out to hold geometries).
    private func geometriesChanged(in rows: Range<Int>?) {
        var shown: [Int] = []
        tableView.enumerateAvailableRowViews { _, row in if rows?.contains(row) ?? true { shown.append(row) } }
        for row in shown { configureRow(row) }
        if rows == nil, geometryCells?.hasOpenMaps == true {
            noteHeights(of: visibleRows)
            placeMaps()
        }
        if widthsFitted { growWidthsToVisibleRows() }
    }

    /// Shows the map of a geometry cell under its row, or takes it away. False for a cell that has nothing to
    /// show on a map (NULL, a value that cannot be read, one that is not read yet).
    @discardableResult
    func toggleMap(at cell: GridCell) -> Bool {
        guard let geometryCells, geometryCells.isGeometry(column: cell.column) else { return false }
        let isOpen = geometryCells.isMapOpen(cell)
        guard isOpen || geometryCells.knownContent(row: cell.row, column: cell.column)?.sketch?.isEmpty == false else { return false }
        guard geometryCells.toggleMap(cell) else { return false }
        noteHeights(of: cell.row..<(cell.row + 1))
        configureRow(cell.row)
        placeMaps()
        if !isOpen {
            // The whole map in sight, if the grid is high enough for it; else its row at the top.
            var rect = tableView.rect(ofRow: cell.row)
            rect.size.height = min(rect.height, max(Self.rowHeight, tableView.visibleRect.height))
            tableView.scrollToVisible(rect)
        } else if view.window?.firstResponder is MapPanelView || !(view.window?.firstResponder is NSView) {
            focus()
        }
        wantVisibleRows()
        onExpansionChange?()
        return true
    }

    /// Every row that has a view has its map, if one is open in it, where the grid shows it; maps that were closed are gone.
    private func placeMaps() {
        guard let geometryCells else { return }
        var seen = Set<ObjectIdentifier>()
        tableView.enumerateAvailableRowViews { rowView, row in
            if let host = placeMap(in: rowView, row: row) { seen.insert(ObjectIdentifier(host)) }
        }
        for (id, host) in mapHosts where !seen.contains(ObjectIdentifier(host)) {
            host.removeFromSuperview()
            if !geometryCells.isMapOpen(rowID: id) { mapHosts[id] = nil }
        }
    }

    @discardableResult
    private func placeMap(in rowView: NSTableRowView, row: Int) -> InlineMapView? {
        guard let geometryCells, let open = geometryCells.map(row: row), let id = geometryCells.rowID(row) else {
            for case let host as InlineMapView in rowView.subviews { host.removeFromSuperview() }
            return nil
        }
        let host = mapHosts[id] ?? {
            let host = InlineMapView()
            host.onResize = { [weak self, weak host] height in
                guard let self, let host else { return }
                let row = self.tableView.row(for: host)
                guard row >= 0 else { return }
                self.setMapHeight(height, row: row)
            }
            host.onLeave = { [weak self] in self?.focus() }
            host.mapView.onOpenLarge = { [weak self, weak host] in
                guard let self, let host, !host.items.isEmpty else { return }
                // (Called by where its row is now: the rows may have been sorted since the map was opened.)
                let row = self.tableView.row(for: host)
                let title = row >= 0 && self.columns.indices.contains(host.column) ? "Map: \(self.columns[host.column].name), row \(Words.count(row + 1))" : host.title
                GeometryMapWindows.show(host.items, crs: host.crs, title: title, near: self.view.window)
            }
            mapHosts[id] = host
            return host
        }()
        if host.column != open.column { load(host, row: row, column: open.column) }
        // From the row numbers to the right edge of what the grid shows, under the row's cells and what is expanded in them.
        let rowRect = tableView.rect(ofRow: row), visible = tableView.visibleRect
        let left = max(rowRect.minX + (tableView.tableColumns.first?.width ?? 0), visible.minX)
        let top = rowRect.minY + Self.rowHeight + CGFloat(inlineGrid?.lineCount(row: row) ?? 0) * GridCellView.treeLineHeight
        let frame = rowView.convert(NSRect(x: left, y: top, width: max(200, visible.maxX - left), height: CGFloat(open.height)), from: tableView)
        // (Over the cells, also those the table made after it.)
        if host.superview !== rowView || rowView.subviews.last !== host { rowView.addSubview(host, positioned: .above, relativeTo: nil) }
        if host.frame != frame { host.frame = frame }
        return host
    }

    private func load(_ host: InlineMapView, row: Int, column: Int) {
        guard let geometryCells else { return }
        host.column = column
        host.title = "Map: \(columns[column].name), row \(Words.count(row + 1))"
        host.showLoading()
        let crs = geometryCells.columns[column]?.crs
        let title = "\(columns[column].name), row \(Words.count(row + 1))"
        Task { [weak host] in
            do {
                let geometry = try await geometryCells.geometry(row: row, column: column)
                guard let host, host.column == column else { return }
                if let geometry { host.show([MapPanelItem(geometry: geometry, title: title)], crs: crs) } else { host.fail("NULL") }
            } catch {
                guard let host, host.column == column else { return }
                if case GeometryCells.ReadError.tooLarge(let count) = error {
                    host.fail("\(ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)) is more than is read for a map")
                } else {
                    host.fail(GeometryLabel.failure(error))
                }
            }
        }
    }

    private func setMapHeight(_ height: CGFloat, row: Int) {
        guard let geometryCells, let before = geometryCells.map(row: row)?.height else { return }
        geometryCells.setMapHeight(Double(height.rounded()), row: row)
        guard geometryCells.map(row: row)?.height != before else { return }
        noteHeights(of: row..<(row + 1))
        if let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) { placeMap(in: rowView, row: row) }
        onExpansionChange?()
    }

    /// The geometry columns the selection reaches into.
    private var selectedGeometryColumns: [Int] {
        guard let selection, let geometryCells else { return [] }
        return selection.columns.filter { geometryCells.isGeometry(column: $0) }
    }

    /// The most cells one map is given.
    static let mapCellLimit = 5_000

    /// The geometries of the selected cells on one map, in a window of its own.
    @objc func showOnMap(_ sender: Any?) {
        guard let selection, let geometryCells else { return }
        let selected = selectedGeometryColumns
        guard let first = selected.first else { return }
        let rowLimit = max(1, Self.mapCellLimit / selected.count)
        let rows = selection.rows.lowerBound..<min(selection.rows.upperBound + 1, selection.rows.lowerBound + rowLimit)
        let cut = rows.count < selection.rows.count
        let names = columns
        Task { [weak self] in
            var items: [MapPanelItem] = []
            var skipped = 0
            for column in selected {
                guard let read = try? await geometryCells.geometries(rows: rows, column: column) else { continue }
                skipped += read.skipped
                for found in read.found {
                    items.append(MapPanelItem(geometry: found.geometry, title: "\(names[column].name), row \(Words.count(found.row + 1))"))
                }
            }
            guard let self else { return }
            guard !items.isEmpty else { NSSound.beep(); return }
            let title = items.count == 1 ? "Map: " + (items[0].title ?? names[first].name)
                : GeometryMapWindows.title(count: items.count, column: selected.count == 1 ? names[first].name : "\(Words.count(selected.count)) columns", skipped: skipped, cut: cut)
            GeometryMapWindows.show(items, crs: geometryCells.columns[first]?.crs, title: title, near: self.view.window)
        }
    }

    // For the checks and the pictures.
    func isMapOpenForChecks(row: Int, column: Int) -> Bool { geometryCells?.isMapOpen(GridCell(row: row, column: column)) ?? false }
    func mapForChecks(row: Int) -> InlineMapView? { geometryCells?.rowID(row).flatMap { mapHosts[$0] } }
    func geometryLabelForChecks(row: Int, column: Int) -> String? { geometryCells?.knownContent(row: row, column: column)?.label }
    var geometryCellsForChecks: GeometryCells? { geometryCells }
    func setMapHeightForChecks(_ height: CGFloat, row: Int) { setMapHeight(height, row: row) }

    // MARK: the inspector

    /// A double click or Space: the whole value of the focused cell in a popover. It shows
    /// what the page has at once and asks the result for the whole cell where that may be more.
    @objc func inspectValue(_ sender: Any?) {
        guard let cell = selection?.focus, let source = valueForInspection(at: cell) else { return }
        popover?.close()
        let popover = NSPopover()
        popover.behavior = .transient
        popover.contentViewController = CellInspectorViewController(column: columns[cell.column], columnIndex: cell.column, row: cell.row, value: source.value, isPartial: source.isPartial, handle: handle)
        let rect = focusRect(cell).intersection(tableView.visibleRect)
        guard !rect.isEmpty else { return }
        popover.show(relativeTo: rect, of: tableView, preferredEdge: .maxY)
        self.popover = popover
    }

    private func valueForInspection(at cell: GridCell) -> (value: NestedValue, isPartial: Bool)? {
        guard let cache, columns.indices.contains(cell.column), case .some(let text) = cache.text(row: cell.row, column: cell.column) else { return nil }
        let column = columns[cell.column]
        let value: NestedValue, isPartial: Bool
        if let nested = cache.nested(row: cell.row, column: cell.column) {
            value = nested
            // (A VARIANT column's cell is its JSON already; one inside a list or a struct is read for it.)
            isPartial = nested != .null && (nested.isCut(at: .page) || (column.containsVariant && !column.isVariant))
        } else if let text {
            value = .scalar(text: text, kind: Self.scalarKind(of: column))
            // The page says when it carries only the beginning of the text.
            isPartial = cache.isCut(row: cell.row, column: cell.column) || column.containsVariant
        } else {
            value = .null
            isPartial = false
        }
        return (value, isPartial)
    }

    private static func scalarKind(of column: ResultColumn) -> ScalarKind {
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
}

// MARK: - the table

private final class GridTableView: NSTableView {
    weak var grid: ResultGridViewController?

    override var acceptsFirstResponder: Bool { true }

    /// Only while the window itself is resized by hand. A table view that is in a live resize keeps the rows it
    /// has when it is scrolled to rows above them, and gives every row in between its cells: after a jump back
    /// by fifty thousand rows that is a few hundred thousand views and gigabytes. AppKit also puts the views of
    /// a split view's pane into a live resize while the pane slides in or out (the results area with a tab's
    /// first result), until that animation has ended; and it does not end while nothing is displayed (the
    /// display asleep, the screen locked, a run that draws windows nobody sees).
    override var inLiveResize: Bool { window?.inLiveResize ?? false }

    private var clickedBranch: (cell: GridCell, line: Int, all: Bool, cache: ResultPageCache?)?

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point), column = column(at: point)
        let extending = event.modifierFlags.contains(.shift)
        clickedBranch = nil
        guard row >= 0, column > 0, column <= (grid?.columnCount ?? 0),
              let cell = view(atColumn: column, row: row, makeIfNecessary: false) as? GridCellView else {
            grid?.mouseDown(row: row, tableColumn: column, extending: extending)
            return
        }
        let line = GridCellView.displayLine(at: cell.convert(point, from: self).y)
        grid?.mouseDown(row: row, tableColumn: column, child: line > 0 ? line - 1 : nil, extending: extending)
        // (With Option, every level inside is expanded as well.)
        guard event.modifierFlags.intersection([.shift, .command, .control]).isEmpty else { return }
        let all = event.modifierFlags.contains(.option)
        let x = cell.convert(point, from: self).x
        if event.clickCount == 1, cell.isBranch(line, at: x) {
            clickedBranch = (GridCell(row: row, column: column - 1), line, all, grid?.cache)
        } else if event.clickCount == 2, !all, grid?.focusedColumnIsNested == false, !cell.isBranch(line, at: x) {
            grid?.inspectValue(nil)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer { clickedBranch = nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let branch = clickedBranch, branch.cache === grid?.cache, row(at: point) == branch.cell.row, column(at: point) == branch.cell.column + 1,
              let cell = view(atColumn: branch.cell.column + 1, row: branch.cell.row, makeIfNecessary: false) as? GridCellView,
              GridCellView.displayLine(at: cell.convert(point, from: self).y) == branch.line, cell.isBranch(branch.line, at: cell.convert(point, from: self).x) else { return }
        _ = grid?.toggleExpansion(at: branch.cell, child: branch.line > 0 ? branch.line - 1 : nil, all: branch.all)
    }

    override func mouseDragged(with event: NSEvent) {
        clickedBranch = nil
        let point = convert(event.locationInWindow, from: nil)
        let inside = NSPoint(x: min(max(point.x, visibleRect.minX + 1), visibleRect.maxX - 1), y: min(max(point.y, visibleRect.minY + 1), visibleRect.maxY - 1))
        grid?.mouseDragged(row: row(at: inside), tableColumn: column(at: inside))
        autoscroll(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let row = row(at: point), column = column(at: point)
        // A right click outside the selection selects the cell under it first.
        if row >= 0, column > 0, column <= (grid?.columnCount ?? 0), grid?.selection?.contains(row: row, column: column - 1) != true {
            grid?.mouseDown(row: row, tableColumn: column, extending: false)
        }
        return menu
    }

    override func keyDown(with event: NSEvent) {
        guard let grid else { return super.keyDown(with: event) }
        let extending = event.modifierFlags.contains(.shift)
        let command = event.modifierFlags.contains(.command)
        // (The plain arrows expand and collapse a nested value before they move on; with Option, every level.)
        if event.keyCode == 123 || event.keyCode == 124, !extending, !command,
           grid.fold(opening: event.keyCode == 124, all: event.modifierFlags.contains(.option)) { return }
        switch event.keyCode {
        case 123: grid.move(rows: 0, columns: command ? -grid.columnCount : -1, extending: extending)
        case 124: grid.move(rows: 0, columns: command ? grid.columnCount : 1, extending: extending)
        case 125: grid.move(rows: command ? grid.rowCount : 1, columns: 0, extending: extending)
        case 126: grid.move(rows: command ? -grid.rowCount : -1, columns: 0, extending: extending)
        case 121: grid.movePage(1, extending: extending)
        case 116: grid.movePage(-1, extending: extending)
        case 115: grid.move(rows: -grid.rowCount, columns: 0, extending: extending)
        case 119: grid.move(rows: grid.rowCount, columns: 0, extending: extending)
        case 49, 36:
            // (A value with nothing inside, in a nested column too, is shown whole.)
            if !(grid.focusedColumnIsNested || grid.focusedColumnIsGeometry) || !grid.toggleFocusedExpansion() { grid.inspectValue(nil) }
        case 53: if grid.isCopying { grid.cancelCopy() } else { grid.onEscape?() }
        default: super.keyDown(with: event)
        }
    }

    @objc func copy(_ sender: Any?) { grid?.copy(sender) }
    override func selectAll(_ sender: Any?) { grid?.selectAllCells() }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) { return grid?.selection != nil }
        if item.action == #selector(selectAll(_:)) { return (grid?.rowCount ?? 0) > 0 }
        return super.validateUserInterfaceItem(item)
    }
}

// MARK: - a copy in progress

/// The strip over the bottom of the grid while a long copy runs: how far it is, and Cancel.
final class CopyProgressView: NSVisualEffectView {
    var onCancel: (() -> Void)?
    private let label = WorkbenchTheme.label("", size: 11.5)
    private let bar = WorkbenchTheme.progress("Copying")

    init() {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        bar.style = .bar
        bar.controlSize = .small
        bar.isIndeterminate = false
        bar.minValue = 0
        bar.maxValue = 1
        bar.translatesAutoresizingMaskIntoConstraints = false
        label.font = .monospacedDigitSystemFont(ofSize: 11.5, weight: .regular)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelCopy(_:)))
        cancel.bezelStyle = .rounded
        cancel.controlSize = .small
        cancel.translatesAutoresizingMaskIntoConstraints = false
        cancel.setAccessibilityLabel("Cancel copying")
        for sub in [bar, label, cancel] as [NSView] { addSubview(sub) }
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 34),
            bar.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            bar.widthAnchor.constraint(equalToConstant: 90),
            bar.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(equalTo: bar.trailingAnchor, constant: 10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            cancel.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 12),
            cancel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            cancel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Copying")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { layer?.borderColor = NSColor.separatorColor.cgColor }
    }

    func show(_ text: String, fraction: Double) {
        label.stringValue = text
        bar.doubleValue = min(max(fraction, 0), 1)
    }

    @objc private func cancelCopy(_ sender: Any?) { onCancel?() }
}

// MARK: - cells

/// One cell. Draws its text itself: a text field per cell costs several times as much when
/// thousands of cells scroll by.
final class GridCellView: NSView {
    enum Content: Equatable {
        case loading
        case null
        case text(String)
        /// A list, struct, map or union, drawn from its structure.
        case nested(NestedCell)
        /// A geometry: its sketch and its label.
        case geometry(GeometryCell)
        /// A geometry whose bytes are being read: the text the page has of it, for VoiceOver.
        case geometryPending(String)
        case gutter(String)
        /// The empty column after the last one.
        case filler
    }

    static let inspectWidth: CGFloat = 18
    static let levelIndent: CGFloat = 10
    static let treeLineHeight: CGFloat = 19
    /// The room the chevron and the sketch of a geometry take before its label.
    static let geometryLead: CGFloat = inspectWidth - 4 + CGFloat(GeometryCells.sketchWidth) + 6
    /// When set, only this much of the first line, from the left, expands the cell when it is clicked (a geometry:
    /// its chevron and its sketch; the label selects the cell, as text does).
    var branchWidth: CGFloat?
    private(set) var lines: [InlineNestedLine] = []
    private(set) var disclosure: Bool?
    private var treeHeader: String?
    private var focusedChild: Int?

    func setTree(_ lines: [InlineNestedLine], header: String?, disclosure: Bool?, focusedChild: Int?) {
        guard disclosure != self.disclosure || !lines.isEmpty || !self.lines.isEmpty else { return }
        self.lines = lines
        treeHeader = header
        self.disclosure = disclosure
        self.focusedChild = focusedChild
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    static func displayLine(at y: CGFloat) -> Int {
        let top = ResultGridViewController.rowHeight
        return y < top ? 0 : 1 + Int((y - top) / treeLineHeight)
    }

    static func lineRect(_ line: Int, width: CGFloat) -> NSRect {
        let top = ResultGridViewController.rowHeight
        if line == 0 { return NSRect(x: 0, y: 0, width: width, height: top) }
        return NSRect(x: 0, y: top + CGFloat(line - 1) * treeLineHeight, width: width, height: treeLineHeight)
    }

    func lineRect(_ line: Int) -> NSRect { Self.lineRect(line, width: bounds.width) }

    func isBranch(_ line: Int) -> Bool {
        line == 0 ? disclosure != nil : lines.indices.contains(line - 1) && (lines[line - 1].hasChildren || lines[line - 1].isMore)
    }

    /// The same for a click at `x`.
    func isBranch(_ line: Int, at x: CGFloat) -> Bool {
        if line == 0, let branchWidth, x > branchWidth { return false }
        return isBranch(line)
    }

    /// Only format the portion of a long tree that the scroll view can show.
    private func children(in rect: NSRect) -> Range<Int> {
        guard !lines.isEmpty, !rect.isEmpty, !rect.isNull else { return 0..<0 }
        let first = min(lines.count, max(0, Self.displayLine(at: rect.minY) - 1))
        let end = min(lines.count, Self.displayLine(at: rect.maxY))
        return first..<max(first, end)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if disclosure != nil {
            var rect = lineRect(0)
            if let branchWidth { rect.size.width = min(rect.width, branchWidth) }
            addCursorRect(rect, cursor: .pointingHand)
        }
        for index in children(in: visibleRect) where lines[index].hasChildren || lines[index].isMore {
            addCursorRect(lineRect(index + 1), cursor: .pointingHand)
        }
    }

    var content = Content.loading { didSet { if content != oldValue { needsDisplay = true } } }
    var alignment = NSTextAlignment.left { didSet { if alignment != oldValue { needsDisplay = true } } }
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    var isFocus = false { didSet { if isFocus != oldValue { needsDisplay = true } } }

    private static let nullFont: NSFont = {
        let base = NSFont.systemFont(ofSize: 11)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }()
    private static let gutterFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
    /// The colour of a sketch in the light and in the dark appearance (the first of the map's colours for shapes).
    private static let sketchColors = (light: GeometryTheme.standard(dark: false).shape(0), dark: GeometryTheme.standard(dark: true).shape(0))
    private static func style(_ alignment: NSTextAlignment) -> NSParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        return style
    }
    private static let left = style(.left), right = style(.right)

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        if content == .filler { return }
        if isSelected {
            if case .gutter = content {
                NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18).setFill()
            } else {
                NSColor.selectedContentBackgroundColor.withAlphaComponent(0.28).setFill()
            }
            bounds.fill(using: .sourceOver)
        }
        if isFocus {
            NSColor.controlAccentColor.setStroke()
            let path = NSBezierPath(rect: bounds.insetBy(dx: 1, dy: 1))
            path.lineWidth = 1.5
            path.stroke()
        }
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.maxX - 1, y: 0, width: 1, height: bounds.height).fill(using: .sourceOver)
        let visible = dirtyRect.intersection(visibleRect)
        for index in children(in: visible) {
            let row = lines[index], rect = lineRect(index + 1)
            let inside = textRect(in: rect, level: row.depth + 1, expanded: row.hasChildren ? row.isExpanded : nil)
            if isFocus, focusedChild == index {
                NSColor.controlAccentColor.withAlphaComponent(0.12).setFill()
                NSBezierPath(roundedRect: rect.insetBy(dx: 3, dy: 0.5), xRadius: 3, yRadius: 3).fill()
            }
            draw(NestedPalette.attributed(row.text, font: ResultGridViewController.cellFont, paragraph: Self.left), in: inside)
        }
        let root = lineRect(0)
        guard root.intersects(visible) else { return }
        let inner = textRect(in: root, level: 0, expanded: disclosure)
        let paragraph = alignment == .right ? Self.right : Self.left
        if let treeHeader {
            draw(treeHeader, font: ResultGridViewController.cellFont, color: .secondaryLabelColor, paragraph: paragraph, in: inner)
            return
        }
        switch content {
        case .loading:
            // A short grey bar where the text will be.
            let width = min(inner.width, 28 + CGFloat(abs(Int(frame.minX) % 5)) * 9)
            let bar = NSRect(x: alignment == .right ? inner.maxX - width : inner.minX, y: inner.midY - 3, width: max(0, width), height: 6)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
        case .null:
            draw("NULL", font: Self.nullFont, color: .tertiaryLabelColor, paragraph: paragraph, in: inner)
        case .text(let text):
            draw(text, font: ResultGridViewController.cellFont, color: .labelColor, paragraph: paragraph, in: inner)
        case .nested(let cell):
            draw(nestedText(cell, width: inner.width), in: inner)
        case .geometry(let cell):
            // (The labels of a column begin where they begin in a row that has a chevron.)
            var area = inner
            if disclosure == nil { area.origin.x += Self.inspectWidth - 4; area.size.width = max(0, area.width - Self.inspectWidth + 4) }
            if let sketch = cell.content.sketch, let context = NSGraphicsContext.current?.cgContext {
                context.saveGState()
                context.clip(to: root)
                let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                GeometrySketchRenderer.draw(sketch, in: context, at: CGPoint(x: area.minX, y: root.midY - CGFloat(sketch.height) / 2), color: dark ? Self.sketchColors.dark : Self.sketchColors.light)
                context.restoreGState()
                area.origin.x += CGFloat(sketch.width) + 6
                area.size.width = max(0, area.width - CGFloat(sketch.width) - 6)
                draw(cell.content.label, font: ResultGridViewController.cellFont, color: .labelColor, paragraph: Self.left, in: area)
            } else {
                draw(cell.content.label, font: ResultGridViewController.cellFont, color: .secondaryLabelColor, paragraph: Self.left, in: area)
            }
        case .geometryPending:
            let bar = NSRect(x: inner.minX + Self.inspectWidth - 4, y: inner.midY - 3, width: max(0, min(inner.width - Self.inspectWidth + 4, 28)), height: 6)
            NSColor.quaternaryLabelColor.setFill()
            NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
        case .gutter(let text):
            draw(text, font: Self.gutterFont, color: .tertiaryLabelColor, paragraph: Self.right, in: inner)
        case .filler:
            break
        }
    }

    private func textRect(in rect: NSRect, level: Int, expanded: Bool?) -> NSRect {
        var inner = rect.insetBy(dx: 7, dy: 0)
        guard expanded != nil || level > 0 else { return inner }
        let offset = min(CGFloat(level) * Self.levelIndent, max(0, rect.width - 52))
        if let expanded {
            let chevron = NSBezierPath()
            let center = NSPoint(x: offset + 9, y: rect.midY)
            if expanded {
                chevron.move(to: NSPoint(x: center.x - 3, y: center.y - 1.5))
                chevron.line(to: NSPoint(x: center.x, y: center.y + 1.5))
                chevron.line(to: NSPoint(x: center.x + 3, y: center.y - 1.5))
            } else {
                chevron.move(to: NSPoint(x: center.x - 1.5, y: center.y - 3))
                chevron.line(to: NSPoint(x: center.x + 1.5, y: center.y))
                chevron.line(to: NSPoint(x: center.x - 1.5, y: center.y + 3))
            }
            NSColor.secondaryLabelColor.setStroke()
            chevron.lineWidth = 1.4
            chevron.lineJoinStyle = .round
            chevron.stroke()
        }
        let inset = offset + Self.inspectWidth - 4
        inner.origin.x += inset
        inner.size.width = max(0, inner.width - inset)
        return inner
    }

    private func draw(_ text: NSAttributedString, in rect: NSRect) {
        let font = ResultGridViewController.cellFont
        let height = ceil(font.ascender - font.descender)
        text.draw(with: NSRect(x: rect.minX, y: rect.midY - height / 2 - 0.5, width: rect.width, height: height + 1), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private var nestedDrawn: (cell: NestedCell, width: CGFloat, text: NSAttributedString)?

    /// The value in short on one line for this width (`NestedFormatter.summary`): written for about as
    /// many characters as fit, and again for fewer when it came out too wide, so that it ends at an
    /// element with its closing bracket instead of being cut by the cell's edge. Kept until the cell
    /// shows something else or changes its width.
    private func nestedText(_ cell: NestedCell, width: CGFloat) -> NSAttributedString {
        if let drawn = nestedDrawn, drawn.cell == cell, drawn.width == width { return drawn.text }
        var budget = min(CellText.cellLimit, max(8, Int(width / 6.4)))
        var text = NestedPalette.attributed(NestedFormatter.standard.summary(cell.value, budget: budget), font: ResultGridViewController.cellFont, paragraph: Self.left)
        for _ in 0..<3 {
            let measured = text.size().width
            guard measured > width, budget > 8 else { break }
            budget = max(8, min(budget - 1, Int(CGFloat(budget) * width / measured)))
            text = NestedPalette.attributed(NestedFormatter.standard.summary(cell.value, budget: budget), font: ResultGridViewController.cellFont, paragraph: Self.left)
        }
        nestedDrawn = (cell, width, text)
        return text
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, paragraph: NSParagraphStyle, in rect: NSRect) {
        let height = ceil(font.ascender - font.descender)
        let line = NSRect(x: rect.minX, y: rect.midY - height / 2 - 0.5, width: rect.width, height: height + 1)
        (text as NSString).draw(with: line, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
    }

    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func accessibilityHelp() -> String? {
        if case .geometry = content { return disclosure.map { $0 ? "Hide the map" : "Show on a map" } }
        return disclosure.map { $0 ? "Collapse" : "Expand" }
    }
    override func accessibilityPerformPress() -> Bool { press(line: 0) }

    private func press(line: Int) -> Bool {
        guard isBranch(line), let table = enclosingScrollView?.documentView as? GridTableView, let grid = table.grid else { return false }
        grid.mouseDown(row: table.row(for: self), tableColumn: table.column(for: self), child: line > 0 ? line - 1 : nil, extending: false)
        return grid.toggleFocusedExpansion()
    }
    override func accessibilityChildren() -> [Any]? {
        guard !lines.isEmpty else { return super.accessibilityChildren() }
        return children(in: visibleRect).map { index in
            let node = lines[index]
            let element = TreeElement()
            element.setAccessibilityParent(self)
            element.setAccessibilityRole(node.hasChildren ? .disclosureTriangle : node.isMore ? .button : .staticText)
            element.setAccessibilityLabel(node.text.plainText)
            if node.hasChildren { element.setAccessibilityExpanded(node.isExpanded) }
            if let window { element.setAccessibilityFrame(window.convertToScreen(convert(lineRect(index + 1), to: nil))) }
            let id = node.id
            element.press = { [weak self] in
                guard let self, lines.indices.contains(index), lines[index].id == id else { return false }
                return press(line: index + 1)
            }
            return element
        }
    }

    private final class TreeElement: NSAccessibilityElement {
        var press: (() -> Bool)?
        override func accessibilityPerformPress() -> Bool { press?() ?? false }
    }

    // (The room behind the last column is no cell to anybody.)
    override func isAccessibilityElement() -> Bool { content != .filler }
    override func isAccessibilitySelected() -> Bool { isSelected }
    override func accessibilityValue() -> Any? {
        if let treeHeader { return treeHeader }
        switch content {
        case .loading: return "loading"
        case .null: return "NULL"
        case .text(let text), .gutter(let text): return text
        case .nested(let cell): return NestedFormatter.standard.oneLine(cell.value, budget: 200).plainText
        case .geometry(let cell): return cell.content.spoken
        case .geometryPending(let text): return text
        case .filler: return ""
        }
    }
}

/// A column header: the name, the type under it in the secondary colour, and the sort arrow.
final class GridHeaderCell: NSTableHeaderCell {
    private let name: String
    private let typeName: String
    var indicator = SortState.Indicator.none
    var isPreview = false
    var isFiller = false
    private static let nameFont = NSFont.systemFont(ofSize: 12, weight: .semibold)
    private static let typeFont = NSFont.monospacedSystemFont(ofSize: 9.5, weight: .regular)

    init(name: String, type: String, alignment: NSTextAlignment) {
        self.name = name
        typeName = type
        super.init(textCell: name)
        self.alignment = alignment
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat {
        let nameWidth = (name as NSString).size(withAttributes: [.font: Self.nameFont]).width
        let typeWidth = (typeName as NSString).size(withAttributes: [.font: Self.typeFont]).width
        return ceil(max(nameWidth, typeWidth)) + 30
    }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        if isPreview {
            NSColor.controlAccentColor.withAlphaComponent(0.07).setFill()
            cellFrame.fill(using: .sourceOver)
        }
        if isFiller { return }
        // The divider at the right edge.
        NSColor.separatorColor.withAlphaComponent(0.5).setFill()
        NSRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 6, width: 1, height: cellFrame.height - 12).fill()
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        var inner = cellFrame.insetBy(dx: 7, dy: 0)
        if indicator != .none {
            let symbol = WorkbenchTheme.symbol(indicator == .ascending ? "chevron.up" : "chevron.down", indicator == .ascending ? "sorted ascending" : "sorted descending", size: 9, weight: .bold)
            let size = symbol.size
            let rect = NSRect(x: alignment == .right ? inner.minX : inner.maxX - size.width, y: cellFrame.minY + 9, width: size.width, height: size.height)
            let tinted = WorkbenchTheme.tinted(symbol, .controlAccentColor)
            tinted.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            if alignment == .right { inner.origin.x += size.width + 4 }
            inner.size.width -= size.width + 4
        }
        (name as NSString).draw(with: NSRect(x: inner.minX, y: cellFrame.minY + 4, width: inner.width, height: 16), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: Self.nameFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        (typeName as NSString).draw(with: NSRect(x: inner.minX, y: cellFrame.minY + 20, width: inner.width, height: 12), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                attributes: [.font: Self.typeFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: style])
    }
}

/// A nested value in a cell. Two are the same when they are at the same place of the same
/// content (`token`): the values themselves, which may be large, are not compared.
struct NestedCell: Equatable {
    let row: Int
    let column: Int
    let token: Int
    let value: NestedValue

    static func == (a: NestedCell, b: NestedCell) -> Bool {
        a.row == b.row && a.column == b.column && a.token == b.token
    }
}

/// A geometry in a cell, with what it shows of it. Two are the same when they are at the same
/// place of the same content, as nested values are.
struct GeometryCell: Equatable {
    let row: Int
    let column: Int
    let token: Int
    let content: GeometryCellContent

    static func == (a: GeometryCell, b: GeometryCell) -> Bool {
        a.row == b.row && a.column == b.column && a.token == b.token
    }
}
