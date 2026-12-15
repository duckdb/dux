// Sheets: a question with buttons, a question with a field to answer in, and a list to
// choose from. Each is a panel in the middle of the screen over everything else.
import Foundation
import TerminalKit

@MainActor
enum Panel {
    /// The frame of a sheet: dims nothing, draws a filled box with a title, and returns the
    /// rectangle inside it.
    static func draw(_ canvas: Canvas, in bounds: Rect, width: Int, height: Int, title: String?, theme: Theme) -> Rect {
        let rect = bounds.centered(width: min(width, bounds.width), height: min(height, bounds.height))
        let style = Style(fg: theme.text, bg: theme.raised)
        canvas.fill(rect, style)
        canvas.box(rect, style: Style(fg: theme.tertiary, bg: theme.raised), title: title, titleStyle: Style(fg: theme.text, bg: theme.raised, .bold))
        canvas.hit(rect) { _ in true }
        return rect.inset(2, 1)
    }

    /// A row of buttons, right-aligned in `rect`'s last row. Returns nothing; presses call `press`.
    static func buttons(_ canvas: Canvas, _ titles: [String], selected: Int?, defaultIndex: Int, right: Int, y: Int, theme: Theme, press: @escaping (Int) -> Void) {
        var x = right
        for index in titles.indices.reversed() {
            let label = " " + titles[index] + " "
            let width = TextWidth.of(label)
            x -= width
            let rect = Rect(x: x, y: y, width: width, height: 1)
            canvas.put(label, x: x, y: y, style: theme.button(isDefault: index == defaultIndex, isFocused: selected == index))
            canvas.onClick(rect) { press(index) }
            x -= 2
        }
    }
}

/// A message with buttons. The first button is the one Return presses unless `defaultIndex` says otherwise; Esc presses `cancelIndex`.
@MainActor
public final class AlertModal: Modal {
    private let title: String
    private let message: String
    private let buttons: [String]
    private let defaultIndex: Int
    private let cancelIndex: Int?
    private var selected: Int
    private let completion: (Int) -> Void

    public init(title: String, message: String = "", buttons: [String] = ["OK"], defaultIndex: Int = 0, cancelIndex: Int? = nil, completion: @escaping (Int) -> Void = { _ in }) {
        self.title = title
        self.message = message
        self.buttons = buttons
        self.defaultIndex = defaultIndex
        self.cancelIndex = cancelIndex ?? (buttons.count > 1 ? buttons.count - 1 : 0)
        selected = defaultIndex
        self.completion = completion
        super.init()
    }

    /// A message with one button.
    public static func show(_ title: String, _ message: String = "") {
        TUI.shared.present(AlertModal(title: title, message: message))
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let buttonsWidth = buttons.reduce(0) { $0 + TextWidth.of($1) + 4 }
        let width = min(bounds.width - 4, max(44, min(72, max(TextWidth.of(title), buttonsWidth) + 6)))
        let titleLines = TextWidth.wrapped(title, to: width - 4)
        let lines = message.isEmpty ? [] : TextWidth.wrapped(message, to: width - 4)
        let height = titleLines.count + (lines.isEmpty ? 0 : lines.count + 1) + 4
        let inner = Panel.draw(canvas, in: bounds, width: width, height: height, title: nil, theme: theme)
        var y = inner.y
        for line in titleLines {
            canvas.put(line, x: inner.x, y: y, style: Style(fg: theme.text, bg: theme.raised, .bold))
            y += 1
        }
        if !lines.isEmpty {
            y += 1
            for line in lines where y < inner.maxY - 1 {
                canvas.put(line, x: inner.x, y: y, style: Style(fg: theme.secondary, bg: theme.raised))
                y += 1
            }
        }
        Panel.buttons(canvas, buttons, selected: selected, defaultIndex: defaultIndex, right: inner.maxX, y: inner.maxY - 1, theme: theme) { [weak self] index in
            self?.finish(index)
        }
    }

    private func finish(_ index: Int) {
        dismiss()
        completion(index)
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .enter: finish(selected)
        case .escape: finish(cancelIndex ?? selected)
        case .left: selected = (selected + buttons.count - 1) % buttons.count
        case .right, .tab: selected = (selected + (event.modifiers.contains(.shift) ? buttons.count - 1 : 1)) % buttons.count
        case .character(let character) where event.modifiers.isEmpty:
            // The first letter of a button presses it, when only one button starts with it.
            let matches = buttons.indices.filter { buttons[$0].lowercased().hasPrefix(String(character).lowercased()) }
            if matches.count == 1 { finish(matches[0]) }
        default: break
        }
        return true
    }
}

/// A question that is answered with a line of text.
@MainActor
public final class PromptModal: Modal {
    private let title: String
    private let message: String
    private let field: TextField
    private let action: String
    private let completion: (String?) -> Void
    /// Says why what is typed will not do; `nil` when it will.
    public var validate: ((String) -> String?)?
    private var problem: String?

