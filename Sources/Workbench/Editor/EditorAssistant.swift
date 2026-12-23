// What an editor does beside the text itself, without a view: the list of suggestions, the signature of the
// call that is being written, what a name is (the card under it), the live preview with its errors, and the
// statements a preview waits for. It stands beside an `EditorSession` (which has the text): a window whose text
// control is the system's own (dux for Windows) tells it what was typed and where the cursor and the pointer
// are, and draws what it says. The rules are the Mac editor's, whose view controller holds them for AppKit's
// text view; the parts are the same code (`CompletionController`, `LiveQueryController`, `FunctionLookup`,
// `FunctionSignatures`, `NameLookup`, `PreviewErrorExplanation`).
import DuckDBEngine
import Foundation

@MainActor
public final class EditorAssistant {
    /// The line above a call that is being written.
    public struct Signature: Equatable, Sendable {
        public var name: String
        public var text: String
        /// The argument the cursor is in, in `text` (UTF-16).
        public var strong: NSRange?
        /// "2 of 5", when the function can be called in several ways.
        public var counter: String?
        /// Where the call's name starts in the text.
        public var anchor: Int
        public var way: Int
        public var ways: Int
        /// The argument in bold, as text.
        public var parameter: String? { strong.map { (text as NSString).substring(with: $0) } }
    }

    /// A key that belongs to the list of suggestions while it is open.
    public enum CompletionKey: String, Sendable { case up, down, pageUp, pageDown, accept, acceptWithReturn, dismiss }

    public let session: EditorSession
    public let completion = CompletionController()
    public let liveQuery: LiveQueryController
    /// Which part of a statement the live preview is of (a CTE, a subquery, a branch), when one was chosen.
    public let targeting: PreviewTargeting
    private let syntax: any SQLSyntax
    private var catalog: Catalog?
    private weak var attachedSession: AnyObject?
    private var catalogRequest = 0

    /// The list, the signature or the card changed.
    public var onPopupChange: (() -> Void)?
    /// The marks in the text changed (an error of the preview, a statement that is waited for), or the note.
    public var onMarksChange: (() -> Void)?
    /// What the live preview says: for the pane that shows results.
    public var onPreviewChange: ((PreviewState) -> Void)?
    /// What the live preview is of changed: another statement, a part of it, the whole again
    /// (`QueryEditorDelegate.previewTargetDidChange`). Also said when a part was chosen that is the target
    /// already while the pane shows something else than the preview: the window brings the preview back.
    public var onTargetChange: ((PreviewTargetInfo?) -> Void)?
    /// Whether the result pane shows the live preview (`QueryEditing.resultPaneShowsPreview`).
    public var resultPaneShowsPreview = true
    /// Whether the window is still putting back what its session had (attached databases).
    public var isRestoring: () -> Bool = { false }

    public var showsSignatureHelp = true { didSet { if !showsSignatureHelp { hideSignature() } } }
    public var showsHoverDocumentation = true { didSet { if !showsHoverDocumentation { hideDocumentation() } } }
    /// How many rows of the list a page is (Page Up, Page Down).
    public var pageRows = 10

    public private(set) var signature: Signature?
    /// The card under a name: asked for by the pointer or by a key.
    public private(set) var documentation: FunctionDocumentation?

    private var selection = NSRange(location: 0, length: 0)
    /// What was typed, while the change the editor makes after it (formatting) is on its way: the list follows then.
    private var waitingTrigger: CompletionController.Trigger?
    private var lastEditTime: TimeInterval = 0
    private let now: () -> TimeInterval

    private var signatures: [String: (ways: [FunctionSignature], fallback: FunctionDocumentation?)] = [:]
    private var signatureRequest = 0
    private var chosenWay: (call: Int, index: Int)?
    private var documentationRequest = 0
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var taskNumber = 0

    private var dependence = PendingDependence.none
    private var dependenceNote: String?
    private var repreviewAfterRun = false
    private var pasteNote: String?
    /// Said after a part turned out not to run alone, until the next change.
    private var partNote: String?
    private var targetWasReported = false
    private var pendingCount = 0
    private var completionWasVisible = false
    /// How many statements above one are looked at for what it may be waiting for.
    public static let pendingReach = 500

