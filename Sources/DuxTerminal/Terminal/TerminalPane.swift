// The terminal mode of a window: the DuckDB command line client on a pseudo-terminal
// (`PtyChild`), shown in cells. What the client prints is read by SwiftTerm's terminal
// emulation, without a view of its own (the same emulation as the Mac app's terminal
// windows); each frame the emulation's screen is copied into the interface's cells, and keys
// go to the client as the bytes a terminal sends.
import Foundation
import SwiftTerm
import TerminalKit

@MainActor
public final class TerminalPane {
    /// What the emulation tells: its answers to the client's questions (which go back to the
    /// client), the window title, whether the cursor shows, and the two colours the client
    /// asks for to choose its light or its dark set of highlight colours.
    private final class Bridge: TerminalDelegate {
        var onSend: (([UInt8]) -> Void)?
        var onTitle: ((String) -> Void)?
        var onCursor: ((Bool) -> Void)?
        var foreground = SwiftTerm.Color(red: 0xf2f2, green: 0xf2f2, blue: 0xf2f2)
        var background = SwiftTerm.Color(red: 0x1a1a, green: 0x1a1a, blue: 0x1a1a)

        func send(source: Terminal, data: ArraySlice<UInt8>) { onSend?(Array(data)) }
        func setTerminalTitle(source: Terminal, title: String) { onTitle?(title) }
        func showCursor(source: Terminal) { onCursor?(true) }
        func hideCursor(source: Terminal) { onCursor?(false) }
        func getColors(source: Terminal) -> (foreground: SwiftTerm.Color, background: SwiftTerm.Color) { (foreground, background) }
    }

    private let terminal: Terminal
    private let bridge = Bridge()
    private var child: PtyChild?
    private let programName: String
    private var columns: Int
    private var rows: Int
    private var theme: Theme
    private var styles: [Attribute: Style] = [:]
    private var cursorIsShown = true
    /// The screen is scrolled back: where its bottom is, and where it was put.
    private var scrolledBack: (bottom: Int, at: Int)?
    private var typedSomething = false
    private var isHangingUp = false
    private var lastRect = Rect.zero

    public private(set) var isRunning = true
    /// The client ended by itself (.quit, Ctrl-D): `message` says how when it was not an
    /// ordinary end (an error before anything was typed, a signal); `nil` otherwise. Not
    /// called for an end that `hangUp()` asked for.
    public var onExit: ((_ message: String?) -> Void)?
    /// What the program set as the window's title, if anything.
    public private(set) var title: String?
    /// The mouse went down in the pane (the window gives it the keyboard).
    public var onFocusRequest: (() -> Void)?

