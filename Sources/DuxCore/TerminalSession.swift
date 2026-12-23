// Terminal mode behind the window: DuckDB's command line client on a pseudo-console, what it prints read by
// the terminal emulation the Mac app uses as well (SwiftTerm's engine, without its views). The window asks
// for the screen as lines of runs of text with their colours, and sends what is typed.
#if os(Windows)
import AppBasics
import Foundation
import SwiftTerm
import WinSDK

@MainActor
final class TerminalSession: TerminalDelegate {
    private var terminal: Terminal!
    private var console: PseudoConsole?
    private var cursorShown = true
    private(set) var exitCode: Int32?
    /// Something on the screen changed.
    var onChange: (() -> Void)?

    init(columns: Int, rows: Int) {
        terminal = Terminal(delegate: self, options: TerminalOptions(cols: max(20, columns), rows: max(4, rows)))
    }

    var isRunning: Bool { console?.isRunning ?? false }

    /// Starts a program. `nil`: started.
    @discardableResult
    func start(commandLine: String, directory: String?) -> String? {
        let console = PseudoConsole()
        console.onData = { [weak self] bytes in
            guard let self else { return }
            self.terminal.feed(byteArray: bytes)
            self.onChange?()
        }
        console.onExit = { [weak self] code in
            guard let self else { return }
            self.exitCode = code
            self.terminal.feed(text: "\r\n[The session has ended.]\r\n")
            self.onChange?()
        }
        if let problem = console.start(commandLine: commandLine, columns: terminal.cols, rows: terminal.rows, directory: directory) {
            terminal.feed(text: "DuckDB's client could not be started: \(problem)\r\n")
            onChange?()
            return problem
        }
        self.console = console
        return nil
    }

    func say(_ text: String) {
        terminal.feed(text: text)
        onChange?()
    }

    func end() {
        console?.close()
        console = nil
    }

    func resize(columns: Int, rows: Int) {
        let columns = max(20, columns), rows = max(4, rows)
        guard columns != terminal.cols || rows != terminal.rows else { return }
        terminal.resize(cols: columns, rows: rows)
        console?.resize(columns: columns, rows: rows)
        onChange?()
    }

    func type(_ text: String) {
        // (Enter and Backspace as terminals send them.)
        console?.write(Array(text.replacingOccurrences(of: "\r\n", with: "\r").replacingOccurrences(of: "\n", with: "\r").replacingOccurrences(of: "\u{8}", with: "\u{7f}").utf8))
    }

    /// The program reads its keys itself (it is at a line editor's prompt); `nil`: not known, or no program runs.
    var readsKeysItself: Bool? { isRunning ? console?.readsKeysItself : nil }

    /// View > Clear, by the rule the Mac's terminal follows (`TerminalClear`). At its prompt the client is typed
    /// Ctrl-L: it empties the screen and draws its prompt again. While a statement runs it reads no key, so the
    /// screen is emptied without it, and what the statement prints afterwards stays. Here the screen is the
    /// pseudo-console's first and the window's after it, so it is the console's screen that is emptied; the
    /// window's only when no program is left to print on it.
    func clear() {
        let running = isRunning
        // (When the console cannot be asked, the program is taken to be at its prompt, where it mostly is.)
        let way = TerminalClear.way(isRunning: running, readsKeysItself: readsKeysItself ?? true)
        switch way {
        case .byTheProgram:
            terminal.feed(text: way.fed)
            console?.write(way.typed)
        case .byTheWindow:
            if running, console?.emptyScreen() == true { terminal.feed(text: TerminalClear.forgetsLinesAbove) } else { terminal.feed(text: way.fed) }
        }
        onChange?()
    }

    /// A key that is no character: "up", "down", "left", "right", "home", "end", "pageup", "pagedown", "delete", "f1"…"f12".
    func key(_ name: String, control: Bool) {
        let application = terminal.applicationCursor
        let bytes: [UInt8]?
        switch name {
        case "up": bytes = application ? EscapeSequences.moveUpApp : EscapeSequences.moveUpNormal
        case "down": bytes = application ? EscapeSequences.moveDownApp : EscapeSequences.moveDownNormal
        case "left": bytes = control ? [0x1b, 0x62] : application ? EscapeSequences.moveLeftApp : EscapeSequences.moveLeftNormal
        case "right": bytes = control ? [0x1b, 0x66] : application ? EscapeSequences.moveRightApp : EscapeSequences.moveRightNormal
        case "home": bytes = application ? EscapeSequences.moveHomeApp : EscapeSequences.moveHomeNormal
        case "end": bytes = application ? EscapeSequences.moveEndApp : EscapeSequences.moveEndNormal
        case "pageup": bytes = EscapeSequences.cmdPageUp
        case "pagedown": bytes = EscapeSequences.cmdPageDown
        case "delete": bytes = EscapeSequences.cmdDelKey
        case "backtab": bytes = EscapeSequences.cmdBackTab
        default:
            if name.hasPrefix("f"), let number = Int(name.dropFirst()), number >= 1, number <= 12 { bytes = EscapeSequences.cmdF[number - 1] } else { bytes = nil }
        }
        if let bytes { console?.write(bytes) }
    }