    public init(session: EditorSession, syntax: any SQLSyntax, scheduler: LiveQueryScheduler? = nil, now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.session = session
        self.syntax = syntax
        self.now = now
        liveQuery = LiveQueryController(syntax: syntax, scheduler: scheduler ?? MainQueueScheduler())
        targeting = PreviewTargeting(syntax: syntax)
        liveQuery.targetStrategy = targeting
        liveQuery.onPartUnavailable = { [weak self] target, reason in
            guard let self else { return }
            // The engine tried the part and it cannot run alone (or is gone): back to the whole statement; the
            // part is shown as unavailable from now on.
            if let reason { self.targeting.markUnavailable(target, reason: reason) }
            self.targeting.reset()
            self.partNote = reason.map { "That part \($0): previewing the whole query" }
            self.targetChosen()
        }
        liveQuery.onTargetChange = { [weak self] target in
            guard let self else { return }
            self.targetWasReported = true
            self.onTargetChange?(target)
        }
        liveQuery.onStateChange = { [weak self] state in self?.previewChanged(state) }
        liveQuery.explainError = { [weak self] error, request in
            guard let self else { return nil }
            let pending = self.session.pending(before: request.statement, reach: EditorAssistant.pendingReach)
            let explanation = PreviewErrorExplanation.explain(error, in: request.statement, pending: pending, isRestoring: self.isRestoring(), syntax: self.syntax)
            self.dependence = explanation?.dependence ?? .none
            self.dependenceNote = explanation?.dependence == PendingDependence.none ? nil : explanation?.note
            return explanation?.note
        }
        liveQuery.onActivityChange = { [weak self] _ in self?.marksChanged() }
        completion.onChange = { [weak self] in self?.completionChanged() }
    }

    // MARK: the session and its catalog

    /// Go to Definition at a place of the text: inside the statement, or a table of the catalog (`QueryNavigation.definition`).
    public func definition(at location: Int) -> DefinitionTarget? {
        QueryNavigation.definition(at: location, in: session.snapshot, catalog: completion.catalog)
    }

    /// The session previews run in, the catalog names are looked up in, and the engine's suggestions.
    public func attach(session: Session?, catalog: Catalog?, completion provider: Completion?) {
        completion.provider = provider
        let sameCatalog = (self.catalog as AnyObject?) === (catalog as AnyObject?)
        guard attachedSession !== session || !sameCatalog else { return }
        self.catalog = catalog
        completion.catalog = .empty
        completion.forgetPreviews()
        signatures = [:]
        if attachedSession !== session {
            attachedSession = session
            // Another session: nothing was run in it.
            self.session.resetExecuted()
            marksChanged()
        }
        readCatalog()
        liveQuery.attach(session: session)
    }

    public func catalogDidChange() {
        readCatalog()
        liveQuery.catalogDidChange()
    }

    private func readCatalog() {
        catalogRequest += 1
        let request = catalogRequest
        guard let catalog else { return }
        track { [weak self] in
            let snapshot = try? await catalog.snapshot()
            guard let self, request == self.catalogRequest, let snapshot else { return }
            self.completion.catalog = CatalogIndex(snapshot)
        }
    }

    private func track(_ work: @escaping @MainActor () async -> Void) {
        taskNumber += 1
        let number = taskNumber
        tasks[number] = Task { @MainActor [weak self] in
            await work()
            self?.tasks[number] = nil
        }
    }

    /// An explicit run is in flight on the session.
    public var isRunInFlight: Bool {
        get { liveQuery.isRunInFlight }
        set {
            let ended = liveQuery.isRunInFlight && !newValue
            liveQuery.isRunInFlight = newValue
            // What ran may have made or dropped tables.
            if ended { readCatalog() }
            if ended, repreviewAfterRun {
                repreviewAfterRun = false
                liveQuery.catalogDidChange()
            }
        }
    }

    public var isLivePreviewEnabled: Bool {
        get { liveQuery.isLivePreviewEnabled }
        set { liveQuery.isLivePreviewEnabled = newValue }
    }

    public func noteExecuted(_ statements: [StatementSpan], succeeded: Bool) {
        session.noteExecuted(statements, succeeded: succeeded)
        pasteNote = nil                                   // (what ran has its own line)
        guard succeeded else { return }
        if session.snapshot.statements.count <= 200 { pendingCount = session.pending().count }
        // What ran may be what the statement under the cursor was waiting for: look again, unless that statement
        // is itself what ran (its result is on screen).
        let own = session.snapshot.statement(at: selection.location)
        let ranOwn = own.map { own in statements.contains { session.isSame($0, own) } } ?? false
        marksChanged()
        guard !ranOwn else { return }
        if liveQuery.isRunInFlight { repreviewAfterRun = true } else { liveQuery.catalogDidChange() }
    }

