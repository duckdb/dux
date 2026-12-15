// The colours of SQL in the editor, for a window that is not the Mac's: the design manual's palette, the same
// values as the Mac app's (`DuckDBColors` in LauncherCore, which the Mac's editor theme reads; a test holds the
// two together). 0xRRGGBB.
import Foundation

public struct EditorPalette: Equatable, Sendable {
    public var background: UInt32
    public var foreground: UInt32
    public var comment: UInt32
    public var keyword: UInt32
    public var string: UInt32
    public var number: UInt32
    public var function: UInt32
    public var error: UInt32

    public static let light = EditorPalette(background: 0xF2F2F2, foreground: 0x0D0D0D, comment: 0x626262, keyword: 0x005FFF, string: 0x875F00,
                                            number: 0xD700AF, function: 0x008700, error: 0xD70000)
    public static let dark = EditorPalette(background: 0x1A1A1A, foreground: 0xF2F2F2, comment: 0x888888, keyword: 0x5FAFFF, string: 0xFFD700,
                                           number: 0xFF00FF, function: 0x00AF00, error: 0xFF6A6A)

    public static func palette(dark isDark: Bool) -> EditorPalette { isDark ? dark : light }

    /// The colour of a token's role; `plain` is the text's own.
    public func color(of role: SyntaxRole) -> UInt32 {
        switch role {
        case .plain: return foreground
        case .keyword: return keyword
        case .string: return string
        case .number: return number
        case .comment: return comment
        case .function: return function
        }
    }

    public static func hex(_ value: UInt32) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return "#" + String(repeating: "0", count: max(0, 6 - digits.count)) + digits
    }
}
