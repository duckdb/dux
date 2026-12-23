// The Sheet side of a window: the formula bar, the grid (SheetCanvasView.swift) with the text
// field a cell is edited in, and the line below with the table's name, what was just done and
// the numbers of the selection. What is typed goes to `SheetModel`, which writes it to the table.
import AppKit
import DuckDBEngine
import Workbench

/// The field a cell is typed into, over the cell.
final class SheetCellField: NSTextField {
    /// The text stands where the grid draws it, so that nothing moves when a cell is opened.
    private final class Cell: NSTextFieldCell {
        private func placed(_ rect: NSRect) -> NSRect {
            let height = min(rect.height, ceil(cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 1000)).height))
            return NSRect(x: rect.minX + 5, y: rect.minY + floor((rect.height - height) / 2), width: max(0, rect.width - 8), height: height)
        }
        override func drawingRect(forBounds rect: NSRect) -> NSRect { super.drawingRect(forBounds: placed(rect)) }
        override func edit(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, event: NSEvent?) {
            super.edit(withFrame: placed(rect), in: view, editor: editor, delegate: delegate, event: event)
        }
        override func select(withFrame rect: NSRect, in view: NSView, editor: NSText, delegate: Any?, start: Int, length: Int) {
            super.select(withFrame: placed(rect), in: view, editor: editor, delegate: delegate, start: start, length: length)
        }
    }

    override class var cellClass: AnyClass? {
        get { Cell.self }
        set {}
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        super.draw(dirtyRect)
    }
}

@MainActor
final class SheetViewController: NSViewController, NSTextFieldDelegate, SheetCanvasDelegate, NSMenuItemValidation, NSMenuDelegate {
    let windowModel: DatabaseWindowModel
    var model: SheetModel { windowModel.sheet }
    let canvas: SheetCanvasView
    /// (A check has one of its own: it must not take what somebody has copied.)
    var pasteboard = NSPasteboard.general
    private func beep() { if NSApp.isActive { NSSound.beep() } }
    /// A statement goes to the SQL editor.
    var onOpenInEditor: (String) -> Void = { _ in }

    private let scroll = NSScrollView()
    private let document = SheetDocumentView()
    private let nameBox = NSTextField()
    private let bar = NSTextField()
    private let cellField = SheetCellField()
    private let tables = NSPopUpButton(frame: .zero, pullsDown: false)
    private let message = WorkbenchTheme.label(size: 11, color: .secondaryLabelColor)
    private let numbers = WorkbenchTheme.label(size: 11, color: .secondaryLabelColor)
    private let spinner = NSProgressIndicator()
    private let log = NSButton()
    private let empty = NSStackView()
    private let emptyText = WorkbenchTheme.label(size: 13, color: .secondaryLabelColor)
    private let emptyButtons = NSStackView()

    /// The cell that is being typed into (a row of the view).
    private struct Editing {
        var cell: GridCell
        /// Began by typing: the arrow keys end it, as they do in a spreadsheet.
        var isQuick: Bool
        /// The reference the last click put into the formula.
        var pointed: Range<Int>?
    }
    private var editing: Editing?
    private var shownPath: [String]?
    private var shownColumns: [SheetColumn] = []
    private var hasFitted = false
    private var problem: String?
    /// What the line below the sheet says (for the checks).
    var messageText: String { message.stringValue }
    var numbersText: String { numbers.stringValue }
    private var summaryTask: Task<Void, Never>?
    private var spinnerTask: Task<Void, Never>?
    private var clip: (count: Int, clip: SheetClip)?

    init(model: DatabaseWindowModel) {
        windowModel = model
        canvas = SheetCanvasView(model: model.sheet)
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: views

    override func loadView() {
        let root = FilledView()
        root.fill = .windowBackgroundColor

        nameBox.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        nameBox.alignment = .center
        nameBox.delegate = self
        nameBox.setAccessibilityLabel("Cell")
        nameBox.toolTip = "The selected cell. Type an address (C7, B2:D9, B:B) to go there."
        bar.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        bar.placeholderString = "A value, or a formula like =SUM(B:B)"
        bar.delegate = self
        bar.setAccessibilityLabel("Formula")
        for field in [nameBox, bar] {
            field.bezelStyle = .roundedBezel
            field.lineBreakMode = .byTruncatingTail
            field.cell?.isScrollable = true
            field.cell?.usesSingleLineMode = true
            field.translatesAutoresizingMaskIntoConstraints = false
        }
        let sign = NSImageView(image: WorkbenchTheme.symbol("function", "Formula", size: 12))
        sign.contentTintColor = .secondaryLabelColor
        sign.translatesAutoresizingMaskIntoConstraints = false

        cellField.isBordered = false
        cellField.drawsBackground = true
        cellField.backgroundColor = .textBackgroundColor
        cellField.focusRingType = .none
        cellField.font = SheetCanvasView.cellFont
        cellField.delegate = self
        cellField.cell?.isScrollable = true
        cellField.cell?.usesSingleLineMode = true
        cellField.isHidden = true
        cellField.wantsLayer = true
        cellField.layer?.borderWidth = 2
        cellField.setAccessibilityLabel("Cell value")

        scroll.documentView = document
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentView.postsBoundsChangedNotifications = true
        scroll.contentView.postsFrameChangedNotifications = true
        scroll.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(canvas)
        canvas.addSubview(cellField)
        canvas.scrollView = scroll
        canvas.delegate = self
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(scrolled(_:)), name: name, object: scroll.contentView)
        }

