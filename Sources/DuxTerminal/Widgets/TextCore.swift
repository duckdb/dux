// A text that is being edited, without a view: the characters, the selection, moving and
// deleting by character, word and line, and undo. Offsets are UTF-16 code units, as
// everywhere in Workbench. The SQL editor, the question field of Ask and the fields of the
// sheets all stand on this.
import Foundation
import TerminalKit
import Workbench

@MainActor
public final class TextCore {
    public enum Movement {
        case left, right, wordLeft, wordRight, up, down, lineStart, lineEnd, documentStart, documentEnd
        case pageUp(Int), pageDown(Int)
    }

    private enum EditKind { case typing, deleting, other }

    private struct UndoStep {
        /// Where the new text is, in the text after the edit.
        var range: NSRange
        var removed: String
        var inserted: String
        var before: (anchor: Int, head: Int)
        var after: (anchor: Int, head: Int)
        var kind: EditKind
        var time: TimeInterval
    }

    /// The characters. Read in place (`SyntaxSnapshot` does); change them only through this class.
    public let storage = NSMutableString(string: "")
    public private(set) var lines = LineIndex()
    /// Where the selection began, and where the cursor is; equal when nothing is selected.
    public private(set) var anchor = 0
    public private(set) var head = 0
    public var isMultiline = true
    public var tabWidth = 4
    /// After every change of the text: the range of the new characters in the new text, and
    /// the change of length (as `NSTextStorage` reports an edit).
    public var onEdit: ((NSRange, Int) -> Void)?
    public var onSelectionChange: (() -> Void)?

    private var undoStack: [UndoStep] = []
    private var redoStack: [UndoStep] = []
    /// The column the cursor wants to be in while it goes up and down through shorter lines.
    private var wantedColumn: Int?

    public init(_ text: String = "", multiline: Bool = true) {
        isMultiline = multiline
        storage.setString(text)
        lines = LineIndex(source: storage)
    }

    public var text: String {
        get { storage as String }
        set { setText(newValue) }
    }

    public var length: Int { storage.length }
    public var isEmpty: Bool { storage.length == 0 }

    /// Another text: the selection goes to its start, and there is nothing to undo.
    public func setText(_ text: String, cursorAtEnd: Bool = false) {
        let old = storage.length
        guard text != (storage as String) else { return }
        storage.setString(isMultiline ? text : text.replacingOccurrences(of: "\n", with: " "))
        lines = LineIndex(source: storage)
        anchor = cursorAtEnd ? storage.length : 0
        head = anchor
        undoStack.removeAll()
        redoStack.removeAll()
        wantedColumn = nil
        onEdit?(NSRange(location: 0, length: storage.length), storage.length - old)
        onSelectionChange?()
    }

    // MARK: the selection

    public var selectedRange: NSRange {
        get { NSRange(location: min(anchor, head), length: abs(head - anchor)) }
        set { select(newValue) }
    }

    public var hasSelection: Bool { anchor != head }
    public var selectedText: String { storage.substring(with: selectedRange) }

    public func select(_ range: NSRange) {
        let location = max(0, min(range.location, storage.length))
        let end = max(location, min(location + range.length, storage.length))
        setSelection(anchor: location, head: end)
    }

    public func setSelection(anchor newAnchor: Int, head newHead: Int) {
        let a = max(0, min(newAnchor, storage.length)), h = max(0, min(newHead, storage.length))
        guard a != anchor || h != head else { return }
        anchor = a
        head = h
        wantedColumn = nil
        onSelectionChange?()
    }

    public func selectAll() { setSelection(anchor: 0, head: storage.length) }

    // MARK: editing

    /// Puts `string` in place of `range`. `selection`: what is selected afterwards (the
    /// cursor behind the new text when `nil`).
    public func replace(_ range: NSRange, with string: String, selection: NSRange? = nil) {
        replace(range, with: string, selection: selection, kind: .other)
    }

    public func apply(_ edit: TextEdit) {
        replace(edit.range, with: edit.replacement, selection: edit.selection, kind: .other)
    }

