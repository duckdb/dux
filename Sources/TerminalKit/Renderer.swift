// From one frame to the next: the escape sequences that turn what the terminal shows into
// the new frame, and nothing for the cells that stayed as they were.
import Foundation

public enum ColorDepth: Sendable, Equatable {
    /// 24-bit colour (`38;2;r;g;b`).
    case full
    /// The 256 colours of the palette.
    case palette
}

public final class Renderer {
    public var colorDepth: ColorDepth
    /// Whether `4:3` (an underline in waves) may be written; a plain underline otherwise.
    public var curlyUnderlines: Bool
    private var previous: Surface?
    private var cursorShown = false
    private var cursorShape: CursorShape?

    public init(colorDepth: ColorDepth = .full, curlyUnderlines: Bool = false) {
        self.colorDepth = colorDepth
        self.curlyUnderlines = curlyUnderlines
    }

    /// Forget what is on screen: the next frame is written whole (after a resize, after
    /// another program had the screen).
    public func invalidate() {
        previous = nil
        cursorShape = nil
    }

    public func render(_ surface: Surface) -> [UInt8] {
        var out = ""
        out.reserveCapacity(4096)
        // (Hidden while the frame is written, so that it does not flicker across the screen.)
        if cursorShown { out += "\u{1b}[?25l"; cursorShown = false }
        let old = previous.flatMap { $0.width == surface.width && $0.height == surface.height ? $0 : nil }
        if old == nil { out += "\u{1b}[0m\u{1b}[2J" }
        var style: Style?
        for y in 0..<surface.height {
            var x = 0
            var cursorX = -1        // where the terminal's cursor is in this row, when known
            while x < surface.width {
                let cell = surface[x, y]
                if let old, old[x, y] == cell { x += 1; continue }
                if cell.width == 0 {
                    // The second half of a wide character changed alone: write the character again.
                    if x > 0, surface[x - 1, y].width == 2 { x -= 1; continue }
                    x += 1
                    continue
                }
                if cursorX != x { out += "\u{1b}[\(y + 1);\(x + 1)H" }
                if style != cell.style {
                    out += sgr(cell.style)
                    style = cell.style
                }
                out.append(cell.character)
                x += Int(cell.width)
                cursorX = x
                // (At the right edge the terminal's cursor does not move on.)
                if cursorX >= surface.width { cursorX = -1 }
            }
        }
        if style != nil { out += "\u{1b}[0m" }
        if let cursor = surface.cursor, surface.bounds.contains(cursor) {
            out += "\u{1b}[\(cursor.y + 1);\(cursor.x + 1)H"
            if cursorShape != surface.cursorShape {
                switch surface.cursorShape {
                case .block: out += "\u{1b}[2 q"
                case .underline: out += "\u{1b}[4 q"
                case .bar: out += "\u{1b}[6 q"
                }
                cursorShape = surface.cursorShape
            }
            out += "\u{1b}[?25h"
            cursorShown = true
        }
        previous = surface
        guard !out.isEmpty else { return [] }
        // One update for the terminal, where it knows how (synchronized output).
        return Array(("\u{1b}[?2026h" + out + "\u{1b}[?2026l").utf8)
    }

    private func sgr(_ style: Style) -> String {
        var codes = "0"
        let a = style.attributes
        if a.contains(.bold) { codes += ";1" }
        if a.contains(.dim) { codes += ";2" }
        if a.contains(.italic) { codes += ";3" }
        if a.contains(.curly) { codes += curlyUnderlines ? ";4:3" : ";4" } else if a.contains(.underline) { codes += ";4" }
        if a.contains(.reverse) { codes += ";7" }
        if a.contains(.strikethrough) { codes += ";9" }
        codes += color(style.fg, base: 38)
        codes += color(style.bg, base: 48)
        return "\u{1b}[" + codes + "m"
    }

    private func color(_ color: Color, base: Int) -> String {
        switch colorDepth == .palette ? color.nearestIndexed : color {
        case .standard: return ""
        case .indexed(let index):
            if index < 8 { return ";\(base - 8 + Int(index))" }
            if index < 16 { return ";\(base + 52 + Int(index) - 8)" }
            return ";\(base);5;\(index)"
        case .rgb(let r, let g, let b): return ";\(base);2;\(r);\(g);\(b)"
        }
    }
}
