// The SQL editor of a query tab, in cells: the Mac app's editor (Sources/DuckDB/Editor) on
// the same parts of Workbench. The text is a `TextCore`; one `SyntaxSnapshot` over it gives
// the colours and the statements; `LiveQueryController` previews the statement under the
// cursor; `CompletionController` makes the list of suggestions; the commands (Return, Tab,
// comments, pairs, renaming, the fix of an error) are `EditorCommands` and `QueryNavigation`.
import DuckDBEngine
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class SQLEditor: QueryEditing {
    public weak var delegate: QueryEditorDelegate?
    public let core = TextCore()
    private let syntax: SQLSyntax
    private var snapshot: SyntaxSnapshot
    private let liveQuery: LiveQueryController
    private let targeting: PreviewTargeting
    private let completions = CompletionController()
    private let formatter: EngineFormatter
    private var ledger = ExecutionLedger()
    private var session: Session?
    private var catalogSource: Catalog?
    private var catalogTask: Task<Void, Never>?
    /// An error of a run, where it is in the text.
    private var runError: (error: SQLError, range: NSRange?)?
    /// The error the live preview found.
    private var previewError: (error: SQLError, statement: StatementSpan)?
    private var pendingNote: String?
    private var commandNote: String?
    private var isSettingText = false
    private var isFormatting = false
    private var lastTyped: String?

    // Where the text is scrolled to, and where it was drawn last.
    private var topLine = 0
    private var leftColumn = 0
    private var textRect = Rect.zero
    private var caretNeedsReveal = true
    public var isFocused = false
    /// Called when the mouse goes down in the text (the window gives the editor the keyboard).
    public var onFocusRequest: (() -> Void)?

    // The find bar.
    private var find: TextField?
    private var findMatches: [NSRange] = []

    public init(syntax: SQLSyntax) {
        self.syntax = syntax
        snapshot = SyntaxSnapshot(source: core.storage, tokens: [], statements: [])
        liveQuery = LiveQueryController(syntax: syntax, scheduler: MainQueueScheduler())
        targeting = PreviewTargeting(syntax: syntax)
        formatter = EngineFormatter(syntax: syntax)
        liveQuery.targetStrategy = targeting
        core.onEdit = { [weak self] edited, delta in self?.textEdited(edited, delta) }
        core.onSelectionChange = { [weak self] in self?.selectionChanged() }
        liveQuery.onStateChange = { [weak self] state in self?.previewChanged(state) }
        liveQuery.onTargetChange = { [weak self] target in
            guard let self else { return }
            self.delegate?.queryEditor(self, previewTargetDidChange: target)
        }
        liveQuery.onActivityChange = { [weak self] _ in self?.noteChanged() }
        liveQuery.explainError = { [weak self] error, request in
            guard let self else { return nil }
            let pending = self.ledger.pending(in: self.snapshot, before: request.statement, reach: 200) { [syntax] in syntax.kind(of: $0) }
            let explained = PreviewErrorExplanation.explain(error, in: request.statement, pending: pending, isRestoring: self.isRestoringSession, syntax: syntax)
            self.pendingNote = explained?.note
            return explained?.note
        }
        liveQuery.onPartUnavailable = { [weak self] target, reason in
            guard let self else { return }
            self.targeting.markUnavailable(target, reason: reason ?? "it cannot be run alone")
            self.commandNote = "\(target.title) cannot be previewed alone" + (reason.map { ": \($0)" } ?? "") + ". Showing the whole query."
            self.targeting.reset()
            self.liveQuery.update(snapshot: self.snapshot, selection: self.core.selectedRange)
        }
        completions.onChange = { TUI.shared.setNeedsDisplay() }
    }

    // MARK: QueryEditing — the text and the selection

    public var text: String {
        get { core.text }
        set {
            guard newValue != core.text else { return }
            isSettingText = true
            core.setText(newValue)
            isSettingText = false
        }
    }

    public var selectedRange: NSRange {
        get { core.selectedRange }
        set { core.select(newValue); caretNeedsReveal = true }
    }

    private func rebuildSnapshot() {
        let tokens = syntax.tokens(in: core.text)
        snapshot = SyntaxSnapshot(source: core.storage, tokens: tokens, statements: SyntaxSnapshot.statements(of: tokens[...], in: core.storage, firstIndex: 0))
    }

    private func textEdited(_ edited: NSRange, _ delta: Int) {
        if isSettingText || snapshot.apply(edited: edited, delta: delta, syntax: syntax) == nil { rebuildSnapshot() }
        targeting.textEdited(range: edited, delta: delta)
        // A mark of a run's error stays until its place is edited.
        if let marked = runError?.range, edited.location <= marked.location + marked.length, edited.location + max(edited.length, edited.length - delta) >= marked.location {
            runError = nil
        } else if let marked = runError?.range, edited.location < marked.location {
            runError?.range = NSRange(location: marked.location + delta, length: marked.length)
        }
        previewError = nil
        pendingNote = nil
        commandNote = nil
        caretNeedsReveal = true
        updateFind()
        liveQuery.update(snapshot: snapshot, selection: core.selectedRange)
        delegate?.queryEditorTextDidChange(self)
        if !isSettingText, !isFormatting {
            let trigger: CompletionController.Trigger
            if let typed = lastTyped { trigger = .typed(typed) } else if delta < 0, edited.length == 0 { trigger = .deleted } else { trigger = .moved }
            lastTyped = nil
            completions.update(snapshot: snapshot, cursor: core.head, trigger: trigger)
        } else {
            completions.dismiss()
        }
        noteChanged()
        TUI.shared.setNeedsDisplay()
    }

    private var selectionBeforeEdit = NSRange(location: 0, length: 0)
    private func selectionChanged() {
        caretNeedsReveal = true
        // (An edit reports the selection as well; the list of suggestions has heard of it already.)
        if snapshot.length == core.length {
            liveQuery.update(snapshot: snapshot, selection: core.selectedRange)
            if lastTyped == nil, completions.isVisible, selectionBeforeEdit != core.selectedRange { completions.update(snapshot: snapshot, cursor: core.head, trigger: .moved) }
        }
        selectionBeforeEdit = core.selectedRange
        TUI.shared.setNeedsDisplay()
    }

    // MARK: QueryEditing — previews

    public var isLivePreviewEnabled: Bool {
        get { liveQuery.isLivePreviewEnabled }
        set { liveQuery.isLivePreviewEnabled = newValue }
    }

    public func attach(session: Session?, catalog: Catalog?) {
        if self.session !== session { ledger.reset() }
        self.session = session
        catalogSource = catalog
        liveQuery.attach(session: session)
        readCatalog()
    }

    private func readCatalog() {
        catalogTask?.cancel()
        guard let source = catalogSource else {
            completions.catalog = .empty
            return
        }
        catalogTask = Task { [weak self] in
            guard let snapshot = try? await source.snapshot(), !Task.isCancelled else { return }
            self?.completions.catalog = CatalogIndex(snapshot)
        }
    }

    public func showRunError(_ error: SQLError?, in statement: StatementSpan?) {
        guard let error else {
            runError = nil
            return
        }
        runError = (error, error.range.map { NSRange($0) })
        // The cursor goes to where the error is.
        if let range = error.range, range.lowerBound <= core.length {
            core.setSelection(anchor: range.lowerBound, head: range.lowerBound)
        }
    }

    public var isRunInFlight: Bool {
        get { liveQuery.isRunInFlight }
        set {
            liveQuery.isRunInFlight = newValue
            if !newValue { completions.forgetPreviews() }
        }
    }

    public func focus() { onFocusRequest?() }

    public var completion: Completion? {
        get { completions.provider }
        set { completions.provider = newValue }
    }

    public func catalogDidChange() {
        readCatalog()
        liveQuery.catalogDidChange()
    }

    public var currentPreviewTarget: PreviewTargetInfo? { liveQuery.target }

    public var previewPolicy: PreviewPolicy {
        get { liveQuery.policy }
        set { liveQuery.policy = newValue }
    }

    public var previewNote: String? { liveQuery.activity ?? commandNote ?? pendingNote ?? liveQuery.state.note }

    private var lastNote: String?
    private func noteChanged() {
        let note = previewNote
        guard note != lastNote else { return }
        lastNote = note
        delegate?.queryEditor(self, previewNoteDidChange: note)
        TUI.shared.setNeedsDisplay()
    }

    public var showsPreviewMarkers = true

    public func noteExecuted(_ statements: [StatementSpan], succeeded: Bool) {
        ledger.record(statements, succeeded: succeeded)
        TUI.shared.setNeedsDisplay()
    }

    public func insert(_ text: String, replacing range: NSRange?) {
        core.breakUndoCoalescing()
        core.replace(range ?? core.selectedRange, with: text)
        core.breakUndoCoalescing()
    }

    public var isRestoringSession = false {
        didSet { if oldValue, !isRestoringSession { liveQuery.catalogDidChange() } }
    }

    public var resultPaneShowsPreview = true

    @discardableResult
    public func selectPreviewTarget(_ target: PreviewTargetInfo) -> Bool {
        let exact = targeting.select(target, in: snapshot, cursor: core.head)
        liveQuery.update(snapshot: snapshot, selection: core.selectedRange)
        return exact
    }

    public var scrollPosition: EditorScrollPosition {
        get { EditorScrollPosition(line: topLine, column: Double(leftColumn)) }
        set {
            topLine = newValue.line
            leftColumn = Int(newValue.column)
            caretNeedsReveal = false
        }
    }

    @discardableResult
    public func previewSelection() -> Bool {
        let range = core.selectedRange
        guard let statement = snapshot.statement(at: range.location),
              let node = targeting.innermost(holding: range.location..<(range.location + range.length), of: statement, in: snapshot), node.unavailable == nil else { return false }
        guard targeting.pin(node, of: statement) else { return false }
        liveQuery.update(snapshot: snapshot, selection: range)
        announceTarget()
        return true
    }

    /// One step in towards the cursor (a CTE, a subquery), or out again.
    @discardableResult
    public func stepPreviewTarget(inwards: Bool) -> Bool {
        guard inwards ? targeting.narrow(at: core.head) : targeting.widen() else { return false }
        liveQuery.update(snapshot: snapshot, selection: core.selectedRange)
        announceTarget()
        return true
    }

    /// Back to the whole query under the cursor. False when that is what is previewed.
    @discardableResult
    public func previewWholeQuery() -> Bool {
        guard targeting.isNarrowed else { return false }
        targeting.reset()
        liveQuery.update(snapshot: snapshot, selection: core.selectedRange)
        announceTarget()
        return true
    }

    private func announceTarget() {
        // The window's pane goes back to the live preview when a part is chosen by hand.
        if !resultPaneShowsPreview { delegate?.queryEditor(self, previewTargetDidChange: liveQuery.target) }
    }

    public var showsHoverDocumentation = true
    public var showsSignatureHelp = true
    public var autoClosesPairs = true

    // MARK: QueryEditing — commands

    public var renamableName: String? { QueryNavigation.symbol(at: core.head, in: snapshot)?.name }

    @discardableResult
    public func rename(to newName: String) -> Bool {
        guard let edit = QueryNavigation.rename(at: core.head, to: newName, in: snapshot) else { return false }
        core.breakUndoCoalescing()
        core.apply(edit)
        return true
    }

    @discardableResult
    public func goToDefinition() -> Bool {
        if let symbol = QueryNavigation.symbol(at: core.head, in: snapshot) {
            core.select(NSRange(symbol.definition))
            return true
        }
        // A table or view of the catalog: the window shows it in the sidebar.
        guard let word = EditorCommands.wordRange(at: core.head, in: snapshot) else { return false }
        let name = core.storage.substring(with: word).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        guard let entry = completions.catalog.table([name]) else { return false }
        delegate?.queryEditor(self, requestsRevealOfTable: entry.table.name, schema: entry.schema, database: entry.database)
        return true
    }

    private var shownError: (error: SQLError, range: NSRange?)? {
        if let runError { return runError }
        if let previewError, pendingNote == nil {
            return (previewError.error, previewError.error.range.map { NSRange($0) })
        }
        return nil
    }

    private var errorFix: (title: String, edit: TextEdit)? {
        guard let shown = shownError, let range = shown.range else { return nil }
        return ErrorFix.fix(message: shown.error.message, marked: range, in: snapshot)
    }

    public var errorFixTitle: String? { errorFix?.title }

    @discardableResult
    public func applyErrorFix() -> Bool {
        guard let fix = errorFix else { return false }
        core.breakUndoCoalescing()
        core.apply(fix.edit)
        return true
    }

    @discardableResult
    public func selectStatement() -> Bool {
        guard let statement = snapshot.statement(at: core.head) else { return false }
        core.select(NSRange(statement.range))
        return true
    }

    public func revealCaret() { caretNeedsReveal = true }

    public var placeholder: String? = "Type a query: results appear as you type. Ctrl+R runs it."
    public var gutterLineCount: Int { core.lines.count }

    @discardableResult
    public func formatSQL(scope: FormatScope) -> Bool {
        guard formatter.isAvailable else {
            commandNote = "Format SQL is not available in this build of DuckDB."
            noteChanged()
            return false
        }
        var statements: [StatementSpan]
        switch scope {
        case .all: statements = snapshot.statements
        case .selectionOrStatement:
            statements = core.hasSelection ? snapshot.statements(touching: core.selectedRange) : (snapshot.statement(at: core.head).map { [$0] } ?? [])
        }
        guard !statements.isEmpty else { return false }
        var result = core.text as NSString
        var untouched = 0
        var caret = core.head
        for statement in statements.reversed() {
            let laidOut: String? = syntax.syntaxError(in: statement.text) == nil ? formatter.format(statement.text, options: formatOptions) : nil
            guard let formatted = laidOut, formatted != statement.text else {
                if syntax.syntaxError(in: statement.text) != nil { untouched += 1 }
                continue
            }
            // The cursor stays in the word it was in.
            if caret >= statement.range.lowerBound, caret <= statement.range.upperBound {
                caret = statement.range.lowerBound + formatter.position(of: caret - statement.range.lowerBound, in: statement.text, after: formatted)
            } else if caret > statement.range.upperBound {
                caret += (formatted as NSString).length - statement.range.count
            }
            result = result.replacingCharacters(in: NSRange(statement.range), with: formatted) as NSString
        }
        commandNote = untouched > 0 ? (untouched == 1 ? "A statement that does not parse was left as it is." : "\(untouched) statements that do not parse were left as they are.") : nil
        noteChanged()
        let new = result as String
        guard new != core.text else { return false }
        isFormatting = true
        core.breakUndoCoalescing()
        core.replace(NSRange(location: 0, length: core.length), with: new, selection: NSRange(location: min(caret, result.length), length: 0))
        core.breakUndoCoalescing()
        isFormatting = false
        return true
    }

    public var autoFormat = AutoFormatMode.asYouType
    public var formatOnPaste = true
    public var formatOptions = SQLFormatOptions.standard

    /// The statement that is being typed is laid out again (the Mac editor's "While typing"):
    /// when a space or a line break ends a word. Nothing but white space and the case of
    /// keywords changes.
    private func formatWhileTyping() {
        let caret = core.head
        guard autoFormat == .asYouType, formatter.isAvailable, !core.hasSelection, let statement = snapshot.statement(at: caret), caret >= statement.range.lowerBound else { return }
        let lower = statement.range.lowerBound
        var upper = statement.range.upperBound
        if caret > upper {
            // Behind the statement, with nothing but white space typed since: still in it.
            let between = core.storage.substring(with: NSRange(location: upper, length: caret - upper))
            guard between.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) else { return }
            upper = caret
        }
        guard upper - lower <= 20_000 else { return }
        let text = core.storage.substring(with: NSRange(location: lower, length: upper - lower))
        guard let live = formatter.formatLive(text, caret: caret - lower, options: formatOptions), live.text != text else { return }
        isFormatting = true
        core.replace(NSRange(location: lower, length: upper - lower), with: live.text, selection: NSRange(location: lower + live.caret, length: 0))
        isFormatting = false
    }

    /// The statement whose semicolon was just typed, laid out as the command does it.
    private func formatFinishedStatement() {
        guard formatter.isAvailable, core.head > 0, let statement = snapshot.statement(at: core.head - 1), statement.range.count < 100_000,
              syntax.syntaxError(in: statement.text) == nil else { return }
        let laidOut: String? = formatter.format(statement.text, options: formatOptions)
        guard let formatted = laidOut, formatted != statement.text else { return }
        isFormatting = true
        let delta = (formatted as NSString).length - statement.range.count
        core.replace(NSRange(statement.range), with: formatted, selection: NSRange(location: core.head + delta, length: 0))
        isFormatting = false
    }

    /// Before a run, when the setting says so.
    public func formatBeforeRun() {
        if autoFormat == .onRun { formatSQL(scope: .selectionOrStatement) }
    }

    // MARK: the live preview's answers

    private func previewChanged(_ state: PreviewState) {
        switch state {
        case .error(let error, let statement):
            previewError = (error, statement)
        case .result(let handle, let statement, _):
            previewError = nil
            pendingNote = nil
            completions.recordPreview(columns: handle.columns, target: liveQuery.target ?? .whole(statement), statement: statement, in: snapshot)
        case .idle, .notPreviewable, .paused:
            previewError = nil
        case .waiting:
            break
        }
        noteChanged()
        delegate?.queryEditor(self, previewDidChange: state)
        TUI.shared.setNeedsDisplay()
    }

    // MARK: keys

    public func key(_ event: KeyEvent) -> Bool {
        if let find { return findKey(event, find) }
        let plain = event.modifiers.isEmpty
        // The list of suggestions takes its keys first.
        if completions.isVisible {
            switch event.code {
            case .up where plain: completions.moveSelection(by: -1); return true
            case .down where plain: completions.moveSelection(by: 1); return true
            case .pageUp where plain: completions.moveSelection(by: -8); return true
            case .pageDown where plain: completions.moveSelection(by: 8); return true
            case .tab where plain: acceptCompletion(); return true
            case .enter where plain:
                if completions.acceptsReturn { acceptCompletion(); return true }
                completions.dismiss()
            case .escape where plain: completions.dismissByHand(); return true
            default: break
            }
        }
        switch event.code {
        case .character(" ") where event.modifiers == .ctrl, .function(5) where plain:
            if completions.isVisible { completions.dismissByHand() } else { completions.update(snapshot: snapshot, cursor: core.head, trigger: .explicit) }
            return true
        case .escape where plain:
            if previewWholeQuery() { return true }
            completions.update(snapshot: snapshot, cursor: core.head, trigger: .explicit)
            return true
        case .enter where plain:
            core.breakUndoCoalescing()
            lastTyped = "\n"
            core.apply(EditorCommands.newline(in: core.storage, selection: core.selectedRange))
            formatWhileTyping()
            return true
        case .tab where plain:
            if !core.hasSelection {
                // To the next stop.
                let column = core.column(of: core.head)
                core.insert(String(repeating: " ", count: EditorCommands.indentWidth - column % EditorCommands.indentWidth))
            } else {
                core.apply(EditorCommands.indent(in: core.storage, selection: core.selectedRange))
            }
            return true
        case .tab where event.modifiers == .shift:
            core.apply(EditorCommands.outdent(in: core.storage, selection: core.selectedRange))
            return true
        case .character("/") where event.modifiers == .ctrl:
            core.breakUndoCoalescing()
            core.apply(EditorCommands.toggleComment(in: core.storage, selection: core.selectedRange))
            return true
        case .down where event.modifiers == .alt, .up where event.modifiers == .alt:
            // To the next or the previous statement.
            if let target = QueryNavigation.statementStart(from: core.head, forward: event.code == .down, in: snapshot) {
                core.setSelection(anchor: target, head: target)
            }
            return true
        case .character("]") where event.modifiers == .ctrl:
            if !stepPreviewTarget(inwards: true) { TUI.shared.beep() }
            return true
        case .backspace where plain:
            if autoClosesPairs, !core.hasSelection, let edit = EditorCommands.deletePair(at: core.head, in: snapshot) {
                core.apply(edit)
            } else {
                core.deleteBackward()
            }
            return true
        default: break
        }
        if let character = event.text {
            type(String(character))
            return true
        }
        if core.handleEditingKey(event, pageRows: max(1, textRect.height - 1)) { return true }
        return false
    }

    private func type(_ typed: String) {
        // A character that ends a word takes the chosen suggestion first.
        if completions.commitsOnPunctuation, let first = typed.unicodeScalars.first, ".,() ;".unicodeScalars.contains(first) {
            acceptCompletion()
        }
        lastTyped = typed
        // A closing bracket that already stands behind the cursor on a line of its own (the
        // layout put it there) is stepped over, as one that stands directly behind it is.
        if autoClosesPairs, !core.hasSelection, [")", "]", "}"].contains(typed) {
            var index = core.head
            while index < core.length, let scalar = UnicodeScalar(core.storage.character(at: index)), CharacterSet.whitespacesAndNewlines.contains(scalar) { index += 1 }
            if index > core.head, index < core.length, core.storage.substring(with: NSRange(location: index, length: 1)) == typed,
               let edit = EditorCommands.pair(typed: typed, selection: NSRange(location: index, length: 0), in: snapshot), edit.replacement.isEmpty {
                lastTyped = nil
                core.setSelection(anchor: index + 1, head: index + 1)
                return
            }
        }
        if autoClosesPairs, let edit = EditorCommands.pair(typed: typed, selection: core.selectedRange, in: snapshot) {
            core.apply(edit)
        } else {
            core.insert(typed)
        }
        // Inside a word nothing is moved; what ends a word lays the statement out.
        if typed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" }) { return }
        if typed == ";" {
            if autoFormat == .asYouType || autoFormat == .onStatementEnd { formatFinishedStatement() }
        } else {
            formatWhileTyping()
        }
    }

    private func acceptCompletion() {
        guard let edit = completions.accept(cursor: core.head, in: core.storage) else { return }
        core.breakUndoCoalescing()
        core.apply(edit)
        core.breakUndoCoalescing()
    }

    public func paste(_ text: String) {
        if let find {
            find.paste(text)
            updateFind()
            return
        }
        core.breakUndoCoalescing()
        var pasted = text
        // Whole statements that are pasted are laid out.
        if formatOnPaste, formatter.isAvailable, pasted.utf16.count < 100_000, pasted.contains(";") || snapshot.statement(at: core.head) == nil,
           syntax.syntaxError(in: pasted) == nil {
            let formatted: SQLFormatResult = formatter.format(pasted, options: formatOptions)
            if formatted.untouched == 0 { pasted = formatted.text }
        }
        core.insert(pasted)
        core.breakUndoCoalescing()
    }

    // MARK: Edit menu

    public func copy() {
        guard core.hasSelection else { return }
        TUI.shared.copy(core.selectedText)
    }

    public func cut() {
        guard core.hasSelection else { return }
        TUI.shared.copy(core.selectedText)
        core.insert("")
    }

    public func pasteClipboard() { paste(TUI.shared.clipboard) }
    public func undo() { if !core.undo() { TUI.shared.beep() } }
    public func redo() { if !core.redo() { TUI.shared.beep() } }
    public func selectAll() { core.selectAll() }
    public var hasSelection: Bool { core.hasSelection }

    // MARK: find

    public func showFind() {
        let field = TextField(core.hasSelection && !core.selectedText.contains("\n") ? core.selectedText : "", placeholder: "Find")
        field.core.selectAll()
        find = field
        updateFind()
    }

    public var isFinding: Bool { find != nil }

    private func updateFind() {
        findMatches = []
        guard let needle = find?.text, !needle.isEmpty else { return }
        var search = NSRange(location: 0, length: core.length)
        while search.length > 0, findMatches.count < 5000 {
            let found = core.storage.range(of: needle, options: .caseInsensitive, range: search)
            guard found.location != NSNotFound, found.length > 0 else { break }
            findMatches.append(found)
            search = NSRange(location: found.location + found.length, length: core.length - found.location - found.length)
        }
    }

    public func findNext(backwards: Bool = false) {
        guard !findMatches.isEmpty else {
            if find != nil { TUI.shared.beep() }
            return
        }
        let position = core.selectedRange
        let next: NSRange
        if backwards {
            next = findMatches.last { $0.location < position.location } ?? findMatches[findMatches.count - 1]
        } else {
            next = findMatches.first { $0.location >= position.location + max(1, position.length) } ?? findMatches[0]
        }
        core.select(next)
    }

    private func findKey(_ event: KeyEvent, _ field: TextField) -> Bool {
        switch event.code {
        case .escape:
            find = nil
            findMatches = []
        case .enter:
            findNext(backwards: event.modifiers.contains(.shift))
        case .down: findNext()
        case .up: findNext(backwards: true)
        default:
            let before = field.text
            _ = field.key(event)
            if field.text != before {
                updateFind()
                // To the first match from where the cursor is.
                if let first = findMatches.first(where: { $0.location >= core.selectedRange.location }) ?? findMatches.first { core.select(first) }
            }
        }
        return true
    }

    // MARK: drawing

    private var gutterWidth: Int { max(3, String(core.lines.count).count + 1) + 2 }

    /// The line of crumbs under the text: what the live preview is of, and what it has to say.
    private func drawCrumbs(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        let style = Style(fg: theme.secondary, bg: theme.chrome)
        canvas.fill(rect, style)
        let position = "Ln \(core.lines.line(at: core.head) + 1), Col \(core.column(of: core.head) + 1) "
        canvas.putRight(position, right: rect.maxX, y: rect.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
        let room = rect.width - TextWidth.of(position) - 2
        var x = rect.x + 1
        let label = PreviewCrumbLabel(isLive: isLivePreviewEnabled, paneShowsPreview: resultPaneShowsPreview)
        x += canvas.put(label.leadIn, x: x, y: rect.y, style: style)
        if label.showsCrumbs {
            let crumbs = targeting.crumbs(at: core.head)
            let current = liveQuery.target
            for (index, crumb) in crumbs.enumerated() {
                x += canvas.put(index == 0 ? " " : " › ", x: x, y: rect.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
                let isCurrent = current.map { $0.kind == crumb.kind && $0.range == crumb.range } ?? false
                let crumbStyle = crumb.unavailable != nil ? Style(fg: theme.tertiary, bg: theme.chrome)
                    : isCurrent && label.emphasisesCurrent ? Style(fg: theme.text, bg: theme.chrome, .bold) : Style(fg: theme.accent, bg: theme.chrome)
                let width = canvas.put(crumb.title, x: x, y: rect.y, style: crumbStyle)
                if crumb.unavailable == nil {
                    canvas.onClick(Rect(x: x, y: rect.y, width: width, height: 1)) { [weak self] in
                        guard let self else { return }
                        if crumb.isWholeStatement { self.targeting.reset() } else { self.targeting.select(crumb, in: self.snapshot, cursor: self.core.head) }
                        self.liveQuery.update(snapshot: self.snapshot, selection: self.core.selectedRange)
                        self.delegate?.queryEditor(self, previewTargetDidChange: self.liveQuery.target)
                    }
                }
                x += width
            }
        }
        if let shown = shownError, x + 4 < rect.x + room {
            // An error is said here in as many words as fit (beside its line there is room for few).
            let words = ([shown.error.type.isEmpty ? "Error" : shown.error.type + " Error"] + shown.error.message.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) })
                .filter { !$0.isEmpty && !$0.hasPrefix("LINE ") && !$0.allSatisfy({ $0 == "^" || $0 == " " }) }
            let text = words.prefix(1).joined() + ": " + words.dropFirst().joined(separator: " ")
            x += canvas.put("  ✗ ", x: x, y: rect.y, style: Style(fg: theme.error, bg: theme.chrome))
            canvas.put(TextWidth.truncated(text, to: rect.x + room - x), x: x, y: rect.y, style: Style(fg: theme.error, bg: theme.chrome))
        } else if let note = previewNote, x + 4 < rect.x + room {
            x += canvas.put("  ·  ", x: x, y: rect.y, style: Style(fg: theme.tertiary, bg: theme.chrome))
            canvas.put(TextWidth.truncated(KeyWords.forTerminal(note), to: rect.x + room - x), x: x, y: rect.y, style: style)
        }
    }

    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme) {
        guard rect.height > 0, rect.width > 0 else { return }
        var area = rect
        let crumbs = area.takeBottom(area.height > 2 ? 1 : 0)
        var findRect = Rect.zero
        if find != nil, area.height > 2 { findRect = area.takeBottom(1) }
        let gutter = area.takeLeft(min(gutterWidth, area.width / 2))
        textRect = area
        let codeStyle = theme.codeStyle
        canvas.fill(area, codeStyle)
        canvas.fill(gutter, Style(fg: theme.tertiary, bg: theme.code))

        // Keep the cursor in view.
        let caretLine = core.lines.line(at: core.head)
        let caretColumn = core.column(of: core.head)
        if caretNeedsReveal, area.height > 0, area.width > 0 {
            if caretLine < topLine { topLine = caretLine }
            if caretLine >= topLine + area.height { topLine = caretLine - area.height + 1 }
            // (Not scrolled sideways while the cursor is in what the first columns show.)
            if caretColumn < area.width - 1 { leftColumn = 0 } else if caretColumn < leftColumn { leftColumn = max(0, caretColumn - 4) }
            if caretColumn >= leftColumn + area.width { leftColumn = caretColumn - area.width + 1 }
            caretNeedsReveal = false
        }
        topLine = max(0, min(topLine, max(0, core.lines.count - 1)))

        // The statements that were run, and the ones that wait to be: marks in the gutter.
        var marks: [Int: Character] = [:]
        if snapshot.statements.count <= 400 {
            let pending = Set(ledger.pending(in: snapshot, reach: 400) { [syntax] in syntax.kind(of: $0) }.map(\.index))
            for statement in snapshot.statements {
                let line = core.lines.line(at: statement.range.lowerBound)
                if ledger.wasExecuted(statement) { marks[line] = "✓" } else if pending.contains(statement.index) { marks[line] = "●" }
            }
        }
        let currentStatement = snapshot.statement(at: core.head)
        let selection = core.selectedRange
        let error = shownError
        let pair = isFocused ? EditorCommands.matchingPair(at: core.head, in: snapshot) : nil
        let clip = canvas.clipped(to: area)

        if core.isEmpty, let placeholder {
            clip.put(placeholder, x: area.x, y: area.y, style: Style(fg: theme.tertiary, bg: theme.code))
        }
        for row in 0..<area.height {
            let line = topLine + row
            guard line < core.lines.count else { break }
            let y = area.y + row
            let lineStart = core.lines.starts[line]
            let lineEnd = core.lineContentEnd(line)
            // The gutter: the line's number, and the statement's mark.
            let isCurrentLine = line == caretLine
            let number = String(line + 1)
            canvas.put(TextWidth.padded(number, to: gutter.width - 2, trailing: true), x: gutter.x, y: y,
                       style: Style(fg: isCurrentLine ? theme.secondary : theme.tertiary, bg: theme.code))
            if let mark = marks[line] {
                canvas.put(String(mark), x: gutter.maxX - 2, y: y, style: Style(fg: mark == "✓" ? theme.success : theme.warning, bg: theme.code))
            } else if let statement = currentStatement, isFocused, lineStart <= statement.range.upperBound, lineEnd >= statement.range.lowerBound,
                      statement.range.lowerBound <= lineEnd, lineStart >= core.lines.starts[core.lines.line(at: statement.range.lowerBound)] {
                // The statement the cursor is in: what Run would run.
                canvas.put("▎", x: gutter.maxX - 2, y: y, style: Style(fg: theme.accent, bg: theme.code))
            }
            guard lineEnd > lineStart || selection.length > 0 else { continue }
            // The colours of the line's tokens.
            let runs = SyntaxColoring.runs(in: snapshot, range: lineStart..<max(lineStart + 1, lineEnd))
            var runIndex = 0
            var column = 0
            var offset = lineStart
            let lineText = core.storage.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart))
            for character in lineText {
                let units = character.utf16.count
                while runIndex < runs.count, runs[runIndex].range.location + runs[runIndex].range.length <= offset { runIndex += 1 }
                var style = codeStyle
                if runIndex < runs.count, runs[runIndex].range.location <= offset {
                    style.fg = theme.color(for: runs[runIndex].role)
                    if runs[runIndex].role == .keyword { style.attributes.insert(.bold) }
                    if runs[runIndex].role == .comment { style.attributes.insert(.italic) }
                }
                if let marked = error?.range, offset >= marked.location, offset < marked.location + max(1, marked.length) {
                    style.attributes.insert(.curly)
                    style.fg = theme.error
                }
                if let pair, offset == pair.0.location || offset == pair.1.location { style.bg = theme.selectionQuiet; style.attributes.insert(.bold) }
                if !findMatches.isEmpty, findMatches.contains(where: { offset >= $0.location && offset < $0.location + $0.length }) {
                    style.bg = theme.warning.mixed(with: theme.code, 0.6)
                }
                if selection.length > 0, offset >= selection.location, offset < selection.location + selection.length { style.bg = theme.textSelection }
                let x = area.x + column - leftColumn
                if character == "\t" {
                    let width = core.tabWidth - column % core.tabWidth
                    clip.put(String(repeating: " ", count: width), x: x, y: y, style: style)
                    column += width
                } else {
                    column += clip.put(String(character), x: x, y: y, style: style)
                }
                offset += units
                if column - leftColumn > area.width { break }
            }
            // A selection that goes on over the line break shows one cell of it.
            if selection.length > 0, lineEnd >= selection.location, lineEnd < selection.location + selection.length {
                clip.put(" ", x: area.x + column - leftColumn, y: y, style: codeStyle.with(bg: theme.textSelection))
                column += 1
            }
            // The message of an error, beside its line.
            if let error, let marked = error.range, core.lines.line(at: min(marked.location, core.length)) == line {
                let message = (error.error.message.split(separator: "\n").first.map(String.init) ?? "").trimmingCharacters(in: .whitespaces)
                let x = area.x + column - leftColumn + 3
                if !message.isEmpty, x < area.maxX - 8 {
                    clip.put(TextWidth.truncated("← " + message, to: area.maxX - x), x: x, y: y, style: Style(fg: theme.error, bg: theme.code, .italic))
                }
            }
        }
        // An error without a place in the text is said on the line of crumbs' side: over the last row.
        if isFocused, find == nil {
            let x = area.x + caretColumn - leftColumn, y = area.y + caretLine - topLine
            if area.contains(Point(x, y)) { canvas.showCursor(x: x, y: y) }
        }
        // The mouse: a click puts the cursor, dragging selects, the wheel scrolls.
        canvas.hit(Rect(x: gutter.x, y: area.y, width: gutter.width + area.width, height: area.height)) { [weak self] event in
            guard let self else { return false }
            let line = self.topLine + event.position.y - area.y
            let column = max(0, event.position.x - area.x + self.leftColumn)
            switch event.kind {
            case .down(.left):
                self.onFocusRequest?()
                self.completions.dismiss()
                let offset = line >= self.core.lines.count ? self.core.length : self.core.offset(line: line, column: column)
                if event.clicks == 2 {
                    self.core.select(self.core.wordRange(at: offset))
                } else if event.clicks >= 3, line < self.core.lines.count {
                    self.core.select(self.core.lines.range(of: line))
                } else {
                    self.core.setSelection(anchor: event.modifiers.contains(.shift) ? self.core.anchor : offset, head: offset)
                }
                return true
            case .drag(.left):
                let offset = line >= self.core.lines.count ? self.core.length : self.core.offset(line: max(0, line), column: column)
                self.core.setSelection(anchor: self.core.anchor, head: offset)
                return true
            case .wheel(let dx, let dy):
                self.topLine = max(0, min(max(0, self.core.lines.count - 1), self.topLine + dy * 3))
                self.leftColumn = max(0, self.leftColumn + dx * 6)
                self.caretNeedsReveal = false
                return true
            default: return false
            }
        }
        if let find {
            let style = Style(fg: theme.text, bg: theme.raised)
            canvas.fill(findRect, style)
            let label = " Find: "
            canvas.put(label, x: findRect.x, y: findRect.y, style: Style(fg: theme.secondary, bg: theme.raised))
            let count = find.text.isEmpty ? "" : (findMatches.isEmpty ? "Not found " : "\(findMatches.count) found · Return next · Esc closes ")
            canvas.putRight(count, right: findRect.maxX, y: findRect.y, style: Style(fg: findMatches.isEmpty ? theme.warning : theme.tertiary, bg: theme.raised))
            find.draw(canvas, in: Rect(x: findRect.x + TextWidth.of(label), y: findRect.y, width: max(4, findRect.width - TextWidth.of(label) - TextWidth.of(count) - 1), height: 1),
                      style: style, isFocused: isFocused, theme: theme)
        }
        if !crumbs.isEmpty { drawCrumbs(canvas, in: crumbs, theme: theme) }
    }

    /// The list of suggestions, over whatever is under the cursor's line. Drawn after
    /// everything else of the window.
    public func drawOverlay(_ canvas: Canvas, in bounds: Rect, theme: Theme) {
        guard completions.isVisible, isFocused, find == nil else { return }
        let items = completions.items
        let caretLine = core.lines.line(at: core.head)
        let caretX = textRect.x + core.column(of: core.head) - leftColumn
        let caretY = textRect.y + caretLine - topLine
        guard textRect.contains(Point(min(caretX, textRect.maxX - 1), caretY)) else { return }
        let visible = min(items.count, 8)
        let labelWidth = min(40, items.prefix(60).map { TextWidth.of($0.suggestion.label) }.max() ?? 10)
        let detailWidth = min(36, items.prefix(60).map { TextWidth.of($0.suggestion.detail ?? "") }.max() ?? 0)
        let width = min(bounds.width, labelWidth + (detailWidth > 0 ? detailWidth + 2 : 0) + 5)
        let below = bounds.maxY - caretY - 1
        let y = below >= visible ? caretY + 1 : max(bounds.y, caretY - visible)
        let wordStart = items.first.map { caretX - max(0, core.head - $0.replaceStart) } ?? caretX
        let x = max(bounds.x, min(wordStart - 3, bounds.maxX - width))
        let rect = Rect(x: x, y: y, width: width, height: visible)
        let style = Style(fg: theme.text, bg: theme.raised)
        canvas.fill(rect, style)
        let selected = completions.selectedIndex
        let first = max(0, min(selected - visible / 2, items.count - visible))
        for row in 0..<visible {
            let index = first + row
            let item = items[index]
            let isSelected = index == selected
            let rowStyle = isSelected ? theme.selected : style
            let rowRect = Rect(x: rect.x, y: rect.y + row, width: rect.width, height: 1)
            canvas.fill(rowRect, rowStyle)
            canvas.put(Self.symbol(for: item.suggestion.kind), x: rowRect.x + 1, y: rowRect.y,
                       style: isSelected ? rowStyle : Style(fg: Self.color(for: item.suggestion.kind, theme), bg: theme.raised))
            // The label, with the characters that were typed set in bold.
            var column = rowRect.x + 3
            var offset = 0
            let label = item.suggestion.label
            for character in label {
                guard column < rowRect.x + 3 + labelWidth else { break }
                let matched = item.matches.contains { offset >= $0.location && offset < $0.location + $0.length }
                column += canvas.put(String(character), x: column, y: rowRect.y, style: matched ? rowStyle.bold.with(fg: isSelected ? nil : theme.accent) : rowStyle)
                offset += character.utf16.count
            }
            if let detail = item.suggestion.detail, detailWidth > 0 {
                canvas.put(TextWidth.truncated(detail, to: detailWidth), x: rowRect.x + 4 + labelWidth, y: rowRect.y,
                           style: isSelected ? rowStyle : Style(fg: theme.tertiary, bg: theme.raised))
            }
            canvas.hit(rowRect) { [weak self] event in
                guard case .down(.left) = event.kind, let self else { return false }
                self.completions.select(index)
                self.acceptCompletion()
                return true
            }
        }
        // What the chosen suggestion is: one line under (or over) the list.
        if let documentation = completions.selectedItem?.suggestion.documentation, !documentation.isEmpty {
            let line = y + visible < bounds.maxY ? y + visible : (y > bounds.y ? y - 1 : nil)
            if let line {
                let docRect = Rect(x: rect.x, y: line, width: min(bounds.maxX - rect.x, max(rect.width, 60)), height: 1)
                canvas.fill(docRect, Style(fg: theme.secondary, bg: theme.selectionQuiet))
                canvas.put(" " + TextWidth.truncated(documentation.replacingOccurrences(of: "\n", with: " "), to: docRect.width - 2), x: docRect.x, y: line,
                           style: Style(fg: theme.secondary, bg: theme.selectionQuiet))
            }
        }
    }

    private static func symbol(for kind: SuggestionKind) -> String {
        switch kind {
        case .keyword: return "k"
        case .table: return "▦"
        case .view: return "◫"
        case .column: return "▯"
        case .function, .tableFunction: return "ƒ"
        case .type: return "t"
        case .schema: return "§"
        case .database: return "◈"
        case .setting, .pragma: return "*"
        case .file: return "▤"
        case .directory: return "▸"
        case .variable: return "$"
        case .other: return "·"
        }
    }

    private static func color(for kind: SuggestionKind, _ theme: Theme) -> Color {
        switch kind {
        case .keyword: return theme.keyword
        case .function, .tableFunction: return theme.function
        case .table, .view, .schema, .database: return theme.accent
        case .column: return theme.string
        default: return theme.secondary
        }
    }
}

/// The Mac app's words name its keys; in a terminal the same commands have other keys.
public enum KeyWords {
    public static func forTerminal(_ text: String) -> String {
        guard text.contains("⌘") || text.contains("⌥") || text.contains("⌃") else { return text }
        return text.replacingOccurrences(of: "⇧⌘↩", with: "Ctrl+E").replacingOccurrences(of: "⌘↩", with: "Ctrl+R")
            .replacingOccurrences(of: "⌃⌘↓", with: "Ctrl+]").replacingOccurrences(of: "⌃⌘↑", with: "Esc")
            .replacingOccurrences(of: "⌥↩", with: "Alt+Return").replacingOccurrences(of: "⌘.", with: "Esc")
            .replacingOccurrences(of: "⌘W", with: "Ctrl+W").replacingOccurrences(of: "⌘", with: "Ctrl+")
    }
}
