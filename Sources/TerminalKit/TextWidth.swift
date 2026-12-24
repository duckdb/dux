// How many columns a character takes in a terminal: 0 (combining), 1, or 2 (East Asian wide,
// emoji). The terminals' own tables differ at the edges; this is the common ground.
import Foundation

public enum TextWidth {
    public static func of(_ character: Character) -> Int {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return 0 }
        let value = first.value
        if value < 0x7f { return value < 0x20 ? 0 : 1 }
        if value < 0xa0 { return 0 }
        if value < 0x300 { return 1 }
        // A character shown as an emoji picture: by itself, or because a variation selector says so.
        if scalars.count > 1 {
            for scalar in scalars.dropFirst() {
                if scalar.value == 0xfe0f, first.properties.isEmoji { return 2 }
                if scalar.value == 0x200d { return 2 }          // a joined sequence
                if scalar.value >= 0x1f3fb && scalar.value <= 0x1f3ff { return 2 }  // a skin tone
            }
            if value >= 0x1f1e6 && value <= 0x1f1ff { return 2 }   // a flag
        }
        return of(scalar: first)
    }

    public static func of(scalar: Unicode.Scalar) -> Int {
        let value = scalar.value
        if value < 0x7f { return value < 0x20 ? 0 : 1 }
        if value < 0xa0 { return 0 }
        if value < 0x300 { return 1 }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .enclosingMark, .format, .control: return value == 0xad ? 1 : 0
        default: break
        }
        if isWide(value) { return 2 }
        if value >= 0x1f000, scalar.properties.isEmojiPresentation { return 2 }
        if value < 0x1f000, value >= 0x2300, scalar.properties.isEmojiPresentation { return 2 }
        return 1
    }

    private static func isWide(_ v: UInt32) -> Bool {
        (v >= 0x1100 && v <= 0x115f) || (v >= 0x2e80 && v <= 0x303e) || (v >= 0x3041 && v <= 0x33ff) ||
        (v >= 0x3400 && v <= 0x4dbf) || (v >= 0x4e00 && v <= 0x9fff) || (v >= 0xa000 && v <= 0xa4cf) ||
        (v >= 0xa960 && v <= 0xa97f) || (v >= 0xac00 && v <= 0xd7a3) || (v >= 0xf900 && v <= 0xfaff) ||
        (v >= 0xfe30 && v <= 0xfe4f) || (v >= 0xfe50 && v <= 0xfe6f) || (v >= 0xff00 && v <= 0xff60) ||
        (v >= 0xffe0 && v <= 0xffe6) || (v >= 0x1f300 && v <= 0x1f64f) || (v >= 0x1f680 && v <= 0x1f6ff) ||
        (v >= 0x1f900 && v <= 0x1f9ff) || (v >= 0x1fa70 && v <= 0x1faff) || (v >= 0x20000 && v <= 0x3fffd)
    }

    public static func of(_ text: String) -> Int {
        var total = 0
        for character in text { total += of(character) }
        return total
    }

    public static func of(_ text: Substring) -> Int {
        var total = 0
        for character in text { total += of(character) }
        return total
    }

    /// The longest beginning of `text` that fits into `width` columns.
    public static func prefix(_ text: String, fitting width: Int) -> Substring {
        var used = 0
        var index = text.startIndex
        while index < text.endIndex {
            let w = of(text[index])
            if used + w > width { break }
            used += w
            index = text.index(after: index)
        }
        return text[text.startIndex..<index]
    }

    /// `text` cut to `width` columns, with an ellipsis as its last column when it was cut.
    public static func truncated(_ text: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        if of(text) <= width { return text }
        return String(prefix(text, fitting: width - 1)) + "…"
    }

    /// `text` cut in the middle (a path: its beginning and its end say most).
    public static func truncatedMiddle(_ text: String, to width: Int) -> String {
        guard width > 0 else { return "" }
        if of(text) <= width { return text }
        let head = (width - 1) / 2, tail = width - 1 - head
        var end = text.endIndex, used = 0
        while end > text.startIndex {
            let before = text.index(before: end)
            let w = of(text[before])
            if used + w > tail { break }
            used += w
            end = before
        }
        return String(prefix(text, fitting: head)) + "…" + String(text[end...])
    }

    /// `text` with spaces after it (or before it) up to `width` columns; cut when it is longer.
    public static func padded(_ text: String, to width: Int, trailing: Bool = false) -> String {
        let cut = truncated(text, to: width)
        let space = String(repeating: " ", count: max(0, width - of(cut)))
        return trailing ? space + cut : cut + space
    }

    /// `text` in lines of at most `width` columns, broken at spaces where there are any. A
    /// line break in the text is kept.
    public static func wrapped(_ text: String, to width: Int) -> [String] {
        guard width > 0 else { return [] }
        var lines: [String] = []
        for paragraph in text.split(separator: "\n", omittingEmptySubsequences: false) {
            var line = "", used = 0
            for word in paragraph.split(separator: " ", omittingEmptySubsequences: false) {
                let w = of(word)
                if used > 0, used + 1 + w > width {
                    lines.append(line)
                    line = ""; used = 0
                }
                if used > 0 { line.append(" "); used += 1 }
                if w <= width {
                    line.append(contentsOf: word); used += w
                } else {
                    // A word longer than a line is cut wherever the line ends.
                    for character in word {
                        let cw = of(character)
                        if used + cw > width { lines.append(line); line = ""; used = 0 }
                        line.append(character); used += cw
                    }
                }
            }
            lines.append(line)
        }
        return lines
    }
}