    nonisolated func send(source: Terminal, data: ArraySlice<UInt8>) {
        let bytes = Array(data)
        MainActor.assumeIsolated { console?.write(bytes) }
    }

    nonisolated func showCursor(source: Terminal) { MainActor.assumeIsolated { cursorShown = true } }
    nonisolated func hideCursor(source: Terminal) { MainActor.assumeIsolated { cursorShown = false } }

    // MARK: the screen

    /// The sixteen colours programs name by number, for a dark and for a light surface (DuckDB's blue, orange and yellow among them).
    private static let dark = ["#1e1e1e", "#e5484d", "#46a758", "#e2b100", "#2eafff", "#b68cff", "#4ccce6", "#d0d0d0",
                               "#7a7a7a", "#ff6369", "#72df59", "#fff100", "#6cc4ff", "#ca9bff", "#4cfcef", "#ffffff"]
    private static let light = ["#1a1a1a", "#c62828", "#1b7f2a", "#8a6d00", "#0a6fc2", "#7d3fc8", "#0b7c8c", "#5f5f5f",
                                "#8a8a8a", "#e5484d", "#2e9c3f", "#a98400", "#0996e1", "#7d66ff", "#0e9aae", "#1a1a1a"]

    private static func hex(_ r: Int, _ g: Int, _ b: Int) -> String { String(format: "#%02x%02x%02x", r, g, b) }

    /// `nil`: the surface's own colour.
    private static func color(_ color: Attribute.Color, dark isDark: Bool) -> String? {
        switch color {
        case .defaultColor, .defaultInvertedColor: return nil
        case .trueColor(let red, let green, let blue): return hex(Int(red), Int(green), Int(blue))
        case .ansi256(let code):
            let index = Int(code)
            if index < 16 { return (isDark ? dark : light)[index] }
            if index < 232 {
                let value = index - 16
                func level(_ v: Int) -> Int { v == 0 ? 0 : 55 + v * 40 }
                return hex(level(value / 36), level((value / 6) % 6), level(value % 6))
            }
            let gray = 8 + (index - 232) * 10
            return hex(gray, gray, gray)
        }
    }

    /// The screen for the window: every line as runs of text that look alike, and where the cursor is.
    func screen(dark: Bool) -> [String: Any] {
        var lines: [[[String: Any]]] = []
        for row in 0..<terminal.rows {
            var runs: [[String: Any]] = []
            guard let line = terminal.getLine(row: row) else { lines.append(runs); continue }
            var text = "", look: [String: Any] = [:], key = ""
            func flush() {
                guard !text.isEmpty else { return }
                var run = look
                run["t"] = text
                runs.append(run)
                text = ""
            }
            for column in 0..<terminal.cols {
                let cell = line[column]
                if cell.width == 0 { continue }
                let attribute = cell.attribute
                var foreground = TerminalSession.color(attribute.fg, dark: dark), background = TerminalSession.color(attribute.bg, dark: dark)
                var inverse = attribute.style.contains(.inverse)
                if case .defaultInvertedColor = attribute.fg { inverse.toggle(); foreground = nil }
                if case .defaultInvertedColor = attribute.bg { background = nil }
                var cellLook: [String: Any] = [:]
                if let foreground { cellLook["f"] = foreground }
                if let background { cellLook["b"] = background }
                if inverse { cellLook["i"] = true }
                if attribute.style.contains(.bold) { cellLook["bold"] = true }
                if attribute.style.contains(.underline) { cellLook["u"] = true }
                if attribute.style.contains(.dim) { cellLook["dim"] = true }
                let cellKey = "\(foreground ?? "")|\(background ?? "")|\(inverse)|\(attribute.style.rawValue)"
                if cellKey != key { flush(); key = cellKey; look = cellLook }
                let character = terminal.getCharacter(for: cell)
                text.append(character == "\u{0}" || attribute.style.contains(.invisible) ? " " : character)
            }
            flush()
            lines.append(runs)
        }
        let cursor = terminal.getCursorLocation()
        return ["columns": terminal.cols, "rows": terminal.rows, "lines": lines,
                "cursor": ["x": cursor.x, "y": cursor.y, "shown": cursorShown && exitCode == nil],
                "running": isRunning]
    }
}
#endif
