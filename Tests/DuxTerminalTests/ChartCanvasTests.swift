import Foundation
import Testing
import TerminalKit
import VegaLite
@testable import DuxTerminal

@MainActor
@Suite struct ChartCanvasTests {
    private let species = DataTable(columns: [DataTable.Column(name: "species", kind: .text), DataTable.Column(name: "mass", kind: .number)],
                                    cells: [["Adelie", "3700"], ["Chinstrap", "3733"], ["Gentoo", "5076"]])
    private let years = DataTable(columns: [DataTable.Column(name: "year", kind: .number), DataTable.Column(name: "count", kind: .number)],
                                  cells: (0..<12).map { [String(2000 + $0), String(10 + ($0 * 7) % 23)] })
    private let barSpec = #"{"mark": "bar", "encoding": {"x": {"field": "species", "type": "nominal"}, "y": {"field": "mass", "type": "quantitative"}}}"#
    private let lineSpec = #"{"width": 400, "height": 200, "mark": "line", "encoding": {"x": {"field": "year", "type": "quantitative"}, "y": {"field": "count", "type": "quantitative"}}}"#

    private func isBraille(_ character: Character) -> Bool {
        guard let value = character.unicodeScalars.first?.value else { return false }
        return value > 0x2800 && value <= 0x28ff
    }

    @Test func aSceneIsAsLargeAsItsCells() throws {
        let scene = try ChartCanvas.scene(spec: barSpec, table: species, columns: 80, rows: 20)
        #expect(abs(scene.width - 640) <= 8)
        #expect(abs(scene.height - 320) <= 16)
        // A size the spec names is not kept: the place sets it.
        let line = try ChartCanvas.scene(spec: lineSpec, table: years, columns: 60, rows: 16)
        #expect(abs(line.width - 480) <= 8)
        #expect(abs(line.height - 256) <= 16)
    }

