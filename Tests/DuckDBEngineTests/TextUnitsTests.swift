// A stretch of a text is replaced by its count in UTF-16 units, on every system the same.
import Foundation
import Testing
@testable import DuckDBEngine

@Suite struct AStretchOfATextIsReplacedByItsUnits {
    private func units(_ text: String) -> [UInt16] { Array(text.utf16) }
    /// What is expected: the units before, the new ones, the units after. (Half of a pair alone: U+FFFD.)
    private func expected(_ text: String, _ range: NSRange, _ replacement: String) -> [UInt16] {
        let all = units(text)
        return units(String(decoding: Array(all[..<range.location]) + units(replacement) + Array(all[(range.location + range.length)...]), as: UTF16.self))
    }

    @Test func insideALetterWithItsMarkAndInsideAnEmojiThatIsASequence() {
        // "e" and its accent are one character, the family is one of eleven units: a range may still begin or end inside.
        #expect(("ae\u{301}b" as NSString).replacingUnits(in: NSRange(location: 1, length: 1), with: "o") == "ao\u{301}b")
        #expect(("ae\u{301}b" as NSString).replacingUnits(in: NSRange(location: 2, length: 0), with: "\n") == "ae\n\u{301}b")
        let family = "x👩‍👩‍👧‍👦y"
        #expect(units((family as NSString).replacingUnits(in: NSRange(location: 3, length: 1), with: "\n")) == units("x👩\n👩‍👧‍👦y"))
        #expect(units((family as NSString).replacingUnits(in: NSRange(location: 6, length: 6), with: "")) == units("x👩‍👩y"))
        #expect(("a\r\nb" as NSString).replacingUnits(in: NSRange(location: 2, length: 0), with: "-") == "a\r-\nb")
    }

    @Test func atEveryPlaceOfTextsOfEveryKind() {
        let texts = ["", "plain", "a🦆b", "ae\u{301}b", "a\r\nb", "x👩‍👩‍👧‍👦", "/*a.b 👩‍👩‍👧‍👦/*SELECT-- 👩‍👩‍👧‍👦E'\\n'", "שלום\u{FEFF}\0ß\u{2028}"]
        for text in texts {
            let count = units(text).count
            for location in 0...count {
                for length in Set([0, 1, 2, count - location]) where location + length <= count {
                    let range = NSRange(location: location, length: length)
                    for replacement in ["", "\n", "    ", "🦆"] {
                        let want = expected(text, range, replacement)
                        // What the app uses, and the half of it that is the whole of it where Foundation is not a Mac's.
                        let got = units((text as NSString).replacingUnits(in: range, with: replacement))
                        let own = units(NSString.replacing(range, of: text, with: replacement))
                        #expect(got == want && own == want, "\(text.debugDescription) \(range) \(replacement.debugDescription): \(got.count) and \(own.count) units for \(want.count)")
                    }
                }
            }
        }
    }
}
