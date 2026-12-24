import Testing
@testable import TerminalKit

@Suite struct InputParserTests {
    private func events(_ text: String) -> [InputEvent] {
        var parser = InputParser()
        return parser.feed(Array(text.utf8)) + parser.flush()
    }

    @Test func plainTextIsOneKeyPerCharacter() {
        #expect(events("aé🦆") == [.key(KeyEvent(.character("a"))), .key(KeyEvent(.character("é"))), .key(KeyEvent(.character("🦆")))])
    }

    @Test func controlBytesAreKeys() {
        #expect(events("\r\t\u{7f}\u{01}\u{00}") == [
            .key(KeyEvent(.enter)), .key(KeyEvent(.tab)), .key(KeyEvent(.backspace)),
            .key(KeyEvent(.character("a"), .ctrl)), .key(KeyEvent(.character(" "), .ctrl)),
        ])
    }

    @Test func arrowsAndTheirModifiers() {
        #expect(events("\u{1b}[A\u{1b}[1;2D\u{1b}[1;5C\u{1b}OB") == [
            .key(KeyEvent(.up)), .key(KeyEvent(.left, .shift)), .key(KeyEvent(.right, .ctrl)), .key(KeyEvent(.down)),
        ])
    }

    @Test func aLoneEscapeIsTheKeyOnlyWhenNothingFollows() {
        var parser = InputParser()
        #expect(parser.feed([0x1b]).isEmpty)
        #expect(parser.hasPending)
        #expect(parser.flush() == [.key(KeyEvent(.escape))])
        #expect(events("\u{1b}f") == [.key(KeyEvent(.character("f"), .alt))])
        #expect(events("\u{1b}\r") == [.key(KeyEvent(.enter, .alt))])
    }

    @Test func aSequenceSplitOverTwoReadsIsOneKey() {
        var parser = InputParser()
        #expect(parser.feed(Array("\u{1b}[1;".utf8)).isEmpty)
        #expect(parser.feed(Array("5A".utf8)) == [.key(KeyEvent(.up, .ctrl))])
    }

    @Test func functionKeysAndTheTildeKeys() {
        #expect(events("\u{1b}OP\u{1b}[15~\u{1b}[21~\u{1b}[3~\u{1b}[5;5~\u{1b}[Z") == [
            .key(KeyEvent(.function(1))), .key(KeyEvent(.function(5))), .key(KeyEvent(.function(10))),
            .key(KeyEvent(.delete)), .key(KeyEvent(.pageUp, .ctrl)), .key(KeyEvent(.tab, .shift)),
        ])
    }

    @Test func theKittyProtocolTellsKeysApart() {
        #expect(events("\u{1b}[13;5u\u{1b}[105;5u\u{1b}[27u\u{1b}[97;2u") == [
            .key(KeyEvent(.enter, .ctrl)), .key(KeyEvent(.character("i"), .ctrl)), .key(KeyEvent(.escape)), .key(KeyEvent(.character("A"))),
        ])
        // A key going up is not a key.
        #expect(events("\u{1b}[97;1:3u").isEmpty)
    }

    @Test func theMouseInSGRCoordinates() {
        #expect(events("\u{1b}[<0;10;5M\u{1b}[<32;11;5M\u{1b}[<0;11;5m\u{1b}[<65;3;4M\u{1b}[<2;1;1M") == [
            .mouse(MouseEvent(.down(.left), at: Point(9, 4))), .mouse(MouseEvent(.drag(.left), at: Point(10, 4))),
            .mouse(MouseEvent(.up(.left), at: Point(10, 4))), .mouse(MouseEvent(.wheel(dx: 0, dy: 1), at: Point(2, 3))),
            .mouse(MouseEvent(.down(.right), at: Point(0, 0))),
        ])
    }

    @Test func pastedTextArrivesWholeAlsoOverSeveralReads() {
        var parser = InputParser()
        var got = parser.feed(Array("\u{1b}[200~SELECT 1;\r\nSEL".utf8))
        got += parser.feed(Array("ECT 2;\u{1b}[20".utf8))
        got += parser.feed(Array("1~x".utf8))
        #expect(got == [.paste("SELECT 1;\nSELECT 2;"), .key(KeyEvent(.character("x")))])
    }

    @Test func theBackgroundColourAnswer() {
        #expect(events("\u{1b}]11;rgb:ffff/ffff/ffff\u{1b}\\") == [.backgroundColor(r: 255, g: 255, b: 255)])
        #expect(events("\u{1b}]11;rgb:1a/1a/1a\u{07}") == [.backgroundColor(r: 26, g: 26, b: 26)])
    }

    @Test func aKeyAsTheBytesAProgramExpects() {
        #expect(KeyEvent(.up).legacyBytes() == Array("\u{1b}[A".utf8))
        #expect(KeyEvent(.up).legacyBytes(applicationCursor: true) == Array("\u{1b}OA".utf8))
        #expect(KeyEvent(.character("c"), .ctrl).legacyBytes() == [3])
        #expect(KeyEvent(.character("b"), .alt).legacyBytes() == [0x1b, 0x62])
        #expect(KeyEvent(.delete).legacyBytes() == Array("\u{1b}[3~".utf8))
        #expect(KeyEvent(.function(5)).legacyBytes() == Array("\u{1b}[15~".utf8))
    }
}
