// A field to type into: one line that scrolls sideways, or several lines that wrap (the
// question field of Ask). The text and its editing are `TextCore`; this draws it and takes
// its keys and the mouse.
import Foundation
import TerminalKit

@MainActor
public final class TextField {
    public let core: TextCore
    public var placeholder: String?
    /// Several lines, wrapped at the field's width. Otherwise one line.
    public let wraps: Bool
    public var onChange: (() -> Void)?
    /// Shown as dots (never used for anything but a secret's value).
    public var isSecret = false
    private var scrollX = 0
    private var scrollY = 0
    private var lastRect = Rect.zero

    public init(_ text: String = "", wraps: Bool = false, placeholder: String? = nil) {
        self.wraps = wraps
        self.placeholder = placeholder
        core = TextCore(text, multiline: wraps)
        core.setSelection(anchor: core.length, head: core.length)
        core.onEdit = { [weak self] _, _ in self?.onChange?() }
    }

    public var text: String {
        get { core.text }
        set { core.setText(newValue, cursorAtEnd: true) }
    }

    // MARK: rows (a wrapped text)

    /// One row on screen: the UTF-16 range of the text it shows.
    struct Row { var start: Int; var end: Int }

    func rows(width: Int) -> [Row] {
        guard wraps, width > 0 else { return [Row(start: 0, end: core.length)] }
        var rows: [Row] = []
        for line in 0..<core.lines.count {
            let lineStart = core.lines.starts[line]
            let lineEnd = core.lineContentEnd(line)
            var rowStart = lineStart, offset = lineStart, used = 0
            var lastSpace: Int?
            let text = core.lineText(line)
            for character in text {
                let w = TextWidth.of(character)
                if used + w > width {
                    // Break behind the last space of the row, when it has one.
                    if let space = lastSpace, space > rowStart {
                        rows.append(Row(start: rowStart, end: space))
                        rowStart = space
                        used = TextCore.width(of: core.storage.substring(with: NSRange(location: space, length: offset - space)), tabWidth: 1)
                    } else {
                        rows.append(Row(start: rowStart, end: offset))
                        rowStart = offset
                        used = 0
                    }
                    lastSpace = nil
                }
                used += w
                offset += character.utf16.count
                if character == " " { lastSpace = offset }
            }
            rows.append(Row(start: rowStart, end: lineEnd))
        }
        return rows
    }

    /// How many rows the text takes at `width` (at least one).
    public func height(width: Int) -> Int { max(1, rows(width: width).count) }

    private func rowIndex(of offset: Int, in rows: [Row]) -> Int {
        // The last row that starts at or before the offset.
        var found = 0
        for (index, row) in rows.enumerated() where row.start <= offset { found = index }
        return found
    }

    // MARK: drawing

    public func draw(_ canvas: Canvas, in rect: Rect, style: Style, isFocused: Bool, theme: Theme) {
        lastRect = rect
        canvas.fill(rect, style)
        guard rect.width > 0, rect.height > 0 else { return }
        let clip = canvas.clipped(to: rect)
        if core.isEmpty, let placeholder {
            clip.put(TextWidth.truncated(placeholder, to: rect.width), x: rect.x, y: rect.y, style: style.with(fg: theme.tertiary))
            if isFocused { canvas.showCursor(x: rect.x, y: rect.y) }
        } else if wraps {
            let rows = rows(width: rect.width)
            let cursorRow = rowIndex(of: core.head, in: rows)
            if cursorRow < scrollY { scrollY = cursorRow }
            if cursorRow >= scrollY + rect.height { scrollY = cursorRow - rect.height + 1 }
            scrollY = max(0, min(scrollY, max(0, rows.count - rect.height)))
            let selection = core.selectedRange
            for visible in 0..<rect.height {
                let index = scrollY + visible
                guard index < rows.count else { break }
                let row = rows[index]
                var x = rect.x
                var offset = row.start
                for character in core.storage.substring(with: NSRange(location: row.start, length: row.end - row.start)) {
                    let units = character.utf16.count
                    let isSelected = selection.length > 0 && offset >= selection.location && offset < selection.location + selection.length
                    x += clip.put(String(character), x: x, y: rect.y + visible, style: isSelected ? style.with(bg: theme.textSelection) : style)
                    offset += units
                }
                if isFocused, index == cursorRow {
                    let before = core.storage.substring(with: NSRange(location: row.start, length: max(0, min(core.head, row.end) - row.start)))
                    canvas.showCursor(x: min(rect.maxX - 1, rect.x + TextWidth.of(before)), y: rect.y + visible)
                }
            }
        } else {
            let column = core.column(of: core.head)
            if column < scrollX { scrollX = column }
            if column >= scrollX + rect.width { scrollX = column - rect.width + 1 }
            scrollX = max(0, scrollX)
            let selection = core.selectedRange
            var x = rect.x - scrollX
            var offset = 0
            for character in core.text {
                let units = character.utf16.count
                let isSelected = selection.length > 0 && offset >= selection.location && offset < selection.location + selection.length
                x += clip.put(isSecret ? "•" : String(character), x: x, y: rect.y, style: isSelected ? style.with(bg: theme.textSelection) : style)
                offset += units
                if x >= rect.maxX { break }
            }
            if isFocused { canvas.showCursor(x: rect.x + column - scrollX, y: rect.y) }
        }
        canvas.hit(rect) { [weak self] event in
            guard let self else { return false }
            switch event.kind {
            case .down(.left):
                let offset = self.offset(at: event.position)
                if event.clicks == 2 {
                    self.core.select(self.core.wordRange(at: offset))
                } else if event.clicks >= 3 {
                    self.core.selectAll()
                } else {
                    self.core.setSelection(anchor: event.modifiers.contains(.shift) ? self.core.anchor : offset, head: offset)
                }
                self.onMouseDown?()
                return true
            case .drag(.left):
                self.core.setSelection(anchor: self.core.anchor, head: self.offset(at: event.position))
                return true
            case .wheel(_, let dy):
                guard self.wraps else { return false }
                self.scrollY = max(0, self.scrollY + dy)
                return true
            default: return false
            }
        }
    }