        tables.isBordered = false
        tables.font = .systemFont(ofSize: 11, weight: .medium)
        tables.target = self
        tables.action = #selector(chooseTable(_:))
        tables.menu?.delegate = self
        tables.toolTip = "The table that is open"
        tables.setAccessibilityLabel("Table")
        tables.translatesAutoresizingMaskIntoConstraints = false
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false
        log.image = WorkbenchTheme.symbol("list.bullet.rectangle", "Statements", size: 12)
        log.isBordered = false
        log.contentTintColor = .secondaryLabelColor
        log.target = self
        log.action = #selector(showStatements(_:))
        log.toolTip = "What the sheet has run on the database"
        log.translatesAutoresizingMaskIntoConstraints = false
        numbers.setContentCompressionResistancePriority(.required, for: .horizontal)
        message.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        empty.orientation = .vertical
        empty.spacing = 12
        empty.translatesAutoresizingMaskIntoConstraints = false
        emptyButtons.orientation = .vertical
        emptyButtons.spacing = 6
        emptyText.alignment = .center
        emptyText.maximumNumberOfLines = 4
        emptyText.lineBreakMode = .byWordWrapping
        let picture = NSImageView(image: WorkbenchTheme.symbol("tablecells", "Sheet", size: 34, weight: .light))
        picture.contentTintColor = .tertiaryLabelColor
        for view in [picture, emptyText, emptyButtons] as [NSView] { empty.addArrangedSubview(view) }

