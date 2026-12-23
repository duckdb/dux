// The SQL editor's side of the core: what the window's text control cannot know by itself. For every query tab
// one `EditorSession` (Workbench), which has the Mac editor's rules: the colours of the tokens on screen, what
// Return, Tab and a bracket do, when a statement is formatted, which statements Run runs, which were run, and
// where an error is. The window says what was typed and where the cursor is; the answers are changes for it to
// make in its control (`edit`: start, length, text, and the selection afterwards; all in UTF-16 units, which
// are the control's own). Beside each session an `EditorAssistant` (Workbench): the list of suggestions, the
// signature of the call that is being written, the card that says what a name is, and the live preview with
// its errors. When one of those changed the window is told (`{"event": "editor"}`) and asks (`editorAssist`).
#if os(Windows)
import DuckDBEngine
import Foundation
import Workbench

@MainActor
final class Editing {
    private var sessions: [UUID: EditorSession] = [:]
    private var assistants: [UUID: EditorAssistant] = [:]
    /// How often a tab's text was set behind its editor (a file opened into it): the window takes the text then.
    private var loads: [UUID: Int] = [:]
    /// The list, the signature or the card of a tab changed (the window is told once, in `Core.flush`).
    var popupsChanged = false
    private let settings = WorkbenchSettings(store: Preferences.store)
    private let store = Preferences.store
    /// What the last command of the editor's has to say (a statement that was not formatted); until the next edit.
    var note: String?

    static let fontSizes = 9...32
    static let defaultFontSize = 14
    var fontSize: Int {
        get { store.object(forKey: "TerminalFontSize") == nil ? Editing.defaultFontSize : min(max(store.integer(forKey: "TerminalFontSize"), Editing.fontSizes.lowerBound), Editing.fontSizes.upperBound) }
        set { if newValue == Editing.defaultFontSize { store.removeObject(forKey: "TerminalFontSize") } else { store.set(min(max(newValue, Editing.fontSizes.lowerBound), Editing.fontSizes.upperBound), forKey: "TerminalFontSize") } }
    }

    func session(of tab: QueryTabModel, syntax: any SQLSyntax) -> EditorSession {
        let session: EditorSession
        if let known = sessions[tab.id] { session = known } else {
            session = EditorSession(text: tab.text, syntax: syntax)
            sessions[tab.id] = session
        }
        // (The text was set behind the editor: a file opened into the tab.)
        if session.text != tab.text {
            session.load(tab.text)
            loads[tab.id, default: 0] += 1
        }
        session.autoFormat = settings.autoFormat
        session.formatOnPaste = settings.formatOnPaste
        session.formatOptions = settings.formatOptions
        session.autoClosePairs = settings.autoClosePairs
        return session
    }

    /// Names the text of a tab as the window has it: another one when the text was set behind the editor.
    func textId(of tab: QueryTabModel) -> String { "\(tab.id.uuidString)-\(loads[tab.id] ?? 0)" }

