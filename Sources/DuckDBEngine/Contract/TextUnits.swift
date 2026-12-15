// Replacing a stretch of a text that is counted in UTF-16 units, the same on every system.
import Foundation

public extension NSString {
    /// The text with `range` replaced: a range in UTF-16 units, as every range of the editor, of
    /// the tokens and of the statements is. On a Mac this is `replacingCharacters(in:with:)`.
    /// Foundation elsewhere (Linux, Windows) moves a range that begins or ends inside a character
    /// that is made of several (a letter and its combining mark, an emoji that is a sequence) to
    /// that character's edge: what comes out is another text, of another length, and a cursor
    /// placed by the count is past its end. There the units are put together here.
    func replacingUnits(in range: NSRange, with replacement: String) -> String {
        #if canImport(Darwin)
        return replacingCharacters(in: range, with: replacement)
        #else
        return Self.replacing(range, of: self as String, with: replacement)
        #endif
    }

    /// The same without Foundation's help. (Half of a pair that is left alone becomes U+FFFD, as it does on a Mac: the length stays.)
    static func replacing(_ range: NSRange, of text: String, with replacement: String) -> String {
        let units = Array(text.utf16)
        let lower = max(0, min(range.location, units.count)), upper = max(lower, min(range.location + range.length, units.count))
        return String(decoding: Array(units[..<lower]) + Array(replacement.utf16) + Array(units[upper...]), as: UTF16.self)
    }
}
