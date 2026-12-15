// The editor of a query tab without its view: the text with its tokens and statements, what the keys of an
// editor do to it, when it is formatted by itself, which statements a command runs, which were run, and where
// an error is marked. A window whose text control is the system's own (the window of dux for Windows) keeps
// one of these beside the control: it says what was typed and where the cursor is, and gets back the change
// to make and what to draw. The rules are the Mac editor's, whose view controller holds them for AppKit's
// text view; the commands themselves (`EditorCommands`, `EngineFormatter`, `RunRequest`, `ExecutionLedger`)
// are the same code.
import DuckDBEngine
import Foundation

public final class EditorSession {
    /// A key that changes the text by a rule of the editor's.
    public enum Key: String, Sendable { case newline, indent, outdent, comment, backspace }

    /// How a change of the text came about.
    public enum Origin: Equatable, Sendable {
        /// The control's own typing, deleting or pasting: which of them is read off the change.
        case person
        /// A character was typed and the editor made the change for it (a bracket that brought its partner).
        case typed(String)
        /// A key deleted (a pair of brackets).
        case deleted
        /// A command of the editor's (a new line with its indent, a comment, Format SQL).
        case command
        /// The formatter's own change: it is not formatted again.
        case formatter
        /// Undo or redo.
        case undone
    }

    /// A mark under a piece of the text that is wrong, with DuckDB's message.
    public struct ErrorMark: Equatable, Sendable {
        public var range: NSRange
        public var message: String
        /// What is said beside the line: the message's first line and, when DuckDB proposes something, that line.
        public var beside: String { EditorSession.beside(message) }
    }

    /// A statement that changes the session, at the line it starts on.
    public struct RunMark: Equatable, Sendable {
        public var location: Int
        public var isDone: Bool
        /// The statement that is previewed waits for this one: it has to be run first.
        public var isNeeded = false
    }

    /// What to draw for a stretch of the text.
    public struct View: Sendable {
        public var runs: [ColorRun] = []
        public var marks: [RunMark] = []
        public var error: ErrorMark?
        /// What the live preview says is wrong with the statement that is being written.
        public var liveError: ErrorMark?
        /// The statement the cursor is in.
        public var statement: NSRange?
        /// The bracket at the cursor and its partner.
        public var brackets: (NSRange, NSRange)?
    }

    public var autoFormat = AutoFormatMode.asYouType
    public var formatOnPaste = true
    public var formatOptions = SQLFormatOptions.standard
    public var autoClosePairs = true

    /// A statement longer than this is not formatted by itself (the command does it).
    public static let liveFormatLimit = 20_000
    /// While typing, the statement is laid out again at every word that is finished: only while that is quick.
    public static let typingFormatLimit = 4_000

    private let syntax: any SQLSyntax
    private let storage = NSMutableString(string: "")
    private var units: [UInt16] = []
    public private(set) var snapshot: SyntaxSnapshot
    private lazy var formatter = EngineFormatter(syntax: syntax)
    private lazy var canon = SQLCanon(syntax: syntax)
    private lazy var ledger: ExecutionLedger = { [canon] in ExecutionLedger(canonical: { canon.key($0) }) }()
    private var kinds: [String: StatementKind] = [:]
    private var names: [String: [(range: UTF16Range, isName: Bool)]] = [:]
    public private(set) var error: ErrorMark?
    /// The live preview's error (`showLiveError`); not drawn while `hidesLiveError` (the list of suggestions is
    /// open: the word under the cursor is half typed).
    public private(set) var liveError: ErrorMark?
    public var hidesLiveError = false
    /// The statements (by index) the previewed statement waits for: their marks say so.
    public var neededStatements = Set<Int>()
    /// What the last change of the text replaced: the new characters' range and how many were there before.
    public private(set) var lastChange: (edited: NSRange, removed: Int)?
    /// Counts the changes of the text.
    public private(set) var generation = 0
    /// The selections Expand Selection grew from, for Shrink Selection.
    private var selectionSteps: [NSRange] = []
    private var lastExpanded: NSRange?

    private var unfinishedWord: Int?
    private var leftAlone = Set<String>()
    private var lastAutomatic: (generation: Int, key: String)?
    private var lastLive: (generation: Int, statement: Int)?
    private var pausedStatement: Int?