    /// What stands beside the tab's editor: it previews in the tab's session and shows in the tab's pane.
    func assistant(of tab: QueryTabModel, core: Core) -> EditorAssistant {
        let session = session(of: tab, syntax: core.engine.syntax)
        let assistant: EditorAssistant
        if let known = assistants[tab.id] { assistant = known } else {
            assistant = EditorAssistant(session: session, syntax: core.engine.syntax)
            assistants[tab.id] = assistant
            assistant.onPopupChange = { [weak self] in self?.popupsChanged = true }
            assistant.onMarksChange = { [weak core] in core?.changed() }
            assistant.onPreviewChange = { [weak tab] state in
                guard let tab else {
                    if case .result(let handle, _, _) = state { handle.dispose() }
                    return
                }
                tab.previewChanged(state)
            }
            // What the preview is of (a statement, or a part of one that was chosen): the tab's pane names it, and it
            // is kept with the tab. A part chosen while the pane shows a run's result brings the preview back.
            assistant.onTargetChange = { [weak self, weak tab, weak core, weak assistant] target in
                guard let self, let tab, let core else { return }
                tab.previewTarget = target
                guard !self.restoringTarget else { return }
                let kept = target.map(PersistedPreviewTarget.init)
                if tab.savedPreviewTarget != kept {
                    tab.savedPreviewTarget = kept
                    core.model.scheduleSave()
                }
                if let assistant, !assistant.resultPaneShowsPreview, !tab.isRunning {
                    tab.showPreview()
                    assistant.resultPaneShowsPreview = tab.paneShowsPreview
                }
            }
            // (The part of a statement the preview was of when the tab was left: chosen again. A whole statement
            // needs no choosing: the preview follows the cursor.)
            if let kept = tab.savedPreviewTarget, kept.kind != PreviewTargetInfo.Kind.wholeStatement.rawValue,
               let info = kept.info(statementAt: { session.snapshot.statement(at: $0)?.index }) {
                restoringTarget = true
                assistant.selectPreviewTarget(info)
                restoringTarget = false
            }
        }
        assistant.resultPaneShowsPreview = tab.paneShowsPreview
        // (Remote files are previewed in this window once "Allow" was answered to the bar that asks.)
        let policy = settings.previewPolicy.allowingRemotePreviews(remotePreviewsAllowed)
        if assistant.liveQuery.policy != policy { assistant.liveQuery.policy = policy }
        if tab.previewPolicy != policy { tab.previewPolicy = policy }
        if assistant.isLivePreviewEnabled != settings.livePreview { assistant.isLivePreviewEnabled = settings.livePreview }
        if assistant.showsSignatureHelp != settings.showSignatureHelp { assistant.showsSignatureHelp = settings.showSignatureHelp }
        if assistant.showsHoverDocumentation != settings.showHoverDocumentation { assistant.showsHoverDocumentation = settings.showHoverDocumentation }
        assistant.attach(session: tab.session, catalog: core.model.instance?.catalog, completion: core.model.instance?.completion)
        return assistant
    }

    func forget(except tabs: [QueryTabModel]) {
        let ids = Set(tabs.map(\.id))
        sessions = sessions.filter { ids.contains($0.key) }
        for (id, assistant) in assistants where !ids.contains(id) { assistant.attach(session: nil, catalog: nil, completion: nil) }
        assistants = assistants.filter { ids.contains($0.key) }
        loads = loads.filter { ids.contains($0.key) }
    }

    func executed(_ tab: QueryTabModel, _ statement: StatementSpan, _ succeeded: Bool) {
        if let assistant = assistants[tab.id] { assistant.noteExecuted([statement], succeeded: succeeded) } else { sessions[tab.id]?.noteExecuted([statement], succeeded: succeeded) }
    }

    /// Tables were made or dropped (in whichever tab): names and previews are looked at again.
    func catalogChanged() {
        for assistant in assistants.values { assistant.catalogDidChange() }
    }

    /// The editor's line about the preview of a tab, and what its button says when statements above wait.
    func note(of tab: QueryTabModel) -> String? { assistants[tab.id]?.note }
    func pendingRun(of tab: QueryTabModel) -> (title: String, statements: [StatementSpan])? { assistants[tab.id]?.pendingRun }

    /// A run began or ended: the mark of the last error goes, or the new one comes.
    func tabChanged(_ tab: QueryTabModel) {
        guard let session = sessions[tab.id] else { return }
        let was = running.contains(tab.id)
        if tab.isRunning, !was {
            running.insert(tab.id)
            session.showRunError(nil, in: nil)
            note = nil
            assistants[tab.id]?.isRunInFlight = true
        } else if !tab.isRunning, was {
            running.remove(tab.id)
            if let last = tab.runs.last, case .failed(let error) = last.outcome { session.showRunError(error, in: last.statement) }
            assistants[tab.id]?.isRunInFlight = false
        }
    }
    private var running = Set<UUID>()
    private var restoringTarget = false
    /// "Allow" was answered to the question whether a remote file is previewed: for this window from now on
    /// (the setting stays what it is).
    var remotePreviewsAllowed = false