    /// Called when the mouse goes down in the field (to give it the keyboard).
    public var onMouseDown: (() -> Void)?

    private func offset(at point: Point) -> Int {
        let rect = lastRect
        if wraps {
            let rows = rows(width: rect.width)
            let index = max(0, min(rows.count - 1, scrollY + point.y - rect.y))
            let row = rows[index]
            var used = 0, offset = row.start
            for character in core.storage.substring(with: NSRange(location: row.start, length: row.end - row.start)) {
                let w = TextWidth.of(character)
                if used + w > point.x - rect.x { break }
                used += w
                offset += character.utf16.count
            }
            return offset
        }
        return core.offset(line: 0, column: max(0, point.x - rect.x + scrollX))
    }

    // MARK: keys

    /// The keys of a field: typing, moving, deleting, the clipboard, undo. Return, Tab and
    /// Esc are the owner's (they are not taken here), except ⇧Return and ⌥Return in a
    /// wrapped field, which make a new line.
    public func key(_ event: KeyEvent) -> Bool {
        if wraps, event.code == .enter, event.modifiers == .shift || event.modifiers == .alt {
            core.insert("\n")
            return true
        }
        if wraps, event.modifiers.subtracting(.shift).isEmpty, event.code == .up || event.code == .down {
            // Up and down go by the rows on screen, not by the lines of the text.
            let rows = rows(width: max(1, lastRect.width))
            let index = rowIndex(of: core.head, in: rows)
            let target = index + (event.code == .up ? -1 : 1)
            guard rows.indices.contains(target) else { return false }
            let column = TextWidth.of(core.storage.substring(with: NSRange(location: rows[index].start, length: max(0, core.head - rows[index].start))))
            var used = 0, offset = rows[target].start
            for character in core.storage.substring(with: NSRange(location: rows[target].start, length: rows[target].end - rows[target].start)) {
                let w = TextWidth.of(character)
                if used + w > column { break }
                used += w
                offset += character.utf16.count
            }
            core.setSelection(anchor: event.modifiers.contains(.shift) ? core.anchor : offset, head: offset)
            return true
        }
        if let character = event.text {
            core.insert(String(character))
            return true
        }
        if event.modifiers == .ctrl, case .character(let character) = event.code {
            switch character {
            case "a": core.selectAll(); return true
            case "c":
                if core.hasSelection { TUI.shared.copy(core.selectedText) }
                return true
            case "x":
                if core.hasSelection { TUI.shared.copy(core.selectedText); core.insert("") }
                return true
            case "v": core.insert(wraps ? TUI.shared.clipboard : TUI.shared.clipboard.replacingOccurrences(of: "\n", with: " ")); return true
            case "z": core.undo(); return true
            case "y": core.redo(); return true
            case "k": core.deleteToLineEnd(); return true
            case "u": core.replace(NSRange(location: 0, length: core.head), with: ""); return true
            case "w": core.deleteWordBackward(); return true
            default: return false
            }
        }
        return core.handleEditingKey(event)
    }

    public func paste(_ text: String) {
        core.insert(wraps ? text : text.replacingOccurrences(of: "\n", with: " "))
    }
}
