// Prose in cells: the paragraphs, headings, lists, code and small tables of an answer in Ask
// and of a page of the help (`ProseBlock`, Workbench), wrapped to a width, as lines of
// styled pieces. A piece may lead somewhere (a link); the caller says what a click does.
import Foundation
import TerminalKit
import Workbench

public struct ProseLine: Sendable {
    public struct Span: Sendable {
        public var text: String
        public var style: Style
        /// Where the words lead: "help:topic#anchor", a web address, "cite:<id>".
        public var link: String?
        public init(_ text: String, _ style: Style, link: String? = nil) {
            self.text = text
            self.style = style
            self.link = link
        }
    }

    public var spans: [Span]
    /// The first line of a block with an anchor (a heading of the help): scrolled to by links.
    public var block: Int?

    public init(_ spans: [Span] = [], block: Int? = nil) {
        self.spans = spans
        self.block = block
    }

    public var width: Int { spans.reduce(0) { $0 + TextWidth.of($1.text) } }
    public var text: String { spans.map(\.text).joined() }
    public var isBlank: Bool { spans.allSatisfy { $0.text.allSatisfy { $0 == " " } } }
}

public enum ProseLayout {
    /// The lines of `blocks` at `width` columns. Blocks are set apart by an empty line; the
    /// last block has none after it.
    public static func lines(_ blocks: [ProseBlock], width: Int, theme: Theme, background: Color) -> [ProseLine] {
        var lines: [ProseLine] = []
        let width = max(8, width)
        let text = Style(fg: theme.text, bg: background)
        for (number, block) in blocks.enumerated() {
            if number > 0 { lines.append(ProseLine()) }
            let first = lines.count
            switch block {
            case .paragraph(let inlines):
                lines += wrap(words(of: inlines, base: text, theme: theme, background: background), width: width)
            case .heading(let level, let inlines):
                let style = level <= 1 ? Style(fg: theme.text, bg: background, [.bold, .underline]) : Style(fg: level == 2 ? theme.text : theme.secondary, bg: background, .bold)
                lines += wrap(words(of: inlines, base: style, theme: theme, background: background), width: width)
            case .list(let ordered, let items, let start):
                for (index, item) in items.enumerated() {
                    let marker = ordered ? "\(start + index). " : "• "
                    let indent = TextWidth.of(marker)
                    let wrapped = wrap(words(of: item, base: text, theme: theme, background: background), width: max(8, width - indent - 1))
                    for (row, line) in wrapped.enumerated() {
                        var spans = [ProseLine.Span(row == 0 ? " " + marker : String(repeating: " ", count: indent + 1), Style(fg: theme.tertiary, bg: background))]
                        spans += line.spans
                        lines.append(ProseLine(spans))
                    }
                }
            case .code(_, let code):
                let style = Style(fg: theme.codeText, bg: theme.code)
                for row in code.split(separator: "\n", omittingEmptySubsequences: false) {
                    let shown = String(row).replacingOccurrences(of: "\t", with: "    ")
                    // A line of code longer than the width goes on in the next line, indented.
                    var rest = Substring(shown)
                    var isFirst = true
                    repeat {
                        let room = max(4, width - 2 - (isFirst ? 0 : 2))
                        let piece = TextWidth.prefix(String(rest), fitting: room)
                        let taken = String(piece)
                        let padded = (isFirst ? " " : "   ") + taken
                        lines.append(ProseLine([ProseLine.Span(padded + String(repeating: " ", count: max(0, width - TextWidth.of(padded))), style)]))
                        rest = rest.dropFirst(taken.count)
                        isFirst = false
                    } while !rest.isEmpty
                }
            case .table(let table):
                lines += self.table(table, width: width, theme: theme, background: background)
            }
            if first < lines.count { lines[first].block = number }
        }
        return lines
    }

    private struct Word {
        var text: String
        var style: Style
        var link: String?
        /// Stands directly behind the word before it (no space between them).
        var glued: Bool
    }