    /// What the line of crumbs under the editor says: "Preview of", then the whole query and the parts of it that
    /// hold the cursor (or the one that was chosen), the one that is previewed marked; `nil` while the statement
    /// has no parts and nothing is chosen. `part` is the chosen part's place in the text.
    func preview(of tab: QueryTabModel) -> [String: Any]? {
        guard let assistant = assistants[tab.id], assistant.hasPreviewParts else { return nil }
        let crumbs = assistant.crumbs
        guard !crumbs.isEmpty else { return nil }
        let label = PreviewCrumbLabel(isLive: assistant.isLivePreviewEnabled, paneShowsPreview: tab.paneShowsPreview)
        let current = assistant.liveQuery.target
        var out: [String: Any] = ["lead": label.leadIn, "narrowed": assistant.targeting.isNarrowed]
        out["crumbs"] = !label.showsCrumbs ? [] : crumbs.map { crumb -> [String: Any] in
            let isCurrent = current?.range == crumb.range && current?.kind == crumb.kind
            var entry: [String: Any] = ["title": crumb.title, "current": isCurrent, "strong": isCurrent && label.emphasisesCurrent, "enabled": crumb.unavailable == nil,
                                        "help": Editing.windowsKeys(label.help(for: crumb, isCurrent: isCurrent))]
            if let reason = crumb.unavailable { entry["unavailable"] = reason }
            return entry
        }
        if let part = assistant.targetedPart { out["part"] = [part.location, part.length] }
        return out
    }

    /// The Mac's keys for stepping into and out of a part, as this keyboard has them.
    static func windowsKeys(_ text: String) -> String {
        text.replacingOccurrences(of: "⌃⌘↓", with: "Ctrl+Shift+Down").replacingOccurrences(of: "⌃⌘↑", with: "Ctrl+Shift+Up")
    }

    func state(hasFormatter: Bool) -> [String: Any] {
        ["autoFormat": settings.autoFormat.rawValue, "formatOnPaste": settings.formatOnPaste, "autoClose": settings.autoClosePairs,
         "fontSize": fontSize, "defaultFontSize": Editing.defaultFontSize, "canFormat": hasFormatter,
         "livePreview": settings.livePreview, "signatureHelp": settings.showSignatureHelp, "hover": settings.showHoverDocumentation,
         "editorHeight": store.object(forKey: "WindowsEditorHeight") == nil ? 240 : max(60, store.integer(forKey: "WindowsEditorHeight"))]
    }

    func set(_ command: [String: Any]) {
        if let mode = (command["autoFormat"] as? String).flatMap(AutoFormatMode.init(rawValue:)) { settings.autoFormat = mode }
        if let value = (command["formatOnPaste"] as? NSNumber)?.boolValue { settings.formatOnPaste = value }
        if let value = (command["autoClose"] as? NSNumber)?.boolValue { settings.autoClosePairs = value }
        if let value = (command["fontSize"] as? NSNumber)?.intValue { fontSize = value }
        if let value = (command["livePreview"] as? NSNumber)?.boolValue { settings.livePreview = value }
        if let value = (command["signatureHelp"] as? NSNumber)?.boolValue { settings.showSignatureHelp = value }
        if let value = (command["hover"] as? NSNumber)?.boolValue { settings.showHoverDocumentation = value }
        // (How high the window's editor was left: the bar between it and the result.)
        if let value = (command["editorHeight"] as? NSNumber)?.intValue { store.set(max(60, value), forKey: "WindowsEditorHeight") }
    }
}

extension Core {
    /// A setting of the editor's was changed outside it (Settings, the menu): the selected tab's editor goes by it
    /// at once, not at its next key.
    func editorSettingsChanged() {
        guard let tab = model.selectedTab else { return }
        _ = editing.assistant(of: tab, core: self)
    }

