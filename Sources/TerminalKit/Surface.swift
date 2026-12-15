// One frame of the screen: the cells, where the cursor is, and which places answer the
// mouse. Everything is drawn anew for every frame (`Canvas`); `Renderer` then writes only
// what differs from the frame before.
import Foundation

public enum CursorShape: Sendable, Equatable {
    case block, bar, underline
}

public struct HitRegion {
    public var rect: Rect
    /// Returns whether the event was taken; one that was not goes to the region below.
    public var handler: (MouseEvent) -> Bool
}

public final class Surface {
    public let width: Int
    public let height: Int
    public var cells: [Cell]
    /// Where the terminal's cursor is shown; `nil` hides it.
    public var cursor: Point?
    public var cursorShape = CursorShape.bar
    /// In the order they were drawn: the last one is on top.
    public var hits: [HitRegion] = []

    public init(width: Int, height: Int, style: Style = .plain) {
        self.width = max(0, width)
        self.height = max(0, height)
        cells = Array(repeating: Cell(" ", width: 1, style: style), count: self.width * self.height)
    }

    public var bounds: Rect { Rect(x: 0, y: 0, width: width, height: height) }

    public subscript(x: Int, y: Int) -> Cell {
        get { cells[y * width + x] }
        set { cells[y * width + x] = newValue }
    }

    public var canvas: Canvas { Canvas(surface: self, clip: bounds) }

    /// The text of one row, for tests and for looking at a frame without a terminal.
    public func text(row: Int) -> String {
        var out = ""
        for x in 0..<width where self[x, row].width > 0 { out.append(self[x, row].character) }
        return out
    }

    public var text: String { (0..<height).map { text(row: $0) }.joined(separator: "\n") }
}

/// Draws into a surface, never outside its clip rectangle. Coordinates are the screen's.
public struct Canvas {
    public let surface: Surface
    public let clip: Rect

    public init(surface: Surface, clip: Rect) {
        self.surface = surface
        self.clip = clip.intersection(surface.bounds)
    }

    public func clipped(to rect: Rect) -> Canvas { Canvas(surface: surface, clip: clip.intersection(rect)) }

    /// Writes `text` from (x, y) to the right. With `width`, exactly that many columns are
    /// written: the text is cut with an ellipsis or followed by spaces.
    /// - Returns: the columns the text took (also what was clipped away).
    @discardableResult
    public func put(_ text: String, x: Int, y: Int, style: Style = .plain, width: Int? = nil) -> Int {
        let shown = width.map { TextWidth.padded(text, to: $0) } ?? text
        var column = x
        let visible = y >= clip.y && y < clip.maxY
        for character in shown {
            let w = TextWidth.of(character)
            if w == 0 { continue }
            if visible, column >= clip.x, column + w <= clip.maxX {
                surface[column, y] = Cell(character, width: UInt8(w), style: style)
                if w == 2 { surface[column + 1, y] = Cell(" ", width: 0, style: style) }
            } else if visible, w == 2, column >= clip.x, column < clip.maxX {
                // Half of a wide character would stick out: a space instead.
                surface[column, y] = Cell(" ", width: 1, style: style)
            }
            column += w
        }
        return column - x
    }

    /// Text in several styles, one piece after the other. Returns the columns taken.
    @discardableResult
    public func put(_ pieces: [(String, Style)], x: Int, y: Int) -> Int {
        var column = x
        for (text, style) in pieces { column += put(text, x: column, y: y, style: style) }
        return column - x
    }

    /// Text that ends at `right` (exclusive).
    public func putRight(_ text: String, right: Int, y: Int, style: Style = .plain) {
        put(text, x: right - TextWidth.of(text), y: y, style: style)
    }

    public func putCentered(_ text: String, in rect: Rect, y: Int, style: Style = .plain) {
        let cut = TextWidth.truncated(text, to: rect.width)
        put(cut, x: rect.x + (rect.width - TextWidth.of(cut)) / 2, y: y, style: style)
    }

    public func fill(_ rect: Rect, _ style: Style = .plain, _ character: Character = " ") {
        let area = rect.intersection(clip)
        guard !area.isEmpty else { return }
        let cell = Cell(character, width: 1, style: style)
        for y in area.y..<area.maxY {
            for x in area.x..<area.maxX { surface[x, y] = cell }
        }
    }

    /// Changes the style of what is already drawn in `rect` (a selection, a highlight).
    public func restyle(_ rect: Rect, _ change: (inout Style) -> Void) {
        let area = rect.intersection(clip)
        guard !area.isEmpty else { return }
        for y in area.y..<area.maxY {
            for x in area.x..<area.maxX { change(&surface[x, y].style) }
        }
    }

    public func hline(x: Int, y: Int, width: Int, style: Style = .plain, _ character: Character = "─") {
        fill(Rect(x: x, y: y, width: width, height: 1), style, character)
    }

    public func vline(x: Int, y: Int, height: Int, style: Style = .plain, _ character: Character = "│") {
        fill(Rect(x: x, y: y, width: 1, height: height), style, character)
    }

    /// A frame of line characters around `rect`, with round corners, and a title in its top line.
    public func box(_ rect: Rect, style: Style = .plain, title: String? = nil, titleStyle: Style? = nil) {
        guard rect.width >= 2, rect.height >= 2 else { return }
        hline(x: rect.x + 1, y: rect.y, width: rect.width - 2, style: style)
        hline(x: rect.x + 1, y: rect.maxY - 1, width: rect.width - 2, style: style)
        vline(x: rect.x, y: rect.y + 1, height: rect.height - 2, style: style)
        vline(x: rect.maxX - 1, y: rect.y + 1, height: rect.height - 2, style: style)
        put("╭", x: rect.x, y: rect.y, style: style)
        put("╮", x: rect.maxX - 1, y: rect.y, style: style)
        put("╰", x: rect.x, y: rect.maxY - 1, style: style)
        put("╯", x: rect.maxX - 1, y: rect.maxY - 1, style: style)
        if let title, rect.width > 6 {
            let cut = TextWidth.truncated(title, to: rect.width - 6)
            put(" " + cut + " ", x: rect.x + 2, y: rect.y, style: titleStyle ?? style)
        }
    }

    /// The part of `rect` inside the clip answers the mouse from now on (over what was
    /// registered before).
    public func hit(_ rect: Rect, _ handler: @escaping (MouseEvent) -> Bool) {
        let area = rect.intersection(clip)
        guard !area.isEmpty else { return }
        surface.hits.append(HitRegion(rect: area, handler: handler))
    }

    /// A click (the left button going down) on `rect` calls `action`.
    public func onClick(_ rect: Rect, _ action: @escaping () -> Void) {
        hit(rect) { event in
            guard case .down(.left) = event.kind else { return false }
            action()
            return true
        }
    }

    public func showCursor(x: Int, y: Int, shape: CursorShape = .bar) {
        guard clip.contains(Point(x, y)) else { return }
        surface.cursor = Point(x, y)
        surface.cursorShape = shape
    }
}