    public init(text: String = "", syntax: any SQLSyntax) {
        self.syntax = syntax
        snapshot = SyntaxSnapshot(source: storage, tokens: [], statements: [])
        if !text.isEmpty { _ = replaceText(text) }
    }

    public var text: String { storage as String }
    public var length: Int { storage.length }
    /// Whether the engine has a formatter.
    public var hasFormatter: Bool { formatter.isAvailable }

    // MARK: the text

    /// The text is now `text`. Returns the new characters' range and how many were replaced, or `nil` when
    /// nothing changed.
    private func replaceText(_ text: String) -> (edited: NSRange, removed: Int)? {
        let new = Array(text.utf16)
        let shortest = min(units.count, new.count)
        var prefix = 0
        while prefix < shortest, units[prefix] == new[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shortest - prefix, units[units.count - 1 - suffix] == new[new.count - 1 - suffix] { suffix += 1 }
        let removed = units.count - prefix - suffix, inserted = new.count - prefix - suffix
        return replace(NSRange(location: prefix, length: removed), with: Array(new[prefix..<(prefix + inserted)]))
    }

    /// The characters of `range` are now `new`. Returns the new characters' range and how many were replaced,
    /// or `nil` when nothing changed.
    private func replace(_ range: NSRange, with new: [UInt16]) -> (edited: NSRange, removed: Int)? {
        let prefix = range.location, removed = range.length, inserted = new.count
        guard removed > 0 || inserted > 0 else { return nil }
        storage.replaceCharacters(in: range, with: String(decoding: new, as: UTF16.self))
        units.replaceSubrange(prefix..<(prefix + removed), with: new)
        let edited = NSRange(location: prefix, length: inserted)
        if snapshot.apply(edited: edited, delta: inserted - removed, syntax: syntax) == nil {
            let tokens = syntax.tokens(in: storage as String)
            snapshot = SyntaxSnapshot(source: storage, tokens: tokens, statements: SyntaxSnapshot.statements(of: tokens[...], in: storage, firstIndex: 0))
        }
        error = moved(error, edited: edited, removed: removed)
        liveError = moved(liveError, edited: edited, removed: removed)
        lastChange = (edited, removed)
        generation += 1
        if names.count > 400 { names.removeAll() }
        if kinds.count > 2_000 { kinds.removeAll() }
        return (edited, removed)
    }

    /// The mark moves with the text before it; an edit that touches it removes it.
    private func moved(_ mark: ErrorMark?, edited: NSRange, removed: Int) -> ErrorMark? {
        guard var mark else { return nil }
        let oldEnd = edited.location + removed
        if oldEnd <= mark.range.location {
            mark.range.location += edited.length - removed
        } else if edited.location < mark.range.location + mark.range.length || mark.range.length == 0 {
            return nil
        }
        return mark
    }

    /// Another text altogether (another file in the tab): nothing is formatted.
    public func load(_ text: String) {
        _ = replaceText(text)
        unfinishedWord = nil
        lastLive = nil
        lastAutomatic = nil
    }

    /// The text changed in the control. Returns the change the editor makes by itself after it (formatting),
    /// to be made in the control and reported with `.formatter`.
    public func edited(_ text: String, selection: NSRange, origin: Origin = .person) -> TextEdit? {
        guard let change = replaceText(text) else { return nil }
        return changed(change, selection: selection, origin: origin)
    }

    /// The same, told as what replaced which characters: a long text need not come whole for one letter.
    /// (`range` and `inserted` are what is left of the change without the characters that stayed at its two ends.)
    public func edited(replacing range: NSRange, with inserted: String, selection: NSRange, origin: Origin = .person) -> TextEdit? {
        guard range.location >= 0, range.length >= 0, range.location + range.length <= units.count,
              let change = replace(range, with: Array(inserted.utf16)) else { return nil }
        return changed(change, selection: selection, origin: origin)
    }

    private func changed(_ change: (edited: NSRange, removed: Int), selection: NSRange, origin: Origin) -> TextEdit? {
        switch origin {
        case .formatter:
            return nil
        case .undone:
            // Undone: the formatter keeps out until the next edit; and when what was undone was a formatting
            // of its own, that statement is left alone until it is edited.
            if let last = lastAutomatic, last.generation + 1 == generation { leftAlone.insert(last.key) }
            if let last = lastLive, last.generation + 1 == generation { pausedStatement = snapshot.statement(at: last.statement)?.index }
            lastLive = nil
            lastAutomatic = nil
            unfinishedWord = nil
            return nil
        default:
            break
        }
        guard selection.length == 0, hasFormatter else { return nil }
        let caret = selection.location
        var typed: String?
        var isTyping = false
        switch origin {
        case .typed(let character):
            typed = character
            isTyping = true
        case .deleted:
            isTyping = true
        case .person:
            let inserted = String(decoding: units[change.edited.location..<(change.edited.location + change.edited.length)], as: UTF16.self)
            if change.removed == 0, inserted.count == 1, inserted != "\n" {
                typed = inserted
                isTyping = true
            } else if change.edited.length == 0 {
                isTyping = true
            }
        default:
            break
        }
        guard isTyping else {
            // Text that arrived in one piece: a paste, an insert.
            guard change.edited.length > 1 else { return nil }
            if formatOnPaste, origin == .person, let edit = formatPasted(change.edited) { return edit }
            return autoFormat == .asYouType ? formatWhileTyping(caret) : nil
        }
        switch autoFormat {
        case .asYouType:
            if let typed {
                // Inside a word nothing is moved.
                if typed.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) || $0 == "_" }) {
                    noteUnfinishedWord(at: caret)
                    return nil
                }
                if typed == ";" { return formatFinished(endingAt: caret, quietly: true) }
            }
            return formatWhileTyping(caret)
        case .onStatementEnd:
            return typed == ";" ? formatFinished(endingAt: caret, quietly: false) : nil
        case .onRun, .never:
            return nil
        }
    }

    /// The cursor moved without an edit: a word it was in while typing is finished now.
    public func cursorMoved(to selection: NSRange) -> TextEdit? {
        guard autoFormat == .asYouType, let word = unfinishedWord else { return nil }
        if let index = snapshot.tokenIndex(at: word), selection.length == 0, selection.location >= snapshot.tokens[index].range.lowerBound,
           selection.location <= snapshot.tokens[index].range.upperBound { return nil }
        unfinishedWord = nil
        guard let statement = snapshot.statement(at: word), statement.range.contains(word), pausedStatement != statement.index,
              statement.range.count <= EditorSession.liveFormatLimit, !isFormattingOff(for: statement), !leftAlone.contains(canon.key(statement.text)),
              let formatted = settledFormat(statement.text) else { return nil }
        lastAutomatic = (generation + 1, canon.key(formatted))
        return replacement(NSRange(statement.range), statement.text, with: formatted, selection: selection)
    }

    // MARK: keys

    /// What a key does, when the editor has a rule for it; `nil`: the control's own.
    public func key(_ key: Key, selection: NSRange) -> TextEdit? {
        switch key {
        case .newline: return EditorCommands.newline(in: storage, selection: selection)
        case .indent: return EditorCommands.indent(in: storage, selection: selection)
        case .outdent: return EditorCommands.outdent(in: storage, selection: selection)
        case .comment: return EditorCommands.toggleComment(in: storage, selection: selection)
        case .backspace:
            guard selection.length == 0 else { return nil }
            if autoFormat == .asYouType, let target = backspaceMove(from: selection.location) {
                return TextEdit(range: NSRange(location: target, length: 0), replacement: "", selection: NSRange(location: target, length: 0))
            }
            return autoClosePairs ? EditorCommands.deletePair(at: selection.location, in: snapshot) : nil
        }
    }

    /// A character is about to be typed: the change to make instead (a bracket or a quote that brings its
    /// partner, wraps the selection, or steps over the partner that is there), or `nil` for plain typing.
    public func pair(typed: String, selection: NSRange) -> TextEdit? {
        guard autoClosePairs else { return nil }
        return EditorCommands.pair(typed: typed, selection: selection, in: snapshot)
    }

    private func backspaceMove(from location: Int) -> Int? {
        EditorCommands.backspaceMove(from: location, in: snapshot) { statement in
            guard !isFormattingOff(for: statement), statement.range.count <= EditorSession.liveFormatLimit else { return false }
            var text = statement.text
            while let last = text.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) { text.unicodeScalars.removeLast() }
            return formatter.guards(for: text).isEmpty && formatter.format(text, options: formatOptions) == text
        }
    }

    /// Where the next statement, or the one before, starts.
    public func statementStart(from offset: Int, forward: Bool) -> Int? {
        QueryNavigation.statementStart(from: offset, forward: forward, in: snapshot)
    }

    // MARK: formatting

    /// Format SQL (the statements the selection touches) and Format All SQL: the change, and what is to be
    /// said when statements were left as they are.
    public func format(_ scope: FormatScope, selection: NSRange) -> (edit: TextEdit?, note: String?, found: Bool) {
        let range: NSRange
        switch scope {
        case .all:
            range = NSRange(location: 0, length: storage.length)
        case .selectionOrStatement:
            let statements = snapshot.statements(touching: selection)
            guard let first = statements.first, let last = statements.last else { return (nil, nil, false) }
            range = NSRange(first.range.lowerBound..<last.range.upperBound)
        }
        let original = storage.substring(with: range)
        let result = formatter.format(original, options: formatOptions) as SQLFormatResult
        let note = result.untouched == 0 ? nil
            : (result.statements == 1 ? "Not formatted: the statement does not parse" : "\(result.untouched) of \(result.statements) statements were not formatted: they do not parse")
        guard result.text != original else { return (nil, note, true) }
        return (replacement(range, original, with: result.text, selection: selection), note, true)
    }

    /// `new` in place of `old` (the text of `range`), changing only what differs, with the cursor where it was
    /// among the tokens (or at `caret`).
    private func replacement(_ range: NSRange, _ old: String, with new: String, caret: Int? = nil, selection: NSRange) -> TextEdit {
        let before = Array(old.utf16), after = Array(new.utf16)
        let shortest = min(before.count, after.count)
        var prefix = 0
        while prefix < shortest, before[prefix] == after[prefix] { prefix += 1 }
        var suffix = 0
        while suffix < shortest - prefix, before[before.count - 1 - suffix] == after[after.count - 1 - suffix] { suffix += 1 }
        var location = caret ?? selection.location
        if caret == nil {
            if selection.location >= range.location + range.length {
                location = selection.location + after.count - before.count
            } else if selection.location > range.location {
                location = range.location + formatter.position(of: selection.location - range.location, in: old, after: new)
            }
        }
        return TextEdit(range: NSRange(location: range.location + prefix, length: before.count - prefix - suffix),
                        replacement: String(decoding: after[prefix..<(after.count - suffix)], as: UTF16.self),
                        selection: NSRange(location: max(0, min(location, storage.length + after.count - before.count)), length: 0))
    }

    /// Whether a `-- fmt: off` comment above `statement` (and no `-- fmt: on` behind it) asks for it to be left.
    private func isFormattingOff(for statement: StatementSpan) -> Bool {
        var index = snapshot.tokenIndexes(in: 0..<statement.range.lowerBound).upperBound - 1
        var looked = 0
        while index >= 0, looked < 2_000 {
            let token = snapshot.tokens[index]
            if token.kind == .comment {
                let text = snapshot.lexeme(token).lowercased()
                if text.range(of: "fmt:\\s*off", options: .regularExpression) != nil { return true }
                if text.range(of: "fmt:\\s*on", options: .regularExpression) != nil { return false }
            }
            index -= 1
            looked += 1
        }
        return false
    }

    private func settledFormat(_ text: String) -> String? {
        guard formatter.guards(for: text).isEmpty, let formatted = formatter.format(text, options: formatOptions) as String?, formatted != text else { return nil }
        return formatted
    }

    private func noteUnfinishedWord(at caret: Int) {
        if let index = snapshot.tokenIndex(at: caret, touchingEnd: true), [.keyword, .identifier].contains(snapshot.tokens[index].kind), snapshot.tokens[index].range.upperBound == caret {
            unfinishedWord = snapshot.tokens[index].range.lowerBound
        } else {
            unfinishedWord = nil
        }
    }

    /// The statement the cursor is in, kept in shape while it is typed.
    private func formatWhileTyping(_ caret: Int) -> TextEdit? {
        guard let statement = snapshot.statement(at: caret), caret >= statement.range.lowerBound else { return nil }
        if let paused = pausedStatement {
            if paused == statement.index { return nil }
            pausedStatement = nil
        }
        let lower = statement.range.lowerBound
        var upper = statement.range.upperBound
        if caret > upper {
            // Behind the statement, with nothing but white space typed since: still in it.
            let between = storage.substring(with: NSRange(location: upper, length: caret - upper))
            guard between.unicodeScalars.allSatisfy({ CharacterSet.whitespacesAndNewlines.contains($0) }) else { return nil }
            upper = caret
        }
        guard upper - lower <= EditorSession.typingFormatLimit, !isFormattingOff(for: statement) else { return nil }
        let text = storage.substring(with: NSRange(location: lower, length: upper - lower))
        noteUnfinishedWord(at: caret)
        guard let live = formatter.formatLive(text, caret: caret - lower, options: formatOptions) else { return nil }
        if let word = unfinishedWord { unfinishedWord = lower + formatter.position(of: word - lower, in: text, after: live.text) }
        lastLive = (generation + 1, lower)
        return replacement(NSRange(location: lower, length: upper - lower), text, with: live.text, caret: lower + live.caret, selection: NSRange(location: caret, length: 0))
    }

    /// The statement that ends before `caret` (its semicolon was just typed), with every word finished.
    private func formatFinished(endingAt caret: Int, quietly: Bool) -> TextEdit? {
        guard let statement = snapshot.statement(at: caret), statement.range.count <= EditorSession.liveFormatLimit,
              !isFormattingOff(for: statement), !leftAlone.contains(canon.key(statement.text)), !(quietly && pausedStatement == statement.index) else { return nil }
        var formatted: String?
        if quietly {
            formatted = settledFormat(statement.text)
        } else {
            // At the end of a statement, as the command does it: only what parses.
            let result = formatter.format(statement.text, options: formatOptions) as SQLFormatResult
            formatted = result.untouched == 0 && result.text != statement.text ? result.text : nil
        }
        guard let formatted else { return nil }
        lastAutomatic = (generation + 1, canon.key(formatted))
        return replacement(NSRange(statement.range), statement.text, with: formatted, selection: NSRange(location: caret, length: 0))
    }

    /// Pasted text that is whole statements is formatted as the command would.
    private func formatPasted(_ pasted: NSRange) -> TextEdit? {
        let start = pasted.location, end = pasted.location + pasted.length
        var first: StatementSpan?, last: StatementSpan?
        for statement in snapshot.statements where statement.range.upperBound > start && statement.range.lowerBound < end {
            guard statement.range.lowerBound >= start, statement.range.upperBound <= end else { return nil }
            if first == nil { first = statement }
            last = statement
        }
        guard let first, let last, last.range.upperBound - first.range.lowerBound <= 10 * EditorSession.liveFormatLimit else { return nil }
        let range = NSRange(first.range.lowerBound..<last.range.upperBound)
        let text = storage.substring(with: range)
        let result = formatter.format(text, options: formatOptions) as SQLFormatResult
        guard result.text != text else { return nil }
        return replacement(range, text, with: result.text, selection: NSRange(location: end, length: 0))
    }

    // MARK: running

    /// The statements a command runs: the one the cursor is in or all the selection touches; or all.
    public func statements(for scope: RunScope, selection: NSRange) -> [StatementSpan] {
        switch scope {
        case .all: return snapshot.statements
        case .statementOrSelection: return snapshot.statements(touching: selection)
        }
    }

    public func noteExecuted(_ statements: [StatementSpan], succeeded: Bool) {
        ledger.record(statements, succeeded: succeeded)
    }

    /// Another session: nothing was run in it.
    public func resetExecuted() { ledger.reset() }

    private func kind(of statement: String) -> StatementKind {
        if let known = kinds[statement] { return known }
        let kind = syntax.kind(of: statement)
        kinds[statement] = kind
        return kind
    }

    /// A run failed (`error`'s range is inside `statement`), or a run starts (`nil`).
    public func showRunError(_ failure: SQLError?, in statement: StatementSpan?) {
        guard let failure, let statement, statement.range.upperBound <= storage.length,
              storage.substring(with: NSRange(statement.range)) == statement.text else {
            error = nil
            return
        }
        var range: NSRange
        if let place = failure.range, place.lowerBound >= 0, statement.range.lowerBound + place.upperBound <= storage.length {
            range = NSRange(location: statement.range.lowerBound + place.lowerBound, length: place.count)
        } else {
            // Without a place: the statement's first line.
            let line = storage.lineRange(for: NSRange(location: statement.range.lowerBound, length: 0))
            var end = min(line.location + line.length, statement.range.upperBound)
            while end > statement.range.lowerBound, let scalar = Unicode.Scalar(storage.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(scalar) { end -= 1 }
            range = NSRange(location: statement.range.lowerBound, length: end - statement.range.lowerBound)
        }
        error = ErrorMark(range: firstLine(of: range), message: failure.description)
    }

    /// Only the first line of a mark is drawn.
    private func firstLine(of range: NSRange) -> NSRange {
        var range = range
        let line = storage.lineRange(for: NSRange(location: range.location, length: 0))
        var lineEnd = line.location + line.length
        while lineEnd > line.location {
            let unit = storage.character(at: lineEnd - 1)
            guard unit == 0x0A || unit == 0x0D else { break }
            lineEnd -= 1
        }
        if range.location + range.length > lineEnd { range.length = max(0, lineEnd - range.location) }
        return range
    }

    /// The live preview says the statement is wrong (`failure`'s range is in the whole text; without one, the
    /// first line of `fallback`), or says so no longer (`nil`).
    public func showLiveError(_ failure: SQLError?, fallback: NSRange?) {
        guard let failure else {
            liveError = nil
            return
        }
        let length = storage.length
        var range = NSRange(location: 0, length: 0)
        if let place = failure.range {
            let lower = max(0, min(place.lowerBound, length))
            range = NSRange(location: lower, length: max(0, min(place.upperBound, length) - lower))
        } else if let fallback {
            let lower = max(0, min(fallback.location, length)), upper = max(lower, min(fallback.location + fallback.length, length))
            let line = storage.lineRange(for: NSRange(location: lower, length: 0))
            var end = min(line.location + line.length, upper)
            while end > lower, let scalar = Unicode.Scalar(storage.character(at: end - 1)), CharacterSet.whitespacesAndNewlines.contains(scalar) { end -= 1 }
            range = NSRange(location: lower, length: end - lower)
        }
        liveError = ErrorMark(range: firstLine(of: range), message: failure.description)
    }

    // MARK: what was run, and what waits for it

    /// The statements that change the session and were not run: all of them, or those above `statement`.
    public func pending(before statement: StatementSpan? = nil, reach: Int? = nil) -> [StatementSpan] {
        ledger.pending(in: snapshot, before: statement, reach: reach, kind: kind(of:))
    }

    public func wasExecuted(_ statement: StatementSpan) -> Bool { ledger.wasExecuted(statement) }

    public func changesTheSession(_ statement: StatementSpan) -> Bool { ExecutionLedger.changesTheSession(kind(of: statement.text)) }

    /// Whether two statements are the same to DuckDB (white space, comments and the case of keywords apart).
    public func isSame(_ a: StatementSpan, _ b: StatementSpan) -> Bool { canon.key(a.text) == canon.key(b.text) }

    // MARK: navigation, renaming, the fix of an error, files

    /// Where the cursor goes from a bracket to its partner: behind a closing one, before an opening one.
    public func matchingBracket(from location: Int) -> Int? {
        guard let pair = EditorCommands.matchingPair(at: location, in: snapshot) else { return nil }
        let near = abs(pair.0.location - location) <= 1 ? pair.1 : pair.0
        return near.location > min(pair.0.location, pair.1.location) ? near.location + 1 : near.location
    }

    /// The selection one step larger by structure (the word, what is in the parentheses, the statement, all).
    public func expandSelection(_ selection: NSRange) -> NSRange? {
        guard let wider = QueryNavigation.expanded(selection, in: snapshot) else { return nil }
        if lastExpanded != selection { selectionSteps = [] }
        selectionSteps.append(selection)
        lastExpanded = wider
        return wider
    }

    /// Back one step of `expandSelection`, while the selection is still the one it made.
    public func shrinkSelection(_ selection: NSRange) -> NSRange? {
        guard lastExpanded == selection, let back = selectionSteps.popLast(), back.location + back.length <= storage.length else { return nil }
        lastExpanded = back
        return back
    }

    /// The name of the CTE or alias at `location`, which Rename renames.
    public func renamableName(at location: Int) -> String? { QueryNavigation.symbol(at: location, in: snapshot)?.name }

    public func rename(at location: Int, to newName: String) -> TextEdit? { QueryNavigation.rename(at: location, to: newName, in: snapshot) }

    /// Where the CTE or alias at `location` is defined.
    public func definition(at location: Int) -> NSRange? { QueryNavigation.symbol(at: location, in: snapshot).map { NSRange($0.definition) } }

    /// The fix for the error on the cursor's line (a run's error first), if its message has one.
    public func errorFix(at location: Int) -> (title: String, edit: TextEdit)? {
        guard storage.length > 0 else { return nil }
        let line = storage.lineRange(for: NSRange(location: min(max(0, location), storage.length), length: 0))
        for mark in [error, liveError].compactMap({ $0 }) where NSIntersectionRange(mark.range, line).length > 0 || NSLocationInRange(mark.range.location, line) {
            if let fix = ErrorFix.fix(message: mark.message, marked: mark.range, in: snapshot) { return fix }
        }
        return nil
    }

    /// The fix the message of a mark carries: what to say beside it.
    public func fixTitle(for mark: ErrorMark) -> String? { ErrorFix.fix(message: mark.message, marked: mark.range, in: snapshot)?.title }

    /// What dropping files at `location` puts into the text.
    public func drop(files paths: [String], at location: Int) -> TextEdit { EditorCommands.drop(files: paths, at: location, in: snapshot) }

    static func beside(_ message: String) -> String {
        let lines = message.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard let first = lines.first else { return message }
        guard let proposal = lines.dropFirst().first(where: { $0.hasPrefix("Did you mean ") || $0.hasPrefix("Candidate ") }) else { return first }
        return first + " " + proposal
    }

    // MARK: what to draw

    /// The colours, marks and the error of `range` (what is on screen), with the cursor at `selection`.
    public func view(of range: NSRange, selection: NSRange) -> View {
        var view = View()
        let lower = max(0, min(range.location, storage.length)), upper = max(lower, min(range.location + range.length, storage.length))
        var runs = SyntaxColoring.runs(in: snapshot, range: lower..<upper)
        for statement in snapshot.statements where statement.range.lowerBound < upper && statement.range.upperBound > lower {
            // A keyword that DuckDB takes for a name where it stands is written as a name.
            if statement.range.count <= 4_000 {
                let doubtful: [(range: UTF16Range, isName: Bool)]
                if let known = names[statement.text] { doubtful = known } else {
                    doubtful = SemanticColoring.doubtfulKeywords(in: statement.text, tokens: syntax.tokens(in: statement.text), syntax: syntax)
                    names[statement.text] = doubtful
                }
                let plain = Set(doubtful.filter(\.isName).map { $0.range.lowerBound + statement.range.lowerBound })
                if !plain.isEmpty { runs.removeAll { (run: ColorRun) -> Bool in run.role == SyntaxRole.keyword && plain.contains(run.range.location) } }
            }
            if ExecutionLedger.changesTheSession(kind(of: statement.text)) {
                view.marks.append(RunMark(location: statement.range.lowerBound, isDone: ledger.wasExecuted(statement), isNeeded: neededStatements.contains(statement.index)))
            }
        }
        view.runs = runs
        view.error = error
        view.liveError = hidesLiveError ? nil : liveError
        if let statement = snapshot.statements(touching: NSRange(location: selection.location, length: 0)).first { view.statement = NSRange(statement.range) }
        if selection.length == 0 { view.brackets = EditorCommands.matchingPair(at: selection.location, in: snapshot) }
        return view
    }
}