        let line = WorkbenchTheme.separator(), below = WorkbenchTheme.separator()
        for view in [nameBox, sign, bar, line, scroll, below, tables, message, numbers, spinner, log, empty] as [NSView] { root.addSubview(view) }
        let guide = root.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            nameBox.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            nameBox.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 8),
            nameBox.widthAnchor.constraint(equalToConstant: 92),
            sign.leadingAnchor.constraint(equalTo: nameBox.trailingAnchor, constant: 8),
            sign.centerYAnchor.constraint(equalTo: nameBox.centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: sign.trailingAnchor, constant: 6),
            bar.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -8),
            bar.centerYAnchor.constraint(equalTo: nameBox.centerYAnchor),
            line.topAnchor.constraint(equalTo: nameBox.bottomAnchor, constant: 6),
            line.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: below.topAnchor),
            below.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            below.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            below.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -26),
            tables.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 6),
            tables.centerYAnchor.constraint(equalTo: root.bottomAnchor, constant: -13),
            tables.widthAnchor.constraint(lessThanOrEqualToConstant: 220),
            spinner.leadingAnchor.constraint(equalTo: tables.trailingAnchor, constant: 6),
            spinner.centerYAnchor.constraint(equalTo: tables.centerYAnchor),
            message.leadingAnchor.constraint(equalTo: spinner.trailingAnchor, constant: 6),
            message.centerYAnchor.constraint(equalTo: tables.centerYAnchor),
            numbers.leadingAnchor.constraint(greaterThanOrEqualTo: message.trailingAnchor, constant: 12),
            numbers.trailingAnchor.constraint(equalTo: log.leadingAnchor, constant: -10),
            numbers.centerYAnchor.constraint(equalTo: tables.centerYAnchor),
            log.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            log.centerYAnchor.constraint(equalTo: tables.centerYAnchor),
            empty.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: root.centerYAnchor),
            empty.widthAnchor.constraint(lessThanOrEqualToConstant: 460),
        ])
        view = root
        model.onChange = { [weak self] in self?.modelChanged() }
        modelChanged()
    }

    @objc private func scrolled(_ notification: Notification) { layOut() }

    override func viewDidLayout() {
        super.viewDidLayout()
        layOut()
    }

    /// The grid lies over what is visible of the document.
    private func layOut() {
        let size = canvas.sheetSize, clip = scroll.contentView.bounds
        let wanted = NSSize(width: max(size.width, clip.width), height: max(size.height, clip.height))
        if document.frame.size != wanted { document.setFrameSize(wanted) }
        if canvas.frame != clip { canvas.frame = clip; canvas.window?.invalidateCursorRects(for: canvas) }
        canvas.needsDisplay = true
        if let editing { place(editing.cell) }
        model.show(rows: canvas.visibleRows)
    }

    // MARK: showing

    /// The sheet comes to the front: what was changed elsewhere meanwhile is read again.
    func comesToFront() {
        showTable()
        if !openFirst() { model.refresh() }
        modelChanged()
    }

    /// Without a table yet: the one that was up when the window was closed, or the only one there is.
    private func openFirst() -> Bool {
        guard model.target == nil, model.state == .closed else { return false }
        let some = TableSummaryTarget.all(in: windowModel.catalog, limit: 2)
        guard let first = model.lastPath.flatMap({ TableSummaryTarget.find($0, in: windowModel.catalog) }) ?? (some.count == 1 ? some[0] : nil) else { return false }
        model.open(first)
        return true
    }

    /// The database has other tables, or the same ones with other columns or more rows. (Also called while another mode
    /// is up: a table is opened by itself only when somebody looks.)
    func catalogChanged() {
        guard isViewLoaded else { return }
        showTable()
        if model.state == .closed {
            if !view.isHiddenOrHasHiddenAncestor { _ = openFirst() }
            modelChanged()
        }
    }

    func open(_ target: TableSummaryTarget) {
        guard canvasEndEditing(canvas) else { return }
        // (Behind what was typed just now: that is handed over in a task of its own, and belongs to the table that is open.)
        if canvas.pending.isEmpty { model.open(target) } else { Task { model.open(target) } }
    }

    func focus() { view.window?.makeFirstResponder(canvas) }

    private static let tableSymbol = WorkbenchTheme.symbol("tablecells", "Table", size: 11), viewSymbol = WorkbenchTheme.symbol("eye", "View", size: 11)

    private func item(for target: TableSummaryTarget) -> NSMenuItem {
        let item = NSMenuItem(title: target.qualifiedName.hasPrefix("main.") ? String(target.qualifiedName.dropFirst(5)) : target.qualifiedName, action: nil, keyEquivalent: "")
        item.image = target.kind == .view ? Self.viewSymbol : Self.tableSymbol
        item.representedObject = target.path
        return item
    }

    /// The name of the open table under the grid. The other tables join it when the list is opened (`menuNeedsUpdate`):
    /// there can be thousands, and the catalog comes again after every statement that may have changed it.
    private func showTable() {
        tables.removeAllItems()
        tables.menu?.addItem(model.target.map(item(for:)) ?? NSMenuItem(title: "No Table", action: nil, keyEquivalent: ""))
        tables.selectItem(at: 0)
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === tables.menu else { return }
        showTable()
        guard let shown = menu.items.first else { return }
        var items = TableSummaryTarget.all(in: windowModel.catalog).map(item(for:))
        // (The open one keeps its item, in its place among the others; one the catalog does not have stays on top.)
        let place = items.firstIndex { $0.representedObject as? [String] == model.target?.path }
        if let place { items[place] = shown; menu.removeItem(shown) }
        for item in items { menu.addItem(item) }
        tables.select(shown)
    }

    /// Opens the list as a click does, without showing it; how many tables it has, and the one that is chosen.
    func tableListForChecks() -> (count: Int, chosen: String?) {
        tables.menu.map(menuNeedsUpdate)
        return (tables.numberOfItems, tables.titleOfSelectedItem)
    }

    @objc private func chooseTable(_ sender: Any?) {
        guard let path = tables.selectedItem?.representedObject as? [String], let target = TableSummaryTarget.find(path, in: windowModel.catalog) else { return }
        open(target)
        showTable()     // (what is being typed may have kept the table that was open)
        focus()
    }

    private func modelChanged() {
        guard isViewLoaded else { return }
        let isNew = model.target?.path != shownPath
        if isNew {
            shownPath = model.target?.path
            shownColumns = []
            hasFitted = false
            endEditing()
            canvas.pending = [:]
            canvas.select(GridSelection(anchor: GridCell(row: 0, column: 0)), reveal: false)
            scroll.contentView.scroll(to: .zero)
            showTable()
        }
        let isReady = model.state == .ready
        if isReady, model.columns != shownColumns || !hasFitted { fitColumns() }
        scroll.isHidden = !isReady
        for view in [nameBox, bar] { view.isEnabled = isReady }
        empty.isHidden = isReady || model.state == .loading
        switch model.state {
        case .failed(let words): emptyText.stringValue = words; emptyButtons.isHidden = true
        case .ready, .loading: break
        case .closed:
            let all = TableSummaryTarget.all(in: windowModel.catalog, limit: 10)
            emptyText.stringValue = all.isEmpty ? "This database has no tables yet. Create one in the SQL editor, or drop a file on the window." : "Open a table as a sheet: its cells can be changed here, and take formulas."
            emptyButtons.isHidden = false
            emptyButtons.setViews(all.map { target in
                let button = NSButton(title: target.name, target: self, action: #selector(openFromList(_:)))
                button.image = WorkbenchTheme.symbol(target.kind == .view ? "eye" : "tablecells", "", size: 11)
                button.imagePosition = .imageLeading
                button.identifier = NSUserInterfaceItemIdentifier(target.path.joined(separator: "\u{1}"))
                return button
            }, in: .center)
        }
        showWork()
        showMessage()
        if editing == nil { showSelected() }
        layOut()
    }

    @objc private func openFromList(_ sender: NSButton) {
        guard let path = sender.identifier?.rawValue.components(separatedBy: "\u{1}"), let target = TableSummaryTarget.find(path, in: windowModel.catalog) else { return }
        open(target)
        focus()
    }

    /// The widths of the columns: by their first rows, once those are here; a width a person gave stays.
    private func fitColumns() {
        var widths = canvas.widthOfColumns
        let old = shownColumns
        let isRead = model.rowCount == 0 || { if case .loading = model.cell(row: 0, column: 0) { return false } else { return true } }()
        widths = model.columns.enumerated().map { index, column in
            if hasFitted, let before = old.firstIndex(where: { $0.name == column.name }), canvas.widthOfColumns.indices.contains(before) { return canvas.widthOfColumns[before] }
            if hasFitted, old.count == model.columns.count, canvas.widthOfColumns.indices.contains(index) { return canvas.widthOfColumns[index] }
            return SheetCanvasView.width(of: index, in: model, rows: 0..<min(60, model.rowCount))
        }
        canvas.setWidths(widths)
        shownColumns = model.columns
        if isRead { hasFitted = true }
    }

    private func showWork() {
        guard model.isWorking else { spinnerTask?.cancel(); spinnerTask = nil; spinner.stopAnimation(nil); return }
        guard spinnerTask == nil else { return }
        spinnerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, !Task.isCancelled, self.model.isWorking else { return }
            self.spinner.startAnimation(nil)
        }
    }

    private func showMessage() {
        let hint = editing.flatMap { _ in FormulaEditing.function(at: caret, in: editedText) }
        message.textColor = problem != nil || model.note?.kind == .problem ? WorkbenchTheme.errorText : .secondaryLabelColor
        if let problem { message.stringValue = problem } else if let hint { message.stringValue = "\(hint.signature)   \(hint.summary)" } else if let note = model.note { message.stringValue = note.text } else if model.state == .ready {
            if let error = model.formulaError(row: canvas.selection.focus.row, column: canvas.selection.focus.column) { message.stringValue = "Not calculated: \(error)"; message.textColor = WorkbenchTheme.errorText } else {
                message.stringValue = Words.rows(model.rowCount) + (model.isCut ? " (the first ones)" : "") + (model.readOnlyReason.map { " — read only: \($0)" } ?? "")
            }
        } else { message.stringValue = "" }
        message.toolTip = message.stringValue
        log.isEnabled = !model.statements.isEmpty
    }

    /// The name box and the formula bar say what is selected.
    private func showSelected() {
        guard model.state == .ready, !model.columns.isEmpty else { nameBox.stringValue = ""; bar.stringValue = ""; return }
        let selection = canvas.selection, cell = selection.anchor
        if view.window?.firstResponder !== nameBox.currentEditor() || nameBox.currentEditor() == nil {
            if selection.isSingleCell { nameBox.stringValue = SheetAddress.cell(row: model.sheetRow(cell.row) ?? cell.row, column: cell.column) } else { nameBox.stringValue = SheetAddress.name(of: selection, rowCount: model.rowCount) }
        }
        if let formula = model.formula(row: cell.row, column: cell.column) { bar.stringValue = formula } else if cell.row < model.rowCount, cell.column < model.columns.count, case .text(let text, _) = model.cell(row: cell.row, column: cell.column) { bar.stringValue = CellText.oneLine(text) } else { bar.stringValue = "" }
        bar.isEditable = model.isEditable
    }

    // MARK: typing

    private var isTypingInBar: Bool { bar.currentEditor() != nil && view.window?.firstResponder === bar.currentEditor() }
    private var activeField: NSTextField { isTypingInBar ? bar : cellField }
    private var editedText: String { activeField.stringValue }
    private var caret: Int { activeField.currentEditor()?.selectedRange.location ?? (editedText as NSString).length }

    func canvas(_ canvas: SheetCanvasView, beginEditing cell: GridCell, with text: String?) {
        guard model.isEditable else {
            problem = model.readOnlyReason
            showMessage()
            beep()
            return
        }
        guard cell.column >= model.columns.count || !model.columns[cell.column].isGenerated else {
            problem = "\(model.columns[cell.column].name) is calculated by the table itself."
            showMessage()
            beep()
            return
        }
        problem = nil
        if let text { beginTyping(cell, text, isQuick: true); return }
        guard cell.row < model.rowCount, cell.column < model.columns.count else { beginTyping(cell, "", isQuick: false); return }
        Task {
            let text = await model.editingText(row: cell.row, column: cell.column)
            guard editing == nil, canvas.selection.anchor == cell else { return }
            beginTyping(cell, text, isQuick: false)
        }
    }

    private func beginTyping(_ cell: GridCell, _ text: String, isQuick: Bool, error: String? = nil) {
        editing = Editing(cell: cell, isQuick: isQuick)
        canvas.isEditing = true
        canvas.select(GridSelection(anchor: cell))
        nameBox.stringValue = SheetAddress.cell(row: model.sheetRow(cell.row) ?? cell.row, column: cell.column)
        cellField.isHidden = false
        cellField.alignment = .left
        place(cell)
        view.window?.makeFirstResponder(cellField)
        // (Typed into the field's editor, not set: what is typed is then undone key by key.)
        if let editor = cellField.currentEditor() as? NSTextView {
            editor.string = ""
            editor.allowsUndo = true
            editor.isAutomaticQuoteSubstitutionEnabled = false
            editor.isAutomaticDashSubstitutionEnabled = false
            editor.isAutomaticTextReplacementEnabled = false
            editor.isAutomaticSpellingCorrectionEnabled = false
            editor.insertText(text, replacementRange: NSRange(location: 0, length: 0))
        } else { cellField.stringValue = text }
        // (After the text: a change to it takes back what was said about the one before.)
        problem = error
        textChanged()
    }

    /// The field grows with its text, to the right edge of the grid at most.
    private func place(_ cell: GridCell) {
        var rect = canvas.rect(ofRow: cell.row, column: cell.column)
        let needed = ceil((cellField.stringValue as NSString).size(withAttributes: [.font: cellField.font!]).width) + 24
        rect.size.width = min(max(rect.width, needed), max(rect.width, canvas.bounds.width - rect.minX - 4))
        cellField.frame = NSRect(x: rect.minX - 1, y: rect.minY + 1, width: rect.width + 1, height: rect.height - 1)
        cellField.layer?.borderColor = (problem == nil ? NSColor.controlAccentColor : NSColor.systemRed).cgColor
        cellField.isHidden = rect.minY < SheetCanvasView.headerHeight - 4 || rect.minX < canvas.gutterWidth - 4
    }

    private static let colors: [NSColor] = [.systemBlue, .systemGreen, .systemPurple, .systemOrange, .systemPink, .systemTeal]

    /// The other field follows, and the cells the formula names are marked in it and in the grid.
    private func textChanged() {
        guard let editing else { return }
        let text = editedText
        if isTypingInBar { cellField.stringValue = text } else { bar.stringValue = text }
        place(editing.cell)
        let own = editing.cell.row < model.rowCount ? model.sheetRow(editing.cell.row) ?? editing.cell.row : model.rowCount
        let mentions = FormulaEditing.mentions(in: text, columnNames: model.columns.map(\.name), row: own)
        canvas.outlines = mentions.enumerated().compactMap { index, mention in
            let color = Self.colors[index % Self.colors.count]
            // (While the sheet is sorted, rows that follow each other in a formula do not on screen.)
            if model.sort != nil, let rows = mention.rows { return rows == own...own ? .init(rect: (mention.columns, editing.cell.row...editing.cell.row), color: color) : nil }
            return .init(rect: (mention.columns, mention.rows), color: color)
        }
        if let editor = activeField.currentEditor() as? NSTextView, let storage = editor.textStorage, !editor.hasMarkedText() {
            storage.addAttribute(.foregroundColor, value: NSColor.textColor, range: NSRange(location: 0, length: storage.length))
            for (index, mention) in mentions.enumerated() where mention.range.upperBound <= storage.length {
                storage.addAttribute(.foregroundColor, value: Self.colors[index % Self.colors.count], range: NSRange(mention.range))
            }
        }
        showMessage()
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field !== nameBox else { return }
        if editing == nil, field === bar { startInBar() }
        problem = nil
        editing?.pointed = nil
        textChanged()
    }

    private func startInBar() {
        editing = Editing(cell: canvas.selection.anchor, isQuick: false)
        canvas.isEditing = true
        cellField.isHidden = false
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        // The bar was left for something else than the sheet (a click into the sidebar): what was typed is entered.
        guard let field = notification.object as? NSTextField, field !== nameBox, editing != nil, !isMovingFocus else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.editing != nil, !self.isTypingInBar, self.cellField.currentEditor() == nil else { return }
            _ = self.commit(move: nil)
        }
    }
    private var isMovingFocus = false

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if control === nameBox {
            guard selector == #selector(NSResponder.insertNewline(_:)) else {
                if selector == #selector(NSResponder.cancelOperation(_:)) { focus(); showSelected(); return true }
                return false
            }
            if let new = SheetAddress.selection(nameBox.stringValue, rowCount: model.rowCount, columnCount: model.columns.count) { focus(); canvas.select(new) } else { beep(); focus() }
            showSelected()
            return true
        }
        if editing == nil {
            if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSResponder.insertNewline(_:)) { focus(); showSelected(); return true }
            return false
        }
        let isQuick = editing?.isQuick == true && !FormulaEditing.isFormula(editedText)
        switch selector {
        case #selector(NSResponder.insertNewline(_:)): _ = commit(move: (NSApp.currentEvent?.modifierFlags.contains(.shift) == true ? -1 : 1, 0))
        case #selector(NSResponder.insertTab(_:)): _ = commit(move: (0, 1))
        case #selector(NSResponder.insertBacktab(_:)): _ = commit(move: (0, -1))
        case #selector(NSResponder.cancelOperation(_:)): cancel()
        case #selector(NSResponder.moveUp(_:)) where isQuick: _ = commit(move: (-1, 0))
        case #selector(NSResponder.moveDown(_:)) where isQuick: _ = commit(move: (1, 0))
        case #selector(NSResponder.moveLeft(_:)) where isQuick: _ = commit(move: (0, -1))
        case #selector(NSResponder.moveRight(_:)) where isQuick: _ = commit(move: (0, 1))
        default: return false
        }
        return true
    }

    private func cancel() {
        problem = nil
        endEditing()
        focus()
        showSelected()
        showMessage()
    }

    private func endEditing() {
        guard editing != nil else { return }
        isMovingFocus = true
        editing = nil
        cellField.abortEditing()
        if isTypingInBar { bar.abortEditing() }
        cellField.isHidden = true
        canvas.isEditing = false
        canvas.outlines = []
        isMovingFocus = false
    }

    /// Enters what was typed and goes on to the next cell. The cell shows the text until the table has it; what
    /// DuckDB does not take opens the cell again. False when the formula has a mistake: the cursor goes there.
    private func commit(move: (rows: Int, columns: Int)?) -> Bool {
        guard let editing else { return true }
        let cell = editing.cell, text = FormulaEditing.closed(editedText)
        if let complaint = model.complaint(about: text, row: cell.row, column: cell.column) {
            problem = complaint.message
            if let range = complaint.range, let editor = activeField.currentEditor(), range.upperBound <= (editor.string as NSString).length { editor.selectedRange = NSRange(range) }
            place(cell)
            showMessage()
            return false
        }
        problem = nil
        endEditing()
        focus()
        if let move { canvas.select(GridSelection(anchor: cell).moved(rows: move.rows, columns: move.columns, extending: false, rowCount: model.rowCount + 1, columnCount: model.columns.count + 1)) }
        // (A cell that was opened and left as it was is not written.)
        if text == (model.formula(row: cell.row, column: cell.column) ?? shownText(cell)) { showSelected(); showMessage(); return true }
        canvas.pending[cell] = text
        let next = canvas.selection, layout = model.layout
        Task {
            // (The places as they are on screen now: rows that move before this is begun are told as those that move after.)
            let error = layout == model.layout ? await model.enter(text, row: cell.row, column: cell.column) : SheetModel.hasMoved
            canvas.pending[cell] = nil
            modelChanged()
            // From the last line there was nowhere to go until it had become a row (and the same for a new column).
            if error == nil, let move, self.editing == nil, canvas.selection == next, next.anchor == cell {
                canvas.select(next.moved(rows: move.rows, columns: move.columns, extending: false, rowCount: model.rowCount + 1, columnCount: model.columns.count + 1))
            }
            guard let error else { return }
            beep()
            if self.editing == nil { beginTyping(cell, text, isQuick: false, error: error.message) } else { problem = "\(SheetAddress.cell(row: cell.row, column: cell.column)): \(error.message)" }
            showMessage()
        }
        return true
    }

    private func shownText(_ cell: GridCell) -> String? {
        guard cell.row < model.rowCount, cell.column < model.columns.count else { return "" }
        switch model.cell(row: cell.row, column: cell.column) {
        case .empty: return ""
        case .text(let text, false): return text
        default: return nil
        }
    }

    func canvasEndEditing(_ canvas: SheetCanvasView) -> Bool { commit(move: nil) }

    func canvas(_ canvas: SheetCanvasView, pointAt selection: GridSelection) -> Bool {
        guard let editing, FormulaEditing.isFormula(editedText) else { return false }
        func row(_ row: Int) -> Int { model.sheetRow(row) ?? row }
        var name = SheetAddress.name(of: selection, rowCount: model.rowCount)
        if model.sort != nil, selection.rows.count < model.rowCount || model.rowCount == 1 { name = SheetAddress.cell(row: row(selection.anchor.row), column: selection.anchor.column) }
        guard let new = FormulaEditing.pointing(at: name, in: editedText, caret: caret, pointed: editing.pointed) else { return false }
        let field = activeField
        if let editor = field.currentEditor() as? NSTextView {
            editor.string = new.text
            editor.selectedRange = NSRange(location: new.pointed.upperBound, length: 0)
            field.stringValue = new.text
            editor.selectedRange = NSRange(location: new.pointed.upperBound, length: 0)
        }
        self.editing?.pointed = new.pointed
        textChanged()
        return true
    }

    // MARK: the grid's wishes

    func canvasSelectionDidChange(_ canvas: SheetCanvasView) {
        if editing == nil { problem = nil; showSelected() }
        showMessage()
        summaryTask?.cancel()
        let selection = canvas.selection
        guard !selection.isSingleCell else { numbers.stringValue = ""; return }
        summaryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self, !Task.isCancelled else { return }
            let text = await self.model.summary(of: selection)
            guard !Task.isCancelled, self.canvas.selection == selection else { return }
            self.numbers.stringValue = text ?? ""
        }
    }

    func canvas(_ canvas: SheetCanvasView, sortBy column: Int) {
        let ascending = model.sort?.column == column ? model.sort?.ascending == false : true
        Task { await model.sort(by: SortKey(column: column, ascending: ascending)) }
    }

    /// Runs an edit and says what was wrong with it.
    private func run(anywhere isAnywhere: Bool = false, _ edit: @escaping @MainActor () async -> FormulaError?) {
        problem = nil
        let layout = model.layout
        Task {
            let error = isAnywhere || layout == model.layout ? await edit() : SheetModel.hasMoved
            problem = error?.message
            if error != nil { beep() }
            modelChanged()
            canvasSelectionDidChange(canvas)
            if let error { problem = error.message; showMessage() }
        }
    }

    func canvas(_ canvas: SheetCanvasView, fillFrom: GridSelection, to: GridSelection) {
        run { [self] in
            let error = await model.fill(from: fillFrom, to: to)
            if error == nil { canvas.select(to, reveal: false) }
            return error
        }
    }

    func canvas(_ canvas: SheetCanvasView, perform command: SheetCommand) {
        // (Nothing, when only the line for a new row is selected.)
        let selection = canvas.selection.inside(rowCount: model.rowCount, columnCount: model.columns.count)
        switch command {
        case .undo: run(anywhere: true) { [self] in await model.undo() }
        case .redo: run(anywhere: true) { [self] in await model.redo() }
        case .addRow: addRow(nil)
        case .selectAll: if let all = GridSelection.all(rowCount: model.rowCount, columnCount: model.columns.count) { canvas.select(all, reveal: false) }
        case .clear: if let selection { run { [self] in await model.clear(selection) } }
        case .fillDown: if let selection { run { [self] in await model.fillDown(selection) } }
        case .fillRight: if let selection { run { [self] in await model.fillRight(selection) } }
        case .copy, .cut:
            guard let selection else { return }
            run { [self] in
                switch await model.copy(selection) {
                case .failure(let error): return error
                case .success(let copied):
                    pasteboard.clearContents()
                    pasteboard.setString(copied.text, forType: .string)
                    clip = (pasteboard.changeCount, copied)
                    return command == .cut ? await model.clear(selection) : nil
                }
            }
        case .paste:
            guard let text = pasteboard.string(forType: .string) else { beep(); return }
            // What was copied here has its formulas with it.
            let pasted = clip.flatMap { $0.count == pasteboard.changeCount ? $0.clip : nil } ?? SheetClip(text: text)
            let target = canvas.selection
            run { [self] in await model.paste(pasted, into: target) }
        }
    }

    // MARK: menus

    func canvas(_ canvas: SheetCanvasView, menuFor target: SheetCanvasView.Hit) -> NSMenu? {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
        }
        let canEdit = model.isEditable
        if case .column(let column) = target {
            menuColumn = column
            add("Sort Ascending", #selector(sortAscending(_:)))
            add("Sort Descending", #selector(sortDescending(_:)))
            if model.sort != nil { add("Back to the Table's Order", #selector(unsort(_:))) }
            menu.addItem(.separator())
            add("Rename Column…", #selector(renameFromMenu(_:)), enabled: canEdit)
            add("Add Column…", #selector(addColumn(_:)), enabled: canEdit)
            add("Delete Column…", #selector(deleteColumn(_:)), enabled: canEdit)
            menu.addItem(.separator())
        }
        add("Cut", #selector(cutCells(_:)), enabled: canEdit)
        add("Copy", #selector(copyCells(_:)))
        add("Paste", #selector(pasteCells(_:)), enabled: canEdit)
        add("Clear", #selector(clearCells(_:)), enabled: canEdit)
        menu.addItem(.separator())
        add("Fill Down", #selector(fillDown(_:)), enabled: canEdit && canvas.selection.rows.count > 1)
        add("Fill Right", #selector(fillRight(_:)), enabled: canEdit && canvas.selection.columns.count > 1)
        menu.addItem(.separator())
        add("Add Row", #selector(addRow(_:)), enabled: canEdit)
        add(canvas.selection.rows.count == 1 ? "Delete Row" : "Delete \(Words.rows(canvas.selection.rows.count).capitalized)", #selector(deleteRows(_:)), enabled: canEdit)
        if !model.book.isEmpty {
            menu.addItem(.separator())
            add("Calculate Again", #selector(recalculate(_:)))
        }
        return menu
    }
    private var menuColumn = 0

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool { menuItem.action != nil }

    @objc private func sortAscending(_ sender: Any?) { let column = menuColumn; Task { await model.sort(by: SortKey(column: column, ascending: true)) } }
    @objc private func sortDescending(_ sender: Any?) { let column = menuColumn; Task { await model.sort(by: SortKey(column: column, ascending: false)) } }
    @objc private func unsort(_ sender: Any?) { Task { await model.sort(by: nil) } }
    @objc private func cutCells(_ sender: Any?) { canvas(canvas, perform: .cut) }
    @objc private func copyCells(_ sender: Any?) { canvas(canvas, perform: .copy) }
    @objc private func pasteCells(_ sender: Any?) { canvas(canvas, perform: .paste) }
    @objc private func clearCells(_ sender: Any?) { canvas(canvas, perform: .clear) }
    @objc private func fillDown(_ sender: Any?) { canvas(canvas, perform: .fillDown) }
    @objc private func fillRight(_ sender: Any?) { canvas(canvas, perform: .fillRight) }
    @objc private func recalculate(_ sender: Any?) { run { [self] in await model.recalculate() } }
    @objc private func addRow(_ sender: Any?) {
        run { [self] in
            let error = await model.insertRow()
            if error == nil { canvas.select(GridSelection(anchor: GridCell(row: model.rowCount - 1, column: canvas.selection.anchor.column))) }
            return error
        }
    }
    @objc private func deleteRows(_ sender: Any?) {
        guard let selection = canvas.selection.inside(rowCount: model.rowCount, columnCount: model.columns.count) else { return }
        run { [self] in
            let error = await model.deleteRows(selection.rows)
            if error == nil { canvas.select(GridSelection(anchor: GridCell(row: selection.rows.lowerBound, column: selection.columns.lowerBound))) }
            return error
        }
    }

    // MARK: columns

    func canvas(_ canvas: SheetCanvasView, addColumnAt rect: NSRect) { askForColumn(at: rect) }
    @objc private func addColumn(_ sender: Any?) { askForColumn(at: NSRect(x: canvas.bounds.midX, y: 0, width: 1, height: SheetCanvasView.headerHeight)) }

    private static let types = [("By the Formula", ""), ("Number", "DOUBLE"), ("Whole Number", "BIGINT"), ("Text", "VARCHAR"), ("Date", "DATE"), ("Date and Time", "TIMESTAMP"), ("True or False", "BOOLEAN")]

    private func askForColumn(at rect: NSRect) {
        guard model.isEditable, let window = view.window else { return }
        let alert = NSAlert()
        alert.messageText = "Add a column to \(model.target?.name ?? "the table")"
        alert.informativeText = "With a formula every row has it, for instance =price*quantity."
        let name = NSTextField(frame: NSRect(x: 0, y: 64, width: 280, height: 24)), type = NSPopUpButton(frame: NSRect(x: 0, y: 32, width: 280, height: 26)), formula = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        name.placeholderString = "Name"
        formula.placeholderString = "Formula (optional)"
        for (title, _) in Self.types { type.addItem(withTitle: title) }
        type.selectItem(at: 1)
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 280, height: 90))
        for view in [name, type, formula] as [NSView] { box.addSubview(view) }
        name.nextKeyView = formula
        alert.accessoryView = box
        alert.addButton(withTitle: "Add Column")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            let text = formula.stringValue.trimmingCharacters(in: .whitespaces)
            let chosen = Self.types[max(0, type.indexOfSelectedItem)].1
            let written = text.isEmpty ? nil : text.hasPrefix("=") ? text : "=" + text
            self.run { [self] in
                // (Left at Number with a formula of texts or dates, the formula says the type.)
                await self.model.addColumn(named: name.stringValue, type: written != nil && type.indexOfSelectedItem <= 1 ? nil : chosen.isEmpty ? "DOUBLE" : chosen, formula: written)
            }
        }
    }

    func canvas(_ canvas: SheetCanvasView, renameColumn column: Int) {
        guard model.isEditable, let window = view.window, model.columns.indices.contains(column) else { return }
        let alert = NSAlert()
        alert.messageText = "Rename the column “\(model.columns[column].name)”"
        let name = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        name.stringValue = model.columns[column].name
        alert.accessoryView = name
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = name
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.run { [self] in await self.model.renameColumn(column, to: name.stringValue) }
        }
    }
    @objc private func renameFromMenu(_ sender: Any?) { canvas(canvas, renameColumn: menuColumn) }

    @objc private func deleteColumn(_ sender: Any?) {
        let column = menuColumn
        guard let window = view.window, model.columns.indices.contains(column) else { return }
        let alert = NSAlert()
        alert.messageText = "Delete the column “\(model.columns[column].name)” and everything in it?"
        alert.informativeText = "It is deleted from the table in the database. This cannot be undone."
        alert.addButton(withTitle: "Delete Column").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { [weak self] response in
            guard let self, response == .alertFirstButtonReturn else { return }
            self.run { [self] in await self.model.deleteColumn(column) }
        }
    }

    // MARK: what was run

    @objc private func showStatements(_ sender: Any?) {
        let menu = NSMenu()
        let title = menu.addItem(withTitle: "Open in the SQL Editor", action: nil, keyEquivalent: "")
        title.isEnabled = false
        for statement in model.statements.suffix(15).reversed() {
            let item = menu.addItem(withTitle: CellText.oneLine(statement.sql, limit: 110) + (statement.more > 0 ? "  (and \(Words.count(statement.more)) more)" : ""), action: #selector(openStatement(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = statement.sql
        }
        menu.addItem(.separator())
        let copy = menu.addItem(withTitle: "Copy All Statements", action: #selector(copyStatements(_:)), keyEquivalent: "")
        copy.target = self
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: log.bounds.maxY + 4), in: log)
    }
    @objc private func openStatement(_ sender: NSMenuItem) { if let sql = sender.representedObject as? String { onOpenInEditor(sql + ";") } }
    @objc private func copyStatements(_ sender: Any?) {
        pasteboard.clearContents()
        pasteboard.setString(model.statements.map { $0.sql + ";" }.joined(separator: "\n"), forType: .string)
    }
}