    private func replace(_ range: NSRange, with string: String, selection: NSRange?, kind: EditKind) {
        let location = max(0, min(range.location, storage.length))
        let range = NSRange(location: location, length: max(0, min(range.length, storage.length - location)))
        let inserted = isMultiline ? string : string.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: "")
        let insertedLength = (inserted as NSString).length
        guard range.length > 0 || insertedLength > 0 else {
            if let selection { select(selection) }
            return
        }
        let removed = storage.substring(with: range)
        let before = (anchor, head)
        storage.replaceCharacters(in: range, with: inserted)
        let edited = NSRange(location: range.location, length: insertedLength)
        let delta = insertedLength - range.length
        lines.apply(edited: edited, delta: delta, in: storage)
        if let selection {
            anchor = max(0, min(selection.location, storage.length))
            head = max(anchor, min(selection.location + selection.length, storage.length))
        } else {
            anchor = edited.location + edited.length
            head = anchor
        }
        wantedColumn = nil
        record(UndoStep(range: edited, removed: removed, inserted: inserted, before: before, after: (anchor, head), kind: kind, time: ProcessInfo.processInfo.systemUptime))
        onEdit?(edited, delta)
        onSelectionChange?()
    }

    private func record(_ step: UndoStep) {
        redoStack.removeAll()
        // Letters typed one after the other are one step; so are characters deleted in a row.
        if var last = undoStack.last, last.kind == step.kind, step.kind != .other, step.time - last.time < 1.5 {
            if step.kind == .typing, step.removed.isEmpty, last.removed.isEmpty || last.range.length > 0, step.range.location == last.range.location + last.range.length,
               !step.inserted.contains("\n") {
                last.inserted += step.inserted
                last.range.length += step.range.length
                last.after = step.after
                last.time = step.time
                undoStack[undoStack.count - 1] = last
                return
            }
            if step.kind == .deleting, step.inserted.isEmpty, last.inserted.isEmpty {
                if step.range.location + (step.removed as NSString).length == last.range.location {     // Backspace
                    last.removed = step.removed + last.removed
                    last.range.location = step.range.location
                    last.after = step.after
                    last.time = step.time
                    undoStack[undoStack.count - 1] = last
                    return
                }
                if step.range.location == last.range.location {                                         // Delete
                    last.removed += step.removed
                    last.after = step.after
                    last.time = step.time
                    undoStack[undoStack.count - 1] = last
                    return
                }
            }
        }
        undoStack.append(step)
        if undoStack.count > 2000 { undoStack.removeFirst(undoStack.count - 2000) }
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }

    @discardableResult
    public func undo() -> Bool {
        guard let step = undoStack.popLast() else { return false }
        storage.replaceCharacters(in: step.range, with: step.removed)
        let edited = NSRange(location: step.range.location, length: (step.removed as NSString).length)
        let delta = edited.length - step.range.length
        lines.apply(edited: edited, delta: delta, in: storage)
        anchor = min(step.before.anchor, storage.length)
        head = min(step.before.head, storage.length)
        wantedColumn = nil
        redoStack.append(step)
        onEdit?(edited, delta)
        onSelectionChange?()
        return true
    }

    @discardableResult
    public func redo() -> Bool {
        guard let step = redoStack.popLast() else { return false }
        let old = NSRange(location: step.range.location, length: (step.removed as NSString).length)
        storage.replaceCharacters(in: old, with: step.inserted)
        let delta = step.range.length - old.length
        lines.apply(edited: step.range, delta: delta, in: storage)
        anchor = min(step.after.anchor, storage.length)
        head = min(step.after.head, storage.length)
        wantedColumn = nil
        undoStack.append(step)
        onEdit?(step.range, delta)
        onSelectionChange?()
        return true
    }

    /// The next edit starts a step of its own in the undo history.
    public func breakUndoCoalescing() {
        if !undoStack.isEmpty { undoStack[undoStack.count - 1].kind = .other }
    }

    /// What is typed: in place of the selection.
    public func insert(_ string: String) {
        replace(selectedRange, with: string, selection: nil, kind: (string as NSString).length == 1 && !hasSelection ? .typing : .other)
    }

    public func deleteBackward() {
        if hasSelection { return replace(selectedRange, with: "", selection: nil, kind: .other) }
        guard head > 0 else { return }
        let start = previousCharacter(head)
        replace(NSRange(location: start, length: head - start), with: "", selection: nil, kind: .deleting)
    }

    public func deleteForward() {
        if hasSelection { return replace(selectedRange, with: "", selection: nil, kind: .other) }
        guard head < storage.length else { return }
        replace(NSRange(location: head, length: nextCharacter(head) - head), with: "", selection: nil, kind: .deleting)
    }

    public func deleteWordBackward() {
        if hasSelection { return replace(selectedRange, with: "", selection: nil, kind: .other) }
        let start = wordBoundary(before: head)
        replace(NSRange(location: start, length: head - start), with: "", selection: nil, kind: .other)
    }

    public func deleteWordForward() {
        if hasSelection { return replace(selectedRange, with: "", selection: nil, kind: .other) }
        let end = wordBoundary(after: head)
        replace(NSRange(location: head, length: end - head), with: "", selection: nil, kind: .other)
    }

    /// From the cursor to the end of its line (Ctrl+K in a field).
    public func deleteToLineEnd() {
        let end = lineContentEnd(lines.line(at: head))
        replace(NSRange(location: head, length: max(0, end - head)), with: "", selection: nil, kind: .other)
    }

    // MARK: moving

    public func previousCharacter(_ offset: Int) -> Int {
        guard offset > 0 else { return 0 }
        return storage.rangeOfComposedCharacterSequence(at: offset - 1).location
    }

    public func nextCharacter(_ offset: Int) -> Int {
        guard offset < storage.length else { return storage.length }
        let range = storage.rangeOfComposedCharacterSequence(at: offset)
        return range.location + range.length
    }

    private func isWordUnit(_ unit: unichar) -> Bool {
        if unit == 0x5f { return true }
        guard let scalar = UnicodeScalar(unit) else { return true }     // half of a pair: part of a word
        return CharacterSet.alphanumerics.contains(scalar)
    }

    public func wordBoundary(before offset: Int) -> Int {
        var index = offset
        while index > 0, !isWordUnit(storage.character(at: index - 1)) { index -= 1 }
        while index > 0, isWordUnit(storage.character(at: index - 1)) { index -= 1 }
        return index
    }

    public func wordBoundary(after offset: Int) -> Int {
        var index = offset
        let length = storage.length
        while index < length, !isWordUnit(storage.character(at: index)) { index += 1 }
        while index < length, isWordUnit(storage.character(at: index)) { index += 1 }
        return index
    }

    /// The word at `offset` (what a double click selects); an empty range between words.
    public func wordRange(at offset: Int) -> NSRange {
        var start = min(offset, storage.length), end = start
        while start > 0, isWordUnit(storage.character(at: start - 1)) { start -= 1 }
        while end < storage.length, isWordUnit(storage.character(at: end)) { end += 1 }
        return NSRange(location: start, length: end - start)
    }

    /// Where the characters of a line end (before its line break).
    public func lineContentEnd(_ line: Int) -> Int {
        let range = lines.range(of: line)
        var end = range.location + range.length
        while end > range.location {
            let unit = storage.character(at: end - 1)
            if unit == 0x0a || unit == 0x0d || unit == 0x2028 || unit == 0x2029 { end -= 1 } else { break }
        }
        return end
    }

    public func lineText(_ line: Int) -> String {
        let start = lines.starts[line]
        return storage.substring(with: NSRange(location: start, length: lineContentEnd(line) - start))
    }

    /// The column (in cells: a tab goes to the next stop, a wide character takes two) of `offset` in its line.
    public func column(of offset: Int) -> Int {
        let line = lines.line(at: offset)
        let start = lines.starts[line]
        guard offset > start else { return 0 }
        return Self.width(of: storage.substring(with: NSRange(location: start, length: offset - start)), tabWidth: tabWidth)
    }

    public static func width(of text: String, tabWidth: Int, from start: Int = 0) -> Int {
        var column = start
        for character in text {
            if character == "\t" { column += tabWidth - column % tabWidth } else { column += TextWidth.of(character) }
        }
        return column - start
    }

    /// The offset in `line` that is nearest to `column`.
    public func offset(line: Int, column: Int) -> Int {
        let line = max(0, min(line, lines.count - 1))
        let start = lines.starts[line]
        let text = lineText(line)
        var used = 0
        var offset = start
        for character in text {
            let width = character == "\t" ? tabWidth - used % tabWidth : TextWidth.of(character)
            if used + width > column {
                // Nearer to the far side of the character: behind it.
                if column - used > width / 2, width > 1 { offset += character.utf16.count }
                break
            }
            used += width
            offset += character.utf16.count
        }
        return offset
    }

    public func move(_ movement: Movement, extend: Bool) {
        var target = head
        var keepColumn = false
        switch movement {
        case .left:
            target = !extend && hasSelection ? min(anchor, head) : previousCharacter(head)
        case .right:
            target = !extend && hasSelection ? max(anchor, head) : nextCharacter(head)
        case .wordLeft: target = wordBoundary(before: head)
        case .wordRight: target = wordBoundary(after: head)
        case .lineStart:
            // First to where the line's text begins, then to its very start.
            let line = lines.line(at: head)
            let start = lines.starts[line]
            var indent = start
            let end = lineContentEnd(line)
            while indent < end, storage.character(at: indent) == 0x20 || storage.character(at: indent) == 0x09 { indent += 1 }
            target = head == indent || indent == end ? start : indent
        case .lineEnd: target = lineContentEnd(lines.line(at: head))
        case .documentStart: target = 0
        case .documentEnd: target = storage.length
        case .up, .down, .pageUp, .pageDown:
            let line = lines.line(at: head)
            let column = wantedColumn ?? self.column(of: head)
            let step: Int
            switch movement {
            case .up: step = -1
            case .down: step = 1
            case .pageUp(let rows): step = -max(1, rows)
            case .pageDown(let rows): step = max(1, rows)
            default: step = 0
            }
            let wanted = line + step
            if wanted < 0 { target = 0 } else if wanted >= lines.count { target = storage.length } else { target = offset(line: wanted, column: column) }
            wantedColumn = column
            keepColumn = true
        }
        let column = wantedColumn
        setSelection(anchor: extend ? anchor : target, head: target)
        if keepColumn { wantedColumn = column }
    }

    // MARK: keys every text field shares

    /// What the keys that move, select and delete do. Returns false for a key that is not one
    /// of them (typing, Return, Tab and everything with a meaning of its own are the caller's).
    public func handleEditingKey(_ event: KeyEvent, pageRows: Int = 10) -> Bool {
        let shift = event.modifiers.contains(.shift)
        let word = event.modifiers.contains(.alt) || event.modifiers.contains(.ctrl)
        let rest = event.modifiers.subtracting([.shift, .alt, .ctrl])
        guard rest.isEmpty else { return false }
        switch event.code {
        case .left: move(word ? .wordLeft : .left, extend: shift)
        case .right: move(word ? .wordRight : .right, extend: shift)
        case .up:
            guard isMultiline, !word else { return false }
            move(.up, extend: shift)
        case .down:
            guard isMultiline, !word else { return false }
            move(.down, extend: shift)
        case .home: move(event.modifiers.contains(.ctrl) ? .documentStart : .lineStart, extend: shift)
        case .end: move(event.modifiers.contains(.ctrl) ? .documentEnd : .lineEnd, extend: shift)
        case .pageUp:
            guard isMultiline, !word else { return false }
            move(.pageUp(pageRows), extend: shift)
        case .pageDown:
            guard isMultiline, !word else { return false }
            move(.pageDown(pageRows), extend: shift)
        case .backspace:
            if word { deleteWordBackward() } else { deleteBackward() }
        case .delete:
            if word { deleteWordForward() } else { deleteForward() }
        case .character(let character):
            // The terminal's own word movement (Option+arrow on a Mac sends Esc b and Esc f).
            if event.modifiers == .alt, character == "b" { move(.wordLeft, extend: false); return true }
            if event.modifiers == .alt, character == "f" { move(.wordRight, extend: false); return true }
            if event.modifiers == .alt, character == "d" { deleteWordForward(); return true }
            return false
        default: return false
        }
        return true
    }
}