    // MARK: the text and the cursor

    /// The text changed in the control (`range`: what was replaced by `inserted`; `nil`: all of it is `inserted`).
    /// `selection` is where the cursor is after it. Returns the change the editor makes by itself after it, to be
    /// made in the control and reported with `.formatter`.
    public func edited(replacing range: NSRange?, with inserted: String, selection: NSRange, origin: EditorSession.Origin = .person) -> TextEdit? {
        // (The list of suggestions was made from the snapshot that is about to change.)
        completion.releaseSnapshot()
        let generation = session.generation
        let after = range.map { session.edited(replacing: $0, with: inserted, selection: selection, origin: origin) } ?? session.edited(inserted, selection: selection, origin: origin)
        guard session.generation != generation else { return after }
        // (What was chosen to be previewed moves with the text, or is given up by an edit outside its statement.)
        if let change = session.lastChange { targeting.textEdited(range: change.edited, delta: change.edited.length - change.removed) }
        lastEditTime = now()
        if documentation != nil {
            documentationRequest += 1
            documentation = nil
            onPopupChange?()
        }
        var trigger = CompletionController.Trigger.moved
        switch origin {
        case .typed(let character): trigger = .typed(character)
        case .deleted: trigger = .deleted
        case .person:
            if let change = session.lastChange {
                let new = (session.text as NSString).substring(with: change.edited)
                if change.removed == 0, new.count == 1 { trigger = .typed(new) } else if change.edited.length == 0, change.removed > 0 { trigger = .deleted }
            }
        case .formatter:
            // The editor's own change in the wake of a key: the list is for the key.
            trigger = waitingTrigger ?? .moved
        case .command, .undone: break
        }
        waitingTrigger = nil
        if after != nil {
            // Formatting follows as an edit of its own, which comes back here and does the rest.
            waitingTrigger = trigger
            self.selection = selection
            return after
        }
        contextChanged(selection: selection, trigger: trigger)
        return after
    }

    /// The cursor is at `selection`. Returns the change the editor makes when the cursor leaves a word (formatting).
    public func cursorMoved(to selection: NSRange) -> TextEdit? {
        let after = session.cursorMoved(to: selection)
        // (The place the last edit left the cursor at is not a move.)
        guard selection != self.selection, waitingTrigger == nil else { return after }
        contextChanged(selection: selection, trigger: nil)
        return after
    }

    /// The cursor is somewhere else, or the text around it is another (`trigger`): the list, the preview, the signature.
    private func contextChanged(selection: NSRange, trigger: CompletionController.Trigger?) {
        self.selection = selection
        let snapshot = session.snapshot
        pasteNote = nil
        partNote = nil
        if let trigger, trigger == .moved, snapshot.statements.count <= 200 {
            // Statements that arrived in one piece (a paste, a file) and have to be run before others make sense:
            // said once, calmly, instead of any error.
            let pending = session.pending().count
            if pending > pendingCount, snapshot.statements.count > 1 {
                pasteNote = "\(pending) statement\(pending == 1 ? " has" : "s have") not been run yet. ⇧⌘↩ runs all"
            }
            pendingCount = pending
        }
        liveQuery.update(snapshot: snapshot, selection: selection)
        if let trigger {
            if selection.length == 0 { completion.update(snapshot: snapshot, cursor: selection.location, trigger: trigger) } else { completion.dismiss() }
        } else if completion.isActive {
            completion.dismiss()
        }
        refreshSignature()
        marksChanged()
    }

    // MARK: the list of suggestions

    private func completionChanged() {
        if completion.isVisible != completionWasVisible {
            // While the list is open the word under the cursor is half typed: what the engine says about it
            // meanwhile is not news.
            completionWasVisible = completion.isVisible
            session.hidesLiveError = completion.isVisible
            onMarksChange?()
        }
        onPopupChange?()
    }

    /// Ctrl+Space: the list for the word at the cursor, whatever it is; or away with it.
    public func toggleCompletion(at selection: NSRange) {
        if completion.isVisible { return completion.dismiss() }
        guard selection.length == 0 else { return }
        self.selection = selection
        completion.update(snapshot: session.snapshot, cursor: selection.location, trigger: .explicit)
    }