    /// The environment of the client: what was given, as a terminal's programs expect it.
    /// What the terminal around this program says about itself is not true of this pane and
    /// is left out (COLORFGBG would overrule the colours the pane answers with).
    public static func clientEnvironment(_ environment: [String: String]) -> [String: String] {
        var result = environment
        for name in ["COLORFGBG", "TMUX", "TMUX_PANE", "STY", "LINES", "COLUMNS", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID", "KITTY_WINDOW_ID", "WEZTERM_PANE"] { result[name] = nil }
        result["TERM"] = "xterm-256color"
        result["COLORTERM"] = "truecolor"
        // (As in the Mac app's terminal windows: AppIdentity.termProgram in Sources/LauncherCore.)
        result["TERM_PROGRAM"] = "DuckDB"
        let language = [result["LC_ALL"], result["LC_CTYPE"], result["LANG"]].compactMap { $0 }.first { !$0.isEmpty } ?? ""
        if !language.uppercased().contains("UTF-8") && !language.uppercased().contains("UTF8") {
            result["LANG"] = "C.UTF-8"
            result["LC_ALL"] = nil
            result["LC_CTYPE"] = nil
        }
        return result
    }

    /// Starts `executable` with `arguments`. `preamble`: a dimmed first line (ModeSwitch.banner).
    /// Throws when the program cannot be started (`PtyChild.StartError`).
    public init(executable: String, arguments: [String], environment: [String: String], directory: String?, preamble: String?, theme: Theme) throws {
        self.theme = theme
        programName = URL(fileURLWithPath: executable).lastPathComponent
        columns = 80
        rows = 24
        terminal = Terminal(delegate: bridge, options: TerminalOptions(cols: columns, rows: rows, scrollback: 5_000))
        useColors(of: theme)
        bridge.onTitle = { [weak self] title in self?.title = title.isEmpty ? nil : title }
        bridge.onCursor = { [weak self] shown in self?.cursorIsShown = shown }
        bridge.onSend = { [weak self] bytes in self?.child?.write(bytes) }
        if let preamble, !preamble.isEmpty { terminal.feed(text: "\u{1b}[90m" + preamble + "\u{1b}[0m\r\n") }
        child = try PtyChild(executable: executable, arguments: arguments, environment: Self.clientEnvironment(environment), directory: directory,
                             columns: columns, rows: rows,
                             onOutput: { [weak self] bytes in
                                 MainActor.assumeIsolated { self?.received(bytes) }
                             },
                             onEnd: { [weak self] ending in
                                 MainActor.assumeIsolated { self?.ended(ending) }
                             })
    }

    deinit {
        // A pane that is let go of without `hangUp()`: its client does not stay behind.
        child?.hangUp()
    }

    private func useColors(of theme: Theme) {
        func color(_ color: TerminalKit.Color, else fallback: UInt16) -> SwiftTerm.Color {
            guard let c = color.components else { return SwiftTerm.Color(red: fallback, green: fallback, blue: fallback) }
            return SwiftTerm.Color(red: UInt16(c.r) * 257, green: UInt16(c.g) * 257, blue: UInt16(c.b) * 257)
        }
        bridge.foreground = color(theme.codeText, else: theme.isDark ? 0xf2f2 : 0x0d0d)
        bridge.background = color(theme.code, else: theme.isDark ? 0x1a1a : 0xf2f2)
        styles = [:]
    }

    private func received(_ bytes: [UInt8]) {
        terminal.feed(byteArray: bytes)
        // New lines bring the screen back to its bottom by themselves.
        if let scrolled = scrolledBack, terminal.buffer.yDisp != scrolled.at { scrolledBack = nil }
        TUI.shared?.setNeedsDisplay()
    }

    private func ended(_ ending: PtyChild.Ending) {
        isRunning = false
        cursorIsShown = false
        // As the Mac app's terminal windows have it (SessionEnd.action in Sources/LauncherCore):
        // an error status after something was typed is how a session with a mistake in it
        // ends, and nothing to speak of; an error before that, or a signal, is said.
        var message: String?
        switch ending {
        case .exited(0): break
        case .exited(let status): if !typedSomething { message = "\(programName) ended with exit status \(status)." }
        case .signaled(let signal):
            message = "\(programName) was ended by signal \(signal)\(PtyChild.signalName(signal).map { " (\($0))" } ?? "")."
        }
        if let message, !isHangingUp { terminal.feed(text: "\r\n\u{1b}[90m[\(message)]\u{1b}[0m\r\n") }
        TUI.shared?.setNeedsDisplay()
        if !isHangingUp { onExit?(message) }
    }

    // MARK: drawing

    // The DuckDB shell names its highlight colours by index in the 256-colour palette; the
    // window shows each of those indexes with duckdb.org's colour for that kind of token, in
    // the window's appearance. Where the indexes and the colours come from, and why, is at
    // the head of Sources/LauncherCore/DuckDBColors.swift (`indexedColors(dark:)`, which this
    // repeats: LauncherCore is the Mac app's): keyword 27/33, string 58/220, number 90/212,
    // prompt 166/208, error 124/203, schema name 25/39, database name 166/172.
    private func shellColor(_ index: UInt8) -> TerminalKit.Color? {
        let dark = theme.isDark
        switch index {
        case 27, 33: return theme.keyword
        case 58, 220: return theme.string
        case 90, 212: return theme.number
        case 166, 208: return TerminalKit.Color(hex: 0xE15300)
        case 124, 203: return theme.error
        case 25, 39: return TerminalKit.Color(hex: dark ? 0x00AFFF : 0x005FAF)
        case 172: return TerminalKit.Color(hex: dark ? 0xD78700 : 0xE15300)
        default: return nil
        }
    }

    private func color(_ color: Attribute.Color, isForeground: Bool) -> TerminalKit.Color {
        switch color {
        case .ansi256(let code):
            if code < 16 { return Int(code) < theme.ansi.count ? theme.ansi[Int(code)] : .indexed(code) }
            return shellColor(code) ?? .indexed(code)
        case .trueColor(let red, let green, let blue): return .rgb(red, green, blue)
        case .defaultColor: return isForeground ? theme.codeText : theme.code
        case .defaultInvertedColor: return isForeground ? theme.code : theme.codeText
        }
    }

    private func style(for attribute: Attribute) -> Style {
        if let known = styles[attribute] { return known }
        var fg = color(attribute.fg, isForeground: true)
        var bg = color(attribute.bg, isForeground: false)
        let flags = attribute.style
        if flags.contains(.inverse) { swap(&fg, &bg) }
        var attributes: Attributes = []
        if flags.contains(.bold) { attributes.insert(.bold) }
        if flags.contains(.dim) { attributes.insert(.dim) }
        if flags.contains(.italic) { attributes.insert(.italic) }
        if flags.contains(.underline) { attributes.insert(.underline) }
        if flags.contains(.crossedOut) { attributes.insert(.strikethrough) }
        if flags.contains(.invisible) { fg = bg }
        let style = Style(fg: fg, bg: bg, attributes)
        if styles.count > 4_000 { styles = [:] }
        styles[attribute] = style
        return style
    }

    /// Draws the client's screen into `rect`. A pane of another size than last time: the
    /// emulation and the client's terminal are told (the client gets SIGWINCH).
    public func draw(_ canvas: Canvas, in rect: Rect, theme: Theme, isFocused: Bool) {
        if theme != self.theme {
            self.theme = theme
            useColors(of: theme)
        }
        lastRect = rect
        canvas.fill(rect, theme.codeStyle)
        guard rect.width >= 2, rect.height >= 1 else { return }
        if rect.width != columns || rect.height != rows {
            columns = rect.width
            rows = rect.height
            scrolledBack = nil
            terminal.resize(cols: columns, rows: rows)
            child?.resize(columns: columns, rows: rows)
        }
        let clip = canvas.clipped(to: rect)
        for row in 0..<rows {
            guard let line = terminal.getLine(row: row) else { continue }
            let count = min(columns, line.count)
            var column = 0
            while column < count {
                let cell = line[column]
                let width = Int(cell.width)
                if width == 0 {
                    // (The second half of a wide character: drawn with the first.)
                    column += 1
                    continue
                }
                var character = terminal.getCharacter(for: cell)
                if character == "\0" || TextWidth.of(character) == 0 { character = " " }
                let style = style(for: cell.attribute)
                let x = rect.x + column, y = rect.y + row
                if TextWidth.of(character) != width {
                    // Where the emulation and the interface count a character's cells differently, the emulation's count holds.
                    clip.fill(Rect(x: x, y: y, width: max(1, width), height: 1), style)
                    if TextWidth.of(character) < width { clip.put(String(character), x: x, y: y, style: style) }
                } else {
                    clip.put(String(character), x: x, y: y, style: style)
                }
                column += max(1, width)
            }
        }
        if scrolledBack != nil {
            let note = " scrolled back · any key returns "
            if rect.width > TextWidth.of(note) + 2 {
                clip.putRight(note, right: rect.maxX, y: rect.y, style: Style(fg: theme.accentText, bg: theme.selection))
            }
        } else if isFocused, isRunning, cursorIsShown {
            let cursor = terminal.getCursorLocation()
            canvas.showCursor(x: rect.x + min(cursor.x, columns - 1), y: rect.y + cursor.y, shape: .block)
        }
        canvas.hit(rect) { [weak self] event in
            guard let self else { return false }
            switch event.kind {
            case .wheel(_, let dy):
                // (A program on the alternate screen has no lines above its screen.)
                if dy != 0, !self.terminal.isCurrentBufferAlternate { self.scroll(by: dy * 3) }
                return true
            case .down:
                self.onFocusRequest?()
                return true
            default: return true
            }
        }
    }

    private func scroll(by lines: Int) {
        let current = terminal.buffer.yDisp
        let bottom = scrolledBack?.bottom ?? current
        let target = max(0, min(bottom, current + lines))
        guard target != current else { return }
        terminal.buffer.yDisp = target
        scrolledBack = target == bottom ? nil : (bottom, target)
    }

    private func scrollToBottom() {
        guard let scrolled = scrolledBack else { return }
        terminal.buffer.yDisp = scrolled.bottom
        scrolledBack = nil
    }

    // MARK: what is typed

    /// The key goes to the client, as the bytes a terminal sends for it. False when there is
    /// no client any more.
    public func key(_ event: KeyEvent) -> Bool {
        guard isRunning, let child else { return false }
        scrollToBottom()
        let bytes = event.legacyBytes(applicationCursor: terminal.applicationCursor)
        guard !bytes.isEmpty else { return true }
        typedSomething = true
        child.write(bytes)
        return true
    }

    /// Pasted text: between the marks of a paste when the client asked for them, so that it
    /// takes the text as text and not as keys.
    public func paste(_ text: String) {
        guard isRunning, let child, !text.isEmpty else { return }
        scrollToBottom()
        typedSomething = true
        // (A terminal sends Return, not a line feed; and the text must not hold the mark that ends a paste.)
        let cleaned = text.replacingOccurrences(of: "\u{1b}[201~", with: "").replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r")
        if terminal.bracketedPasteMode {
            child.write(Array(("\u{1b}[200~" + cleaned + "\u{1b}[201~").utf8))
        } else {
            child.write(Array(cleaned.utf8))
        }
    }

    /// View > Clear. At a line editor's prompt the lines above go and the client is asked to
    /// draw its prompt again (Ctrl-L, which it answers by clearing the screen). A client
    /// that is busy reads no key: the screen is cleared here instead, and nothing is typed.
    /// (The same as `PtyProcess.clear` of the Mac app's terminal windows.)
    public func clear() {
        scrollToBottom()
        if isRunning, let child, child.readsKeysItself {
            terminal.feed(text: "\u{1b}[3J")
            child.write([0x0c])
        } else {
            terminal.feed(text: "\u{1b}[3J\u{1b}[2J\u{1b}[H")
        }
        TUI.shared?.setNeedsDisplay()
    }

    /// Ends the client as a closing window does (a hang-up; killed after two seconds if it
    /// does not leave) and returns when it is gone, so that the database file is free again:
    /// after four seconds at most. `onExit` is not called for this end.
    public func hangUp() async {
        guard let child, child.isRunning else {
            isRunning = false
            return
        }
        isHangingUp = true
        child.hangUp()
        let deadline = Date().addingTimeInterval(4)
        while child.isRunning, Date() < deadline {
            try? await Task.sleep(nanoseconds: 30_000_000)
        }
        isRunning = false
    }

    /// What is on the client's screen, row by row (for tests, and for looking without a terminal).
    public var screenText: String {
        (0..<rows).map { row -> String in
            guard let line = terminal.getLine(row: row) else { return "" }
            var text = ""
            for column in 0..<min(columns, line.count) where line[column].width > 0 {
                let character = terminal.getCharacter(for: line[column])
                text.append(character == "\0" ? " " : character)
            }
            return text
        }.joined(separator: "\n")
    }
}