    private static func words(of inlines: [ProseInline], base: Style, theme: Theme, background: Color) -> [Word] {
        var words: [Word] = []
        var endsInSpace = true
        func add(_ text: String, _ style: Style, link: String? = nil, whole: Bool = false) {
            guard !text.isEmpty else { return }
            if whole {
                words.append(Word(text: text, style: style, link: link, glued: !endsInSpace))
                endsInSpace = false
                return
            }
            var current = ""
            var startsGlued = !endsInSpace
            for character in text {
                if character == " " || character == "\n" {
                    if !current.isEmpty { words.append(Word(text: current, style: style, link: link, glued: startsGlued)); current = "" }
                    startsGlued = false
                    endsInSpace = true
                } else {
                    current.append(character)
                    endsInSpace = false
                }
            }
            if !current.isEmpty { words.append(Word(text: current, style: style, link: link, glued: startsGlued)) }
        }
        for inline in inlines {
            switch inline {
            case .text(let text): add(text, base)
            case .bold(let text): add(text, base.bold)
            case .italic(let text): add(text, base.italic)
            case .code(let text): add(text, Style(fg: theme.string, bg: background), whole: TextWidth.of(text) <= 40)
            case .citation(let id, let number): add("[\(number)]", Style(fg: theme.accent, bg: background), link: "cite:" + id, whole: true)
            case .link(let text, let target): add(text, Style(fg: theme.accent, bg: background, .underline), link: target)
            }
        }
        return words
    }

    private static func wrap(_ words: [Word], width: Int) -> [ProseLine] {
        var lines: [ProseLine] = []
        var spans: [ProseLine.Span] = []
        var used = 0
        func flush() {
            lines.append(ProseLine(spans))
            spans = []
            used = 0
        }
        for word in words {
            var text = word.text
            var wordWidth = TextWidth.of(text)
            let space = used > 0 && !word.glued ? 1 : 0
            if used > 0, used + space + wordWidth > width { flush() } else if space == 1 {
                // The space takes the style of what goes on (an underlined link stays whole).
                let previous = spans.last
                let joined = previous?.link != nil && previous?.link == word.link
                spans.append(ProseLine.Span(" ", joined ? word.style : Style(fg: word.style.fg, bg: word.style.bg), link: joined ? word.link : nil))
                used += 1
            }
            // A word that is longer than a line is cut wherever lines end.
            while wordWidth > width - used {
                let piece = String(TextWidth.prefix(text, fitting: max(1, width - used)))
                spans.append(ProseLine.Span(piece, word.style, link: word.link))
                text = String(text.dropFirst(piece.count))
                wordWidth = TextWidth.of(text)
                flush()
            }
            if !text.isEmpty {
                spans.append(ProseLine.Span(text, word.style, link: word.link))
                used += wordWidth
            }
        }
        if !spans.isEmpty || lines.isEmpty { flush() }
        return lines
    }

    private static func table(_ table: ProseTable, width: Int, theme: Theme, background: Color) -> [ProseLine] {
        let count = table.isNumeric.count
        guard count > 0 else { return [] }
        let text = Style(fg: theme.text, bg: background)
        func plain(_ cell: [ProseInline]) -> String { HelpDocument.plain(cell).replacingOccurrences(of: "\n", with: " ") }
        let header = table.header?.map(plain)
        let rows = table.rows.map { $0.map(plain) }
        var widths = [Int](repeating: 3, count: count)
        for row in rows + (header.map { [$0] } ?? []) {
            for (column, cell) in row.enumerated() where column < count { widths[column] = max(widths[column], TextWidth.of(cell)) }
        }
        // Too wide: the widest columns give way first.
        let available = max(count * 4, width - 2 * (count - 1))
        while widths.reduce(0, +) > available, let widest = widths.indices.max(by: { widths[$0] < widths[$1] }), widths[widest] > 4 {
            widths[widest] -= 1
        }
        func line(_ cells: [String], _ style: Style) -> ProseLine {
            var spans: [ProseLine.Span] = []
            for column in 0..<count {
                let cell = column < cells.count ? cells[column] : ""
                spans.append(ProseLine.Span(TextWidth.padded(cell, to: widths[column], trailing: table.isNumeric[column]), style))
                if column < count - 1 { spans.append(ProseLine.Span("  ", style)) }
            }
            return ProseLine(spans)
        }
        var lines: [ProseLine] = []
        if let header {
            lines.append(line(header, text.bold))
            lines.append(ProseLine([ProseLine.Span(widths.map { String(repeating: "─", count: $0) }.joined(separator: "  "), Style(fg: theme.separator, bg: background))]))
        }
        for row in rows { lines.append(line(row, text)) }
        return lines
    }

    /// Draws one line; a piece with a link answers a click by calling `onLink` with where it leads.
    @MainActor
    public static func draw(_ line: ProseLine, on canvas: Canvas, x: Int, y: Int, onLink: ((String) -> Void)? = nil) {
        var column = x
        for span in line.spans {
            let width = canvas.put(span.text, x: column, y: y, style: span.style)
            if let link = span.link, let onLink {
                canvas.onClick(Rect(x: column, y: y, width: width, height: 1)) { onLink(link) }
            }
            column += width
        }
    }
}