    /// A key while the list is open. `handled`: the key was the list's; `edit`: the row that was taken.
    public func completionKey(_ key: CompletionKey, selection: NSRange) -> (handled: Bool, edit: TextEdit?) {
        guard completion.isVisible else {
            // A list that is open but has no rows: Esc ends it too, and goes on to mean more.
            if key == .dismiss { completion.dismiss() }
            return (false, nil)
        }
        switch key {
        case .up: completion.moveSelection(by: -1)
        case .down: completion.moveSelection(by: 1)
        case .pageUp: completion.moveSelection(by: -(pageRows - 1))
        case .pageDown: completion.moveSelection(by: pageRows - 1)
        case .accept: return (true, accept(at: selection))
        case .acceptWithReturn:
            // Return takes a row only from somebody who is looking at the list.
            guard completion.acceptsReturn else {
                completion.dismiss()
                return (false, nil)
            }
            return (true, accept(at: selection))
        case .dismiss: completion.dismissByHand()
        }
        return (true, nil)
    }

    /// A row was chosen with the pointer.
    public func selectCompletion(_ index: Int) { completion.select(index) }

    /// The change that puts the selected row into the text.
    public func accept(at selection: NSRange) -> TextEdit? {
        completion.accept(cursor: selection.location, in: session.text as NSString)
    }

    /// A character that ends a word is about to be typed while a row of the list is chosen (the list was moved
    /// in): the row is taken first. `skip`: the character is then already there (the parenthesis a function brings).
    public func commit(before typed: String, selection: NSRange) -> (edit: TextEdit, skip: Bool)? {
        guard [".", ",", " ", "("].contains(typed), completion.commitsOnPunctuation, let edit = accept(at: selection) else { return nil }
        return (edit, typed == "(" && edit.replacement.hasSuffix("("))
    }

    /// The control lost the keyboard.
    public func resigned() {
        completion.dismiss()
        hideDocumentation()
    }

    // MARK: what a function is

    private func lookUp(_ name: String) async -> (ways: [FunctionSignature], fallback: FunctionDocumentation?) {
        let ways = (try? await catalog?.functions(named: name)) ?? []
        if !ways.isEmpty { return (ways, nil) }
        guard let provider = completion.provider else { return ([], nil) }
        return ([], await FunctionLookup.documentation(of: name, range: 0..<0, completion: provider))
    }

    /// The cursor or the text changed: the signature follows the call the cursor is in.
    private func refreshSignature() {
        let snapshot = session.snapshot
        guard showsSignatureHelp, selection.length == 0, let call = FunctionLookup.enclosingCall(at: selection.location, in: snapshot) else { return hideSignature() }
        let key = call.name.lowercased()
        if let known = signatures[key] {
            if known.ways.isEmpty {
                guard let documentation = known.fallback, let line = documentation.signature else { return hideSignature() }
                return present(Signature(name: documentation.name, text: line, strong: FunctionLookup.parameter(call.argument, of: line), counter: nil, anchor: call.range.lowerBound, way: 0, ways: 1))
            }
            if chosenWay?.call != call.range.lowerBound { chosenWay = nil }
            let named = FunctionLookup.namedArgument(at: selection.location, in: snapshot)
            // The way that has the argument that is being written, by name or by position.
            let byName = named.flatMap { name in known.ways.firstIndex { $0.namedParameters.contains { $0.name.caseInsensitiveCompare(name) == .orderedSame } } }
            let index = min(known.ways.count - 1, chosenWay?.index ?? byName ?? FunctionSignatures.fitting(call.argument, among: known.ways))
            var way = known.ways[index]
            // (Of many named arguments the line shows the first few: the one being written among them.)
            if let named, let position = way.namedParameters.firstIndex(where: { $0.name.caseInsensitiveCompare(named) == .orderedSame }), position > 0 {
                way.namedParameters.insert(way.namedParameters.remove(at: position), at: 0)
            }
            let line = FunctionSignatures.line(for: way)
            let strong = FunctionSignatures.strong(argument: call.argument, named: named, in: line, of: way)
            return present(Signature(name: way.name, text: line.text, strong: strong, counter: known.ways.count > 1 ? "\(index + 1) of \(known.ways.count)" : nil,
                                     anchor: call.range.lowerBound, way: index, ways: known.ways.count))
        }
        signatureRequest += 1
        let request = signatureRequest
        track { [weak self] in
            guard let found = await self?.lookUp(call.name), let self else { return }
            if self.signatures.count >= 200 { self.signatures = [:] }
            self.signatures[key] = found
            if request == self.signatureRequest { self.refreshSignature() }
        }
    }