    private static func json(_ edit: TextEdit?) -> [String: Any] {
        guard let edit else { return [:] }
        return ["edit": ["start": edit.range.location, "length": edit.range.length, "text": edit.replacement,
                         "selStart": edit.selection.location, "selLength": edit.selection.length] as [String: Any]]
    }

    private static func json(_ range: NSRange) -> [String: Any] { ["start": range.location, "length": range.length] }

    /// The Mac's keys in a line of the shared code, as this keyboard has them.
    static func keys(_ text: String) -> String {
        guard text.contains("⌘") || text.contains("⌃") else { return text }
        return text.replacingOccurrences(of: "⇧⌘↩", with: "Ctrl+Shift+Enter").replacingOccurrences(of: "⌘↩", with: "Ctrl+Enter")
    }

    /// The list of suggestions, the signature and the card of the selected tab, as the window draws them.
    private func assistState(_ assistant: EditorAssistant) -> [String: Any] {
        var answer: [String: Any] = [:]
        let completion = assistant.completion
        if completion.isVisible, let first = completion.items.first {
            let items: [[String: Any]] = completion.items.map { item in
                var row: [String: Any] = ["label": item.suggestion.label, "kind": item.suggestion.kind.rawValue,
                                          "matches": item.matches.flatMap { [$0.location, $0.length] }]
                if let detail = item.suggestion.detail { row["detail"] = detail }
                if let documentation = item.suggestion.documentation { row["doc"] = documentation }
                return row
            }
            answer["completion"] = ["items": items, "selected": completion.selectedIndex,
                                    "anchor": completion.selectedItem?.replaceStart ?? first.replaceStart] as [String: Any]
        }
        if let signature = assistant.signature {
            var shown: [String: Any] = ["name": signature.name, "text": signature.text, "anchor": signature.anchor, "way": signature.way, "ways": signature.ways]
            if let strong = signature.strong { shown["strongStart"] = strong.location; shown["strongLength"] = strong.length }
            if let counter = signature.counter { shown["counter"] = counter }
            answer["signature"] = shown
        }
        if let card = assistant.documentation {
            var shown: [String: Any] = ["name": card.name, "start": card.range.lowerBound, "length": card.range.count]
            if let signature = card.signature { shown["signature"] = signature }
            if let text = card.text { shown["text"] = text }
            answer["documentation"] = shown
        }
        return answer
    }

    private static func lines(_ text: String) -> String {
        text.contains("\r") ? text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n") : text
    }

    /// The colours of the editor in light and in dark: the design manual's, as the Mac app has them.
    static func palette(dark: Bool) -> [String: Any] {
        let palette = EditorPalette.palette(dark: dark)
        return ["background": EditorPalette.hex(palette.background), "foreground": EditorPalette.hex(palette.foreground), "error": EditorPalette.hex(palette.error),
                "roles": SyntaxRole.allCases.map { EditorPalette.hex(palette.color(of: $0)) }]
    }

