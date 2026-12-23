// What Clear does in a terminal of the app (View > Clear): the one rule for the Mac's terminal window and for
// Terminal mode of the window for Windows.
//
// At a line editor's prompt the lines above go and the program is asked to draw its prompt again (Ctrl-L, which
// DuckDB's client answers by clearing the screen). A program that is busy reads no key: Ctrl-L would wait, and
// clear the screen when the program is next at its prompt, with what it had printed by then. The screen is cleared
// by the window instead, and nothing is typed. A program that has ended reads nothing either.
import Foundation

public enum TerminalClear: Equatable, Sendable {
    /// The program is at its prompt and reads its keys itself: it clears the screen and draws the prompt again.
    case byTheProgram
    /// The program is busy, or has ended: the window clears the screen, and the program is told nothing.
    case byTheWindow

    /// Which of the two it is. `readsKeysItself`: the program reads its keys one by one (a line editor at its
    /// prompt), not lines that the terminal collects for it.
    public static func way(isRunning: Bool, readsKeysItself: Bool) -> TerminalClear {
        isRunning && readsKeysItself ? .byTheProgram : .byTheWindow
    }

    /// What forgets the lines above the screen (the scrollback).
    public static let forgetsLinesAbove = "\u{1b}[3J"
    /// What empties the screen and puts the cursor at its beginning.
    public static let emptiesTheScreen = "\u{1b}[2J\u{1b}[H"

    /// What the window's terminal emulation is fed.
    public var fed: String {
        switch self {
        case .byTheProgram: return TerminalClear.forgetsLinesAbove
        case .byTheWindow: return TerminalClear.forgetsLinesAbove + TerminalClear.emptiesTheScreen
        }
    }

    /// What is typed to the program: Ctrl-L at its prompt, nothing otherwise.
    public var typed: [UInt8] {
        switch self {
        case .byTheProgram: return [0x0c]
        case .byTheWindow: return []
        }
    }
}