    private func present(_ new: Signature) {
        // (What the pointer asked for stays until the pointer or a key takes it away.)
        if signature == nil, documentation != nil { return }
        guard new != signature else { return }
        signature = new
        onPopupChange?()
    }

    private func hideSignature() {
        signatureRequest += 1
        guard signature != nil else { return }
        signature = nil
        onPopupChange?()
    }

    /// The next or the previous way of calling the function. False when the signature is not there or has one way.
    public func cycleSignature(forward: Bool) -> Bool {
        guard let shown = signature, shown.ways > 1, let call = FunctionLookup.enclosingCall(at: selection.location, in: session.snapshot) else { return false }
        chosenWay = (call.range.lowerBound, (shown.way + (forward ? 1 : shown.ways - 1)) % shown.ways)
        refreshSignature()
        return true
    }

    /// The name at `location` that there is something to say about: a function before its parenthesis, a table,
    /// a view or a column the catalog knows. (The pointer has to rest on it before the card is asked for.)
    public func documentationSubject(at location: Int) -> NSRange? {
        let snapshot = session.snapshot
        guard location >= 0, location <= snapshot.length else { return nil }
        if completion.provider != nil, let call = FunctionLookup.call(at: location, in: snapshot) { return NSRange(call.range) }
        return NameLookup.name(at: location, in: snapshot, catalog: completion.catalog).map { NSRange($0.card.range) }
    }

    /// Shows what the function, table or column at `location` is. Unasked (the pointer rested) not while somebody
    /// is typing or choosing a suggestion. False: there is nothing to say about that place.
    @discardableResult public func showDocumentation(at location: Int, asked: Bool) -> Bool {
        if !asked, !showsHoverDocumentation || now() - lastEditTime < 1 || completion.isVisible { return false }
        let snapshot = session.snapshot
        guard location >= 0, location <= snapshot.length else { return false }
        documentationRequest += 1
        let request = documentationRequest, generation = session.generation
        guard completion.provider != nil, let call = FunctionLookup.call(at: location, in: snapshot) else {
            // A table, a view, a column: the catalog has it at hand; a view's query is asked for.
            guard let found = NameLookup.name(at: location, in: snapshot, catalog: completion.catalog) else { return false }
            present(found.card)
            if let view = found.view, let catalog {
                track { [weak self] in
                    let definition = try? await catalog.definition(database: view.database, schema: view.schema, name: view.name)
                    guard let self, request == self.documentationRequest, generation == self.session.generation, self.documentation == found.card else { return }
                    self.present(NameLookup.adding(definition: definition, to: found.card))
                }
            }
            return true
        }
        track { [weak self] in
            guard let known = await self?.lookUp(call.name), let self, request == self.documentationRequest, generation == self.session.generation else { return }
            var card = FunctionSignatures.card(for: known.ways, range: call.range) ?? known.fallback
            card?.range = call.range
            if let card { self.present(card) }
        }
        return true
    }

    private func present(_ card: FunctionDocumentation) {
        guard card.range.upperBound <= session.length else { return }
        signature = nil
        documentation = card
        onPopupChange?()
    }

    /// The pointer left the name, or a key was pressed.
    public func hideDocumentation() {
        documentationRequest += 1
        guard documentation != nil else { return }
        documentation = nil
        onPopupChange?()
        // (The signature of the call being typed comes back.)
        refreshSignature()
    }

    /// Esc: the card goes, or the signature. False when neither was there.
    public func cancel() -> Bool {
        if documentation != nil {
            documentationRequest += 1
            documentation = nil
            onPopupChange?()
            return true
        }
        if signature != nil {
            hideSignature()
            return true
        }
        // A part of a statement was chosen for the preview: back to the whole statement under the cursor.
        guard targeting.isNarrowed else { return false }
        targeting.reset()
        targetChosen()
        return true
    }

    // MARK: previewing a part of a statement

    /// The preview target was changed by hand (a click, a key): preview it.
    private func targetChosen() {
        targetWasReported = false
        liveQuery.update(snapshot: session.snapshot, selection: selection)
        // The pane shows something else than the preview, and what was chosen is what the target was already:
        // said all the same, the window brings the preview back.
        if !resultPaneShowsPreview, !targetWasReported { onTargetChange?(liveQuery.target) }
        marksChanged()
    }

    /// One step in, towards the cursor (from the whole statement to the outermost part that holds the cursor,
    /// from a part to the one inside it that does), or one step out. False when there is no such step.
    @discardableResult public func narrowPreview(inwards: Bool) -> Bool {
        targeting.resolveParts(in: session.snapshot)             // (asked for: now, not in the next pause)
        guard inwards ? targeting.narrow(at: selection.location) : targeting.widen() else { return false }
        targetChosen()
        return true
    }

