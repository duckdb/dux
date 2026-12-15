import Testing
@testable import TerminalKit

@Suite struct ScreenTests {
    @Test func widthsOfCharacters() {
        #expect(TextWidth.of("abc") == 3)
        #expect(TextWidth.of("日本") == 4)
        #expect(TextWidth.of("🦆") == 2)
        #expect(TextWidth.of("e\u{301}") == 1)
        #expect(TextWidth.truncated("hello world", to: 6) == "hello…")
        #expect(TextWidth.padded("ab", to: 4) == "ab  ")
        #expect(TextWidth.padded("ab", to: 4, trailing: true) == "  ab")
        #expect(TextWidth.truncatedMiddle("/a/long/path/file.csv", to: 11) == "/a/lo…e.csv")
    }

    @Test func wrappingBreaksAtSpaces() {
        #expect(TextWidth.wrapped("one two three four", to: 9) == ["one two", "three", "four"])
        #expect(TextWidth.wrapped("a\n\nb", to: 5) == ["a", "", "b"])
        #expect(TextWidth.wrapped("abcdefgh", to: 3) == ["abc", "def", "gh"])
    }

    @Test func drawingStaysInsideTheClip() {
        let surface = Surface(width: 10, height: 2)
        let canvas = surface.canvas.clipped(to: Rect(x: 2, y: 0, width: 4, height: 1))
        canvas.put("abcdefgh", x: 0, y: 0)
        canvas.put("zzz", x: 0, y: 1)
        #expect(surface.text(row: 0) == "  cdef    ")
        #expect(surface.text(row: 1) == "          ")
    }

    @Test func aWideCharacterTakesTwoCells() {
        let surface = Surface(width: 6, height: 1)
        surface.canvas.put("a日b", x: 0, y: 0)
        #expect(surface[1, 0].width == 2)
        #expect(surface[2, 0].width == 0)
        #expect(surface[3, 0].character == "b")
        #expect(surface.text(row: 0) == "a日b  ")
    }

    @Test func onlyWhatChangedIsWritten() {
        let renderer = Renderer()
        let first = Surface(width: 8, height: 2)
        first.canvas.put("hello", x: 0, y: 0)
        let whole = String(decoding: renderer.render(first), as: UTF8.self)
        #expect(whole.contains("hello"))
        let second = Surface(width: 8, height: 2)
        second.canvas.put("hellp", x: 0, y: 0)
        let change = String(decoding: renderer.render(second), as: UTF8.self)
        #expect(change.contains("\u{1b}[1;5H"))
        #expect(change.contains("p"))
        #expect(!change.contains("hell"))
        // The same frame again: nothing.
        let third = Surface(width: 8, height: 2)
        third.canvas.put("hellp", x: 0, y: 0)
        #expect(renderer.render(third).isEmpty)
    }

    @Test func aColourWithoutTrueColourIsTheNearestOfThePalette() {
        #expect(Color.rgb(255, 0, 0).nearestIndexed == .indexed(196))
        #expect(Color.rgb(128, 128, 128).nearestIndexed == .indexed(244))
        let renderer = Renderer(colorDepth: .palette)
        let surface = Surface(width: 2, height: 1)
        surface.canvas.put("x", x: 0, y: 0, style: Style(fg: .rgb(255, 0, 0)))
        #expect(String(decoding: renderer.render(surface), as: UTF8.self).contains("38;5;196"))
    }

    @Test func theLastRegionDrawnAnswersTheMouse() {
        let surface = Surface(width: 10, height: 3)
        var clicked = ""
        surface.canvas.onClick(Rect(x: 0, y: 0, width: 10, height: 3)) { clicked = "below" }
        surface.canvas.onClick(Rect(x: 2, y: 1, width: 3, height: 1)) { clicked = "above" }
        let event = MouseEvent(.down(.left), at: Point(3, 1))
        for region in surface.hits.reversed() where region.rect.contains(event.position) {
            if region.handler(event) { break }
        }
        #expect(clicked == "above")
    }
}