    /// The editor's commands; `nil`: not one of them.
    func editorCall(_ name: String, _ command: [String: Any]) -> [String: Any]? {
        func number(_ key: String) -> Int { (command[key] as? NSNumber)?.intValue ?? 0 }
        func flag(_ key: String) -> Bool { (command[key] as? NSNumber)?.boolValue ?? false }
        func text(_ key: String) -> String { command[key] as? String ?? "" }
        if name == "editorPalette" { return Core.palette(dark: flag("dark")) }
        if name == "sqlColours" {
            // A statement that is shown outside the editor (in an answer), coloured as the editor colours it.
            let shown = Core.lines(text("text"))
            let view = EditorSession(text: shown, syntax: engine.syntax).view(of: NSRange(location: 0, length: (shown as NSString).length), selection: NSRange(location: 0, length: 0))
            var runs: [Int] = []
            for run in view.runs { runs.append(run.range.location); runs.append(run.range.length); runs.append(Int(run.role.rawValue)) }
            return ["runs": runs]
        }
        if name == "remoteConsent" {
            // The bar that asks before a remote file is previewed: "Allow" previews remote files in this window from
            // now on; "Not Now" leaves this statement alone until it is edited.
            if flag("allow") {
                editing.remotePreviewsAllowed = true
                editorSettingsChanged()
            } else {
                model.selectedTab?.consentDeclined = true
            }
            changed()
            return [:]
        }
        if name == "editorSet" {
            editing.set(command)
            editorSettingsChanged()
            changed()
            return [:]
        }
        guard ["edit", "caret", "editorKey", "pair", "format", "runScope", "cancel", "editorView", "statementStart",
               "editorAssist", "completionKey", "completionToggle", "completionSelect", "completionAccept", "commit", "signatureCycle",
               "hoverSubject", "hover", "hoverHide", "escape", "blur", "bracket", "expand", "renameName", "rename", "definition", "fix", "drop",
               "runPending", "previewStep", "previewAt", "previewCrumb"].contains(name) else { return nil }
        guard let tab = model.selectedTab else { return [:] }
        let assistant = editing.assistant(of: tab, core: self)
        let session = assistant.session
        func clamped(_ start: Int, _ length: Int) -> NSRange {
            let location = max(0, min(start, session.length))
            return NSRange(location: location, length: max(0, min(length, session.length - location)))
        }
        let selection = clamped(number("start"), number("length"))
        switch name {
        case "edit":
            // (One letter in a long text comes as what replaced which characters; `size` says how long the text is then.)
            let part = command["inserted"] != nil
            if part, session.length - number("removed") + (Core.lines(text("inserted")) as NSString).length != number("size") { return ["resend": true] }
            var origin = EditorSession.Origin.person
            switch text("origin") {
            case "typed": origin = .typed(text("typed"))
            case "deleted": origin = .deleted
            case "command": origin = .command
            case "formatter": origin = .formatter
            case "undone": origin = .undone
            default: break
            }
            editing.note = nil
            let length = part ? number("size") : (Core.lines(text("text")) as NSString).length
            let place = NSRange(location: max(0, min(number("start"), length)), length: 0)
            let chosen = NSRange(location: place.location, length: min(number("length"), length - place.location))
            let after: TextEdit?
            if part {
                let range = NSRange(location: max(0, min(number("at"), session.length)), length: max(0, number("removed")))
                guard range.location + range.length <= session.length else { return ["resend": true] }
                // A character that ends a word, typed while a row of the list is chosen: the row is taken first. (The
                // window says so before the character is in the text when it can, with `commit`; a character that
                // reaches the text box as text is there already, and the row is written in before it.) The same for
                // a bracket or a quote that brings its partner or steps over the one that is there.
                let typed = Core.lines(text("inserted"))
                if text("origin").isEmpty, range.length == 0, (typed as NSString).length == 1 {
                    // (Where it was typed: before the cursor. What changed says less: a bracket typed before a
                    // bracket is, to a comparison of the texts, a bracket after it.)
                    var at = range.location
                    let before = chosen.location - 1
                    if chosen.length == 0, before >= 0, before < at, (session.text as NSString).substring(with: NSRange(location: before, length: at - before)) == String(repeating: typed, count: at - before) { at = before }
                    var instead: (start: Int, length: Int, text: String, selection: NSRange)?
                    if let taken = assistant.commit(before: typed, selection: NSRange(location: at, length: 0)) {
                        let written = taken.edit.replacement + (taken.skip ? "" : typed)
                        instead = (taken.edit.range.location, taken.edit.range.length + 1, written, NSRange(location: taken.edit.range.location + (written as NSString).length, length: 0))
                    } else if let pair = session.pair(typed: typed, selection: NSRange(location: at, length: 0)), pair.range.location == at {
                        instead = (at, pair.range.length + 1, pair.replacement, pair.selection)
                    }
                    if let instead {
                        _ = assistant.edited(replacing: range, with: typed, selection: chosen, origin: origin)
                        tab.text = session.text
                        return ["edit": ["start": instead.start, "length": instead.length, "text": instead.text,
                                         "selStart": instead.selection.location, "selLength": instead.selection.length] as [String: Any],
                                "as": "typed", "typed": typed]
                    }
                }
                // A bracket or a quote typed over a selection goes around it. (The box has put the character in the
                // selection's place already: what was selected is written back between the two.)
                if text("origin").isEmpty, range.length > 0, (typed as NSString).length == 1,
                   let pair = session.pair(typed: typed, selection: range), pair.range == range {
                    _ = assistant.edited(replacing: range, with: typed, selection: chosen, origin: origin)
                    tab.text = session.text
                    return ["edit": ["start": range.location, "length": 1, "text": pair.replacement,
                                     "selStart": pair.selection.location, "selLength": pair.selection.length] as [String: Any],
                            "as": "typed", "typed": typed]
                }
                after = assistant.edited(replacing: range, with: typed, selection: chosen, origin: origin)
            } else {
                after = assistant.edited(replacing: nil, with: Core.lines(text("text")), selection: chosen, origin: origin)
            }
            tab.text = session.text
            tab.selection = place.location..<place.location
            return Core.json(after)
        case "caret":
            tab.selection = selection.location..<(selection.location + selection.length)
            // (The crumbs under the text lead to where the cursor is: the window hears when they are others.)
            func crumbs() -> [String] { assistant.hasPreviewParts ? assistant.crumbs.map { "\($0.title) \($0.range)" } : [] }
            let before = crumbs()
            let moved = Core.json(assistant.cursorMoved(to: selection))
            if crumbs() != before { changed() }
            return moved
        case "editorKey":
            guard let key = EditorSession.Key(rawValue: text("key")) else { return [:] }
            return Core.json(session.key(key, selection: selection))
        case "pair":
            return Core.json(session.pair(typed: text("typed"), selection: selection))
        case "format":
            let result = session.format(flag("all") ? .all : .selectionOrStatement, selection: selection)
            editing.note = result.note
            changed()
            var answer = Core.json(result.edit)
            answer["found"] = result.found
            if let note = result.note { answer["note"] = note }
            return answer
        case "runScope":
            guard !tab.isRunning else { return ["count": 0, "running": true] }
            let statements = session.statements(for: text("scope") == "all" ? .all : .statementOrSelection, selection: selection)
            if !statements.isEmpty { tab.run(statements) }
            changed()
            return ["count": statements.count]
        case "cancel":
            if tab.isRunning { tab.cancelRun() }
            changed()
            return [:]
        case "statementStart":
            guard let place = session.statementStart(from: selection.location, forward: flag("forward")) else { return [:] }
            return ["at": place]
        case "editorView":
            let view = session.view(of: clamped(number("from"), number("count")), selection: selection)
            var answer: [String: Any] = [:]
            var runs: [Int] = []
            runs.reserveCapacity(view.runs.count * 3)
            for run in view.runs { runs.append(run.range.location); runs.append(run.range.length); runs.append(Int(run.role.rawValue)) }
            answer["runs"] = runs
            answer["marks"] = view.marks.flatMap { [$0.location, $0.isDone ? 1 : 0, $0.isNeeded ? 1 : 0] }
            // (The part of a statement that is previewed alone: tinted.)
            if let part = assistant.targetedPart { answer["part"] = [part.location, part.length] }
            // (A run's error first, then what the live preview says about the statement that is being written.)
            let errors: [[String: Any]] = [view.error, view.liveError].compactMap { $0 }.map {
                ["start": $0.range.location, "length": $0.range.length, "message": $0.message, "beside": $0.beside, "fix": session.fixTitle(for: $0) ?? ""]
            }
            if !errors.isEmpty { answer["errors"] = errors }
            if let statement = view.statement { answer["statement"] = [statement.location, statement.length] }
            if let pair = view.brackets { answer["brackets"] = [pair.0.location, pair.1.location] }
            return answer
        case "editorAssist":
            return assistState(assistant)
        case "completionKey":
            guard let key = EditorAssistant.CompletionKey(rawValue: text("key")) else { return [:] }
            let result = assistant.completionKey(key, selection: selection)
            var answer = Core.json(result.edit)
            answer["handled"] = result.handled
            return answer
        case "completionToggle":
            assistant.toggleCompletion(at: selection)
            return [:]
        case "completionSelect":
            assistant.selectCompletion(number("index"))
            return [:]
        case "completionAccept":
            if command["index"] != nil { assistant.selectCompletion(number("index")) }
            return Core.json(assistant.accept(at: selection))
        case "commit":
            guard let result = assistant.commit(before: text("typed"), selection: selection) else { return [:] }
            var answer = Core.json(result.edit)
            answer["skip"] = result.skip
            return answer
        case "signatureCycle":
            return ["handled": assistant.cycleSignature(forward: flag("forward"))]
        case "hoverSubject":
            guard command["at"] != nil, let subject = assistant.documentationSubject(at: number("at")) else { return [:] }
            return Core.json(subject)
        case "hover":
            return ["shown": assistant.showDocumentation(at: number("at"), asked: flag("asked"))]
        case "hoverHide":
            assistant.hideDocumentation()
            return [:]
        case "escape":
            return ["handled": assistant.cancel()]
        case "previewStep":
            // One step into the statement, towards the cursor (a CTE, a subquery, a branch is previewed alone), or out.
            return ["handled": assistant.narrowPreview(inwards: flag("inwards"))]
        case "previewAt":
            // A click with Ctrl: the innermost part there is previewed.
            return ["handled": assistant.choosePreview(at: max(0, min(number("at"), session.length)))]
        case "previewCrumb":
            assistant.chooseCrumb(number("index"))
            return [:]
        case "blur":
            assistant.resigned()
            return [:]
        case "bracket":
            guard let place = session.matchingBracket(from: selection.location) else { return [:] }
            return ["at": place]
        case "expand":
            guard let range = flag("shrink") ? session.shrinkSelection(selection) : session.expandSelection(selection) else { return [:] }
            return Core.json(range)
        case "renameName":
            guard let known = session.renamableName(at: selection.location) else { return [:] }
            return ["name": known]
        case "rename":
            let edit = session.rename(at: selection.location, to: text("name"))
            if edit != nil { assistant.completion.dismiss() }
            return Core.json(edit)
        case "definition":
            // (A name the statement defines: that place. A table or a view of the catalog: the sidebar shows it.)
            switch assistant.definition(at: selection.location) {
            case .place(let range)?: return Core.json(NSRange(range))
            case .table(let path)?: return revealInSidebar(path) ? ["sidebar": path] : [:]
            case nil: return [:]
            }
        case "fix":
            guard let fix = session.errorFix(at: selection.location) else { return [:] }
            var answer = flag("apply") ? Core.json(fix.edit) : [:]
            if flag("apply") { assistant.completion.dismiss() }
            answer["title"] = fix.title
            return answer
        case "drop":
            // (Paths as DuckDB writes them on every system: with forward slashes.)
            let paths = (command["paths"] as? [String] ?? []).map { $0.replacingOccurrences(of: "\\", with: "/") }
            guard !paths.isEmpty else { return [:] }
            return Core.json(session.drop(files: paths, at: max(0, min(number("at"), session.length))))
        case "runPending":
            guard !tab.isRunning, let pending = assistant.pendingRun else { return ["count": 0] }
            // (Not shown: the pane keeps what it has, and then shows the preview these statements were needed for.)
            tab.run(pending.statements, showing: false)
            changed()
            return ["count": pending.statements.count]
        default:
            return nil
        }
    }
}
#endif