    @Test func aBarChartHasItsLabelsAndItsBars() throws {
        let theme = Theme.dark
        let surface = Surface(width: 80, height: 20, style: theme.base)
        let rect = Rect(x: 0, y: 0, width: 80, height: 20)
        ChartCanvas.draw(try ChartCanvas.scene(spec: barSpec, table: species, columns: 80, rows: 20), on: surface.canvas, in: rect, theme: theme)
        let text = surface.text
        // The categories lie flat under the bars; the axes have their titles and their numbers.
        for word in ["Adelie", "Chinstrap", "Gentoo", "species", "5,000", "0"] { #expect(text.contains(word), "\(word) is missing in\n\(text)") }
        // The title of the y axis stands on its side: one letter under the other.
        let firstColumns = (0..<20).map { String(surface[0, $0].character) + String(surface[1, $0].character) }.joined()
        #expect(firstColumns.filter { "mass".contains($0) }.count >= 4)
        // Bars: cells in the first category colour (as the fill of a whole cell, or as the glyph of a part of one).
        let blue = Color(hex: 0x2eafff)
        let filled = surface.cells.filter { $0.style.bg == blue || ($0.style.fg == blue && "▘▝▀▖▌▞▛▗▚▐▜▄▙▟█".contains($0.character)) }
        #expect(filled.count > 40)
        // Three bars with room between them: in a row through the bars, the fill starts three times.
        let row = 12
        var starts = 0
        var inside = false
        for x in 0..<80 {
            let cell = surface[x, row]
            let isBar = cell.style.bg == blue || cell.style.fg == blue
            if isBar, !inside { starts += 1 }
            inside = isBar
        }
        #expect(starts == 3, "\(starts) bars in row \(row) of\n\(text)")
        // The tallest bar is the last one.
        let top = (0..<20).first { y in (0..<80).contains { surface[$0, y].style.bg == blue || surface[$0, y].style.fg == blue } }
        let topColumns = top.map { y in (0..<80).filter { surface[$0, y].style.bg == blue || surface[$0, y].style.fg == blue } } ?? []
        #expect((topColumns.first ?? 0) > 40)
    }

    @Test func aLineIsDrawnWithDots() throws {
        let theme = Theme.dark
        let surface = Surface(width: 60, height: 16, style: theme.base)
        ChartCanvas.draw(try ChartCanvas.scene(spec: lineSpec, table: years, columns: 60, rows: 16), on: surface.canvas, in: surface.bounds, theme: theme)
        let text = surface.text
        #expect(text.contains("year"), "no title of the x axis in\n\(text)")
        #expect(text.contains("2,000") || text.contains("2000") || text.contains("2,005"))
        let blue = Color(hex: 0x2eafff)
        let line = surface.cells.filter { isBraille($0.character) && $0.style.fg == blue }
        #expect(line.count >= 20)
        // The grid's lines are dots as well, in the theme's quiet colour.
        #expect(surface.cells.contains { isBraille($0.character) && $0.style.fg == theme.separator })
    }

    @Test func nothingIsWrittenOutsideTheRectangle() throws {
        let theme = Theme.light
        let marker = Style(fg: .rgb(1, 2, 3), bg: .rgb(4, 5, 6))
        let surface = Surface(width: 80, height: 24, style: marker)
        let rect = Rect(x: 7, y: 3, width: 50, height: 14)
        ChartCanvas.draw(try ChartCanvas.scene(spec: barSpec, table: species, columns: rect.width, rows: rect.height), on: surface.canvas, in: rect, theme: theme)
        for y in 0..<24 {
            for x in 0..<80 where !rect.contains(Point(x, y)) {
                #expect(surface[x, y] == Cell(" ", width: 1, style: marker))
            }
        }
        // Inside it is the theme's: on a light background the first category is the light palette's blue.
        let blue = Color(hex: 0x0996e1)
        #expect(surface.cells.contains { $0.style.bg == blue || $0.style.fg == blue })
        #expect(!surface.cells.contains { $0.style.bg == Color(hex: 0x2eafff) })
        #expect(surface.text.contains("Gentoo"))
    }

    @Test func aSceneOfAnotherSizeIsScaledToItsPlace() throws {
        let theme = Theme.dark
        let scene = try ChartCanvas.scene(spec: barSpec, table: species, columns: 100, rows: 24)
        let surface = Surface(width: 50, height: 12, style: theme.base)
        ChartCanvas.draw(scene, on: surface.canvas, in: surface.bounds, theme: theme)
        #expect(surface.cells.contains { $0.style.bg == Color(hex: 0x2eafff) })
        // Too small a place draws nothing, and does not trap.
        ChartCanvas.draw(scene, on: surface.canvas, in: Rect(x: 0, y: 0, width: 3, height: 1), theme: theme)
    }

    @Test func aSpecThatIsWrongSaysSo() {
        #expect(throws: (any Error).self) { try ChartCanvas.scene(spec: "{\"mark\": \"pie\"}", table: species, columns: 80, rows: 20) }
        #expect(throws: (any Error).self) { try ChartCanvas.scene(spec: "not json", table: species, columns: 80, rows: 20) }
    }

    @Test func theRowsOfAChartFollowItsWidth() {
        #expect(ChartCanvas.rows(forColumns: 20) == 10)
        #expect(ChartCanvas.rows(forColumns: 60) == 17)
        #expect(ChartCanvas.rows(forColumns: 200) == 24)
    }

    @Test func theEntriesOfALegendHaveARowEach() throws {
        let theme = Theme.dark
        var cells: [[String?]] = []
        for index in 0..<90 { cells.append([String(170 + (index * 37) % 60), String(2800 + (index * 91) % 3200), ["Adelie", "Chinstrap", "Gentoo"][index % 3]]) }
        let penguins = DataTable(columns: [.init(name: "flipper", kind: .number), .init(name: "mass", kind: .number), .init(name: "species", kind: .text)], cells: cells)
        let spec = #"{"mark": "point", "encoding": {"x": {"field": "flipper", "type": "quantitative", "scale": {"zero": false}}, "y": {"field": "mass", "type": "quantitative", "scale": {"zero": false}}, "color": {"field": "species", "type": "nominal"}}}"#
        let surface = Surface(width: 90, height: 24, style: theme.base)
        ChartCanvas.draw(try ChartCanvas.scene(spec: spec, table: penguins, columns: 90, rows: 24), on: surface.canvas, in: surface.bounds, theme: theme)
        // Each entry on a row of its own, under the legend's title: its symbol in its colour, its name beside it.
        let lines = (0..<24).map { surface.text(row: $0) }
        let rows = ["Adelie", "Chinstrap", "Gentoo"].map { name in lines.firstIndex { $0.contains("● " + name) } }
        #expect(rows.allSatisfy { $0 != nil }, "an entry is missing in\n\(surface.text)")
        if let first = rows[0], let second = rows[1], let third = rows[2] {
            #expect(second == first + 1 && third == second + 1)
            #expect(lines[first - 1].contains("species"))
            let colors = [0x2eafff, 0xff6900, 0x7d66ff].map { Color(hex: UInt32($0)) }
            for (row, color) in zip([first, second, third], colors) {
                #expect((0..<90).contains { surface[$0, row].character == "●" && surface[$0, row].style.fg == color })
            }
        }
        // The points themselves: dots in the three colours.
        for color in [0x2eafff, 0xff6900, 0x7d66ff].map({ Color(hex: UInt32($0)) }) {
            #expect(surface.cells.contains { isBraille($0.character) && $0.style.fg == color })
        }
    }
}