    /// The innermost thing at a place of the text is previewed (a click with ⌘ on the Mac, with Ctrl on Windows):
    /// an item of a select list, a subquery, a CTE, a branch, else the query there. The cursor is free
    /// afterwards. False when there is nothing there to preview, or the part cannot run alone.
    @discardableResult public func choosePreview(at character: Int) -> Bool {
        guard let found = targeting.choice(at: character, anywhereInside: true, in: session.snapshot), found.node?.unavailable == nil else { return false }
        if let node = found.node { targeting.pin(node, of: found.statement) } else { targeting.pinWhole(found.statement) }
        targetChosen()
        return true
    }

    /// The crumbs under the editor: the whole query, then the parts that hold the cursor (or the chosen one).
    public var crumbs: [PreviewTargetInfo] { targeting.crumbs(at: selection.location) }
    /// Whether the statement that is previewed has parts to choose, or something is chosen: there is something
    /// for the crumbs to say.
    public var hasPreviewParts: Bool { targeting.isNarrowed || !targeting.nodes.isEmpty }
    /// The part that is previewed, in the editor text; `nil`: a whole statement.
    public var targetedPart: NSRange? { targeting.targetedNode.map { NSRange($0.range) } }

    /// A crumb was chosen: the first is the whole statement under the cursor again, another one its part.
    public func chooseCrumb(_ index: Int) {
        let crumbs = self.crumbs
        guard crumbs.indices.contains(index) else { return }
        if index == 0 {
            targeting.reset()
        } else if let node = targeting.nodes.first(where: { NSRange($0.range) == crumbs[index].range && $0.kind == crumbs[index].kind }) {
            targeting.pin(node)
        }
        targetChosen()
    }

    /// Chooses again what was the target earlier (`QueryEditing.selectPreviewTarget`): before a relaunch, say.
    @discardableResult public func selectPreviewTarget(_ target: PreviewTargetInfo) -> Bool {
        let exact = targeting.select(target, in: session.snapshot, cursor: selection.location)
        targetWasReported = false
        liveQuery.update(snapshot: session.snapshot, selection: selection)
        // Not what was asked for: whoever asked has to hear what it is instead.
        if !exact, !targetWasReported { onTargetChange?(liveQuery.target) }
        marksChanged()
        return exact
    }

    // MARK: the live preview

    private func previewChanged(_ state: PreviewState) {
        switch state {
        case .error(let error, let statement):
            session.showLiveError(error, fallback: liveQuery.target?.range ?? NSRange(statement.range))
        case .waiting:
            break                                   // the mark stays until the answer (it moves with the text)
        case .result(let handle, let statement, _):
            session.showLiveError(nil, fallback: nil)
            // What the statement returns is what can be typed next, whatever the catalog knows.
            completion.recordPreview(columns: handle.columns, target: liveQuery.target ?? .whole(statement), statement: statement, in: session.snapshot)
        case .idle, .paused, .notPreviewable:
            session.showLiveError(nil, fallback: nil)
        }
        marksChanged()
        onPreviewChange?(state)
    }

    private func marksChanged() {
        let waits = liveQuery.activity != nil && liveQuery.activity == dependenceNote
        session.neededStatements = waits ? Set(dependence.statements.map(\.index)) : []
        onMarksChange?()
    }

    /// One line about the preview when its state alone does not say it: what it waits for, why there is none.
    public var note: String? { liveQuery.activity ?? partNote ?? liveQuery.state.note ?? pasteNote }

    /// The statements "Run statements above" asks for, and what the button says: the pending ones above the
    /// statement that waits, and that statement too when it is pending itself.
    public var pendingRun: (title: String, statements: [StatementSpan])? {
        guard dependenceNote != nil, liveQuery.activity == dependenceNote, let statement = session.snapshot.statement(at: selection.location) else { return nil }
        var statements = session.pending(before: statement, reach: EditorAssistant.pendingReach)
        guard !statements.isEmpty else { return nil }
        if session.changesTheSession(statement), !session.wasExecuted(statement) {
            statements.append(statement)
            return ("Run through here", statements)
        }
        return ("Run statements above", statements)
    }

    /// Waits for every answer that is on its way (tests).
    public func settle() async {
        while let task = tasks.values.first { await task.value }
        await completion.settle()
        await liveQuery.settle()
    }
}