    public init(title: String, message: String = "", text: String = "", placeholder: String? = nil, action: String = "OK", completion: @escaping (String?) -> Void) {
        self.title = title
        self.message = message
        self.action = action
        self.completion = completion
        field = TextField(text, placeholder: placeholder)
        field.core.selectAll()
        super.init()
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 64)
        let lines = message.isEmpty ? [] : TextWidth.wrapped(message, to: width - 4)
        let height = 6 + (lines.isEmpty ? 0 : lines.count + 1) + (problem == nil ? 0 : 1)
        let inner = Panel.draw(canvas, in: bounds, width: width, height: height, title: nil, theme: theme)
        var y = inner.y
        canvas.put(TextWidth.truncated(title, to: inner.width), x: inner.x, y: y, style: Style(fg: theme.text, bg: theme.raised, .bold))
        y += 1
        if !lines.isEmpty {
            for line in lines {
                canvas.put(line, x: inner.x, y: y, style: Style(fg: theme.secondary, bg: theme.raised))
                y += 1
            }
        }
        y += lines.isEmpty ? 0 : 1
        field.draw(canvas, in: Rect(x: inner.x, y: y, width: inner.width, height: 1), style: Style(fg: theme.text, bg: theme.background), isFocused: true, theme: theme)
        y += 1
        if let problem {
            canvas.put(TextWidth.truncated(problem, to: inner.width), x: inner.x, y: y, style: Style(fg: theme.error, bg: theme.raised))
        }
        Panel.buttons(canvas, [action, "Cancel"], selected: nil, defaultIndex: 0, right: inner.maxX, y: inner.maxY - 1, theme: theme) { [weak self] index in
            if index == 0 { self?.accept() } else { self?.finish(nil) }
        }
    }

    private func accept() {
        let text = field.text
        if let problem = validate?(text) {
            self.problem = problem
            return
        }
        finish(text)
    }

    private func finish(_ text: String?) {
        dismiss()
        completion(text)
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .enter: accept()
        case .escape: finish(nil)
        default:
            if field.key(event) { problem = nil }
        }
        return true
    }

    public override func paste(_ text: String) { field.paste(text) }
}

/// A list to choose one of, with a line to narrow it by typing.
@MainActor
public final class ListModal: Modal {
    public struct Row {
        public var title: String
        public var detail: String
        public init(_ title: String, detail: String = "") {
            self.title = title
            self.detail = detail
        }
    }

    private let title: String
    private let rows: [Row]
    private var shown: [Int]
    private var selected = 0
    private var scroll = 0
    private let filter = TextField(placeholder: "Type to narrow the list")
    private let completion: (Int?) -> Void

    public init(title: String, rows: [Row], selected: Int = 0, completion: @escaping (Int?) -> Void) {
        self.title = title
        self.rows = rows
        shown = Array(rows.indices)
        self.selected = max(0, min(selected, rows.count - 1))
        self.completion = completion
        super.init()
    }

    private func narrow() {
        let words = filter.text.lowercased().split(separator: " ")
        shown = rows.indices.filter { index in
            let text = (rows[index].title + " " + rows[index].detail).lowercased()
            return words.allSatisfy { text.contains($0) }
        }
        selected = 0
        scroll = 0
    }

    public override func draw(_ canvas: Canvas, in bounds: Rect) {
        let theme = TUI.shared.theme
        let width = min(bounds.width - 4, 76)
        let visible = min(max(3, rows.count), max(3, bounds.height - 10))
        let inner = Panel.draw(canvas, in: bounds, width: width, height: visible + 5, title: title, theme: theme)
        filter.draw(canvas, in: Rect(x: inner.x, y: inner.y, width: inner.width, height: 1), style: Style(fg: theme.text, bg: theme.background), isFocused: true, theme: theme)
        let list = Rect(x: inner.x, y: inner.y + 2, width: inner.width, height: visible)
        if selected < scroll { scroll = selected }
        if selected >= scroll + visible { scroll = selected - visible + 1 }
        for line in 0..<visible {
            let position = scroll + line
            guard position < shown.count else { break }
            let row = rows[shown[position]]
            let style = position == selected ? theme.selected : Style(fg: theme.text, bg: theme.raised)
            let rect = Rect(x: list.x, y: list.y + line, width: list.width, height: 1)
            canvas.fill(rect, style)
            let used = canvas.put(TextWidth.truncated(row.title, to: rect.width - 1), x: rect.x + 1, y: rect.y, style: style)
            if !row.detail.isEmpty, rect.width - used - 4 > 6 {
                canvas.putRight(TextWidth.truncatedMiddle(row.detail, to: rect.width - used - 4) + " ", right: rect.maxX, y: rect.y,
                                style: position == selected ? style : Style(fg: theme.tertiary, bg: theme.raised))
            }
            canvas.hit(rect) { [weak self] event in
                guard case .down(.left) = event.kind, let self else { return false }
                self.selected = position
                if event.clicks >= 2 { self.finish(self.shown[position]) }
                return true
            }
        }
        if shown.isEmpty { canvas.put("Nothing fits", x: list.x + 1, y: list.y, style: Style(fg: theme.tertiary, bg: theme.raised)) }
        canvas.hit(list) { [weak self] event in
            guard case .wheel(_, let dy) = event.kind, let self else { return false }
            self.selected = max(0, min(self.shown.count - 1, self.selected + dy * 3))
            return true
        }
    }

    private func finish(_ index: Int?) {
        dismiss()
        completion(index)
    }

    public override func key(_ event: KeyEvent) -> Bool {
        switch event.code {
        case .escape: finish(nil)
        case .enter: if shown.indices.contains(selected) { finish(shown[selected]) }
        case .up: selected = max(0, selected - 1)
        case .down: selected = min(shown.count - 1, selected + 1)
        case .pageUp: selected = max(0, selected - 10)
        case .pageDown: selected = min(shown.count - 1, selected + 10)
        default:
            let before = filter.text
            _ = filter.key(event)
            if filter.text != before { narrow() }
        }
        return true
    }

    public override func paste(_ text: String) {
        filter.paste(text)
        narrow()
    }
}
