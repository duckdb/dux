// The colours of the interface, light and dark: the Mac app's windows in a terminal's cells.
// The colours of code are DuckDB's own, the values of Sources/LauncherCore/DuckDBColors.swift
// (duckdb.org's code blocks); that file says where they come from. LauncherCore is the Mac
// app's, so its two schemes are repeated here: change them there first.
import Foundation
import TerminalKit
import Workbench

public struct Theme: Equatable, Sendable {
    public var isDark: Bool
    /// The window: what is behind everything.
    public var background: Color
    /// The sidebar, the bars over and under the content.
    public var chrome: Color
    /// A panel or a card on the window.
    public var raised: Color
    /// The editor's and the terminal's own background (DuckDB's code box).
    public var code: Color
    public var text: Color
    public var secondary: Color
    public var tertiary: Color
    public var separator: Color
    /// The selected row or tab, where the keyboard is.
    public var selection: Color
    /// The same where the keyboard is elsewhere.
    public var selectionQuiet: Color
    /// Selected text in an editor.
    public var textSelection: Color
    public var accent: Color
    public var accentText: Color
    public var warning: Color
    public var error: Color
    public var success: Color
    // Code.
    public var keyword: Color
    public var string: Color
    public var number: Color
    public var function: Color
    public var comment: Color
    public var codeText: Color
    /// The 16 colours a program in the terminal mode names by number.
    public var ansi: [Color]

    public static let dark = Theme(
        isDark: true,
        background: Color(hex: 0x1E1E1E), chrome: Color(hex: 0x262626), raised: Color(hex: 0x2D2D2D), code: Color(hex: 0x1A1A1A),
        text: Color(hex: 0xF2F2F2), secondary: Color(hex: 0xA8A8A8), tertiary: Color(hex: 0x767676), separator: Color(hex: 0x3D3D3D),
        selection: Color(hex: 0x1F5FBF), selectionQuiet: Color(hex: 0x3A3A3A), textSelection: Color(hex: 0x264F78),
        accent: Color(hex: 0x5FAFFF), accentText: Color(hex: 0xFFFFFF), warning: Color(hex: 0xFFB000), error: Color(hex: 0xFF6A6A), success: Color(hex: 0x5FD75F),
        keyword: Color(hex: 0x5FAFFF), string: Color(hex: 0xFFD700), number: Color(hex: 0xFF00FF), function: Color(hex: 0x00AF00),
        comment: Color(hex: 0x888888), codeText: Color(hex: 0xF2F2F2),
        ansi: [0x3D3D3D, 0xFF6A6A, 0x00AF00, 0xFFD700, 0x5FAFFF, 0xFF00FF, 0x39C5CF, 0xC8C8C8,
               0x888888, 0xFF9A9A, 0x5FD75F, 0xFFE75F, 0x8FC7FF, 0xFF7FFF, 0x7FE1E9, 0xF2F2F2].map { Color(hex: $0) })

    public static let light = Theme(
        isDark: false,
        background: Color(hex: 0xFFFFFF), chrome: Color(hex: 0xECECEC), raised: Color(hex: 0xF5F5F5), code: Color(hex: 0xF2F2F2),
        text: Color(hex: 0x0D0D0D), secondary: Color(hex: 0x5E5E5E), tertiary: Color(hex: 0x8E8E8E), separator: Color(hex: 0xD0D0D0),
        selection: Color(hex: 0x0A60E0), selectionQuiet: Color(hex: 0xDCDCDC), textSelection: Color(hex: 0xB3D7FF),
        accent: Color(hex: 0x005FFF), accentText: Color(hex: 0xFFFFFF), warning: Color(hex: 0xB86E00), error: Color(hex: 0xD70000), success: Color(hex: 0x008700),
        keyword: Color(hex: 0x005FFF), string: Color(hex: 0x875F00), number: Color(hex: 0xD700AF), function: Color(hex: 0x008700),
        comment: Color(hex: 0x626262), codeText: Color(hex: 0x0D0D0D),
        ansi: [0x0D0D0D, 0xD70000, 0x008700, 0x875F00, 0x005FFF, 0xD700AF, 0x007F8A, 0x6E6E6E,
               0x626262, 0xAF0000, 0x006B00, 0x6B4C00, 0x0047C2, 0xA80089, 0x00646D, 0x8A8A8A].map { Color(hex: $0) })

    // MARK: styles made of the colours

    public var base: Style { Style(fg: text, bg: background) }
    public var chromeStyle: Style { Style(fg: text, bg: chrome) }
    public var quiet: Style { Style(fg: secondary, bg: background) }
    public var faint: Style { Style(fg: tertiary, bg: background) }
    public var line: Style { Style(fg: separator, bg: background) }
    public var selected: Style { Style(fg: accentText, bg: selection) }
    public var selectedQuiet: Style { Style(fg: text, bg: selectionQuiet) }
    public var codeStyle: Style { Style(fg: codeText, bg: code) }

    /// A button: the one Return presses stands out.
    public func button(isDefault: Bool, isFocused: Bool) -> Style {
        if isFocused { return Style(fg: accentText, bg: selection, .bold) }
        return isDefault ? Style(fg: accentText, bg: selection.mixed(with: background, 0.35)) : Style(fg: text, bg: separator)
    }

    /// The colour of a kind of token in SQL.
    public func color(for role: SyntaxRole) -> Color {
        switch role {
        case .keyword: return keyword
        case .string: return string
        case .number: return number
        case .comment: return comment
        case .function: return function
        default: return codeText
        }
    }
}

/// System, Light or Dark, as in the Mac app's Settings. "System" in a terminal is what the
/// terminal's own background says.
public enum Appearance: String, CaseIterable, Sendable {
    case system, light, dark

    public var title: String {
        switch self {
        case .system: return "Terminal"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}
