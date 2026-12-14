// A chart in cells. The chart is the Mac app's: a Vega-Lite spec compiled to a scene of plain
// marks (VegaLite), which the Mac draws with Core Graphics (Sources/ChartViews/SceneRenderer.swift).
// Here the same scene is drawn with characters:
//
//   filled shapes (bars, areas, the cells of a heat map)   quarter blocks: four pixels a cell,
//                                                          two colours a cell
//   lines, points, grid lines, the axes' own lines         braille dots: eight a cell, one colour
//                                                          a cell, over whatever fill is under them
//   labels, titles, the entries of a legend                the characters themselves, at the
//                                                          cell nearest to where they stand
//
// The scene is laid out for the cells it is drawn into: a cell counts as 8 by 16 points, text
// is measured as so many cells (`CellMeasurer`), and the chart is as wide and as high as its
// place ("container"). The labels of a discrete x axis, which Vega-Lite sets upright, lie
// flat: letters cannot be turned. A scene made for one appearance is drawn in the other as
// well: the colours of the furniture and of the categories are told apart when it is drawn.
import Foundation
import TerminalKit
import VegaLite
import Workbench

public enum ChartCanvas {
    /// What a cell counts as, in the points a scene is laid out in.
    static let pointsPerColumn = 8.0
    static let pointsPerRow = 16.0

    /// Text is as wide as its cells.
    struct CellMeasurer: TextMeasurer {
        func width(of text: String, fontSize: Double, bold: Bool) -> Double {
            Double(TextWidth.of(text)) * ChartCanvas.pointsPerColumn
        }
    }

    // The colours of the furniture, as they are written into a scene: stand-ins that `draw`
    // gives the theme's colours (no chart has these three otherwise).
    static let textMarker = "#010203", axisMarker = "#010204", gridMarker = "#010205"

    static var options: ChartOptions {
        var options = ChartOptions()
        options.measurer = CellMeasurer()
        var theme = ChartTheme.duckdb(dark: true)
        theme.text = textMarker
        theme.axis = axisMarker
        theme.grid = gridMarker
        options.theme = theme
        options.maxRows = AskCharts.maxRows
        return options
    }

    /// The scene of `spec` over `table`, laid out for an area of `columns` x `rows` cells. Throws what AskCharts.scene throws.
    public static func scene(spec: String, table: DataTable, columns: Int, rows: Int) throws -> Scene {
        var options = self.options
        options.containerWidth = Double(max(24, columns)) * pointsPerColumn
        options.containerHeight = Double(max(6, rows)) * pointsPerRow
        // A spec that cannot be read as JSON is compiled as it is: for its own error.
        guard let fitted = fitted(spec) else { return try Chart.compile(json: spec, data: table, options: options) }
        do {
            return try Chart.compile(json: fitted, data: table, options: options)
        } catch {
            // What was changed in it must not be what is wrong with it.
            return try Chart.compile(json: spec, data: table, options: options)
        }
    }

    /// The spec as wide and as high as its place, with the labels of its x axis lying flat.
    static func fitted(_ spec: String) -> String? {
        guard let value = try? JSONValue(parsing: spec), var members = value.members else { return nil }
        members.removeAll { $0.key == "width" || $0.key == "height" || $0.key == "$schema" }
        members.insert((key: "width", value: .string("container")), at: 0)
        members.insert((key: "height", value: .string("container")), at: 1)
        func flat(_ encoding: JSONValue) -> JSONValue {
            guard var channels = encoding.members, let index = channels.firstIndex(where: { $0.key == "x" }), var x = channels[index].value.members else { return encoding }
            if let axis = x.firstIndex(where: { $0.key == "axis" }) {
                guard var properties = x[axis].value.members, !properties.contains(where: { $0.key == "labelAngle" }) else { return encoding }
                properties.append((key: "labelAngle", value: .number(0)))
                x[axis].value = .object(properties)
            } else {
                x.append((key: "axis", value: .object([(key: "labelAngle", value: .number(0))])))
            }
            channels[index].value = .object(x)
            return .object(channels)
        }
        for index in members.indices {
            if members[index].key == "encoding" { members[index].value = flat(members[index].value) }
            if members[index].key == "layer", let layers = members[index].value.array {
                members[index].value = .array(layers.map { layer in
                    guard var inner = layer.members, let at = inner.firstIndex(where: { $0.key == "encoding" }) else { return layer }
                    inner[at].value = flat(inner[at].value)
                    return .object(inner)
                })
            }
        }
        return JSONValue.object(members).text()
    }

    /// How many rows a chart should take at `columns` wide (the Mac app's aspect, in cells: roughly columns * 0.28, between 10 and 24).
    public static func rows(forColumns columns: Int) -> Int {
        max(10, min(24, Int((Double(columns) * 0.28).rounded())))
    }

    /// Draws `scene` into `rect` of the canvas (scaled to fit), on `theme`'s background.
    @MainActor
    public static func draw(_ scene: Scene, on canvas: Canvas, in rect: Rect, theme: Theme) {
        canvas.fill(rect, Style(fg: theme.text, bg: theme.background))
        guard rect.width >= 4, rect.height >= 2, scene.width > 0, scene.height > 0 else { return }
        let raster = Raster(scene: scene, columns: rect.width, rows: rect.height, theme: theme)
        raster.draw(scene)
        raster.write(to: canvas.clipped(to: rect), at: rect.origin, theme: theme)
    }
}

// MARK: - the scene as pixels, dots and characters

private typealias RGB = Int32
private let noColor: RGB = -1

private func pack(_ r: Double, _ g: Double, _ b: Double) -> RGB {
    func unit(_ v: Double) -> Int32 { Int32(max(0, min(255, v.isNaN ? 0 : v.rounded()))) }
    return unit(r) << 16 | unit(g) << 8 | unit(b)
}

private func components(_ color: RGB) -> (Double, Double, Double) {
    (Double((color >> 16) & 0xff), Double((color >> 8) & 0xff), Double(color & 0xff))
}

private func terminalColor(_ color: RGB) -> Color {
    .rgb(UInt8((color >> 16) & 0xff), UInt8((color >> 8) & 0xff), UInt8(color & 0xff))
}

private final class Raster {
    struct Placed {
        var text: String
        var column: Int
        var row: Int
        var vertical: Bool
        var color: RGB
        var bold: Bool
        var priority: Int
        var order: Int
        /// One character that is a picture (the symbol of a legend's entry): words may stand right beside it.
        var isGlyph = false
    }

    /// Where a mark is drawn: the corner of its group, what it is cut to, and, inside a
    /// legend, the row its entry was given (entries stand closer than rows are high).
    struct Place {
        var x = 0.0
        var y = 0.0
        var clip: Bounds?
        var row: Int?
        /// The column of the entry's symbol; its name begins two cells on.
        var symbolColumn: Int?
    }

    /// The edges of the rectangles of one mark, by the pixel they fall on: two bars with
    /// room between them keep a pixel of it, however little it is.
    struct Edges {
        var rightEnds: [Int: Double] = [:]
        var leftStarts: [Int: Double] = [:]
        var bottomEnds: [Int: Double] = [:]
        var topStarts: [Int: Double] = [:]
    }

    let columns: Int, rows: Int
    /// Points to pixels (two a cell each way) and to dots (two across, four down).
    let pixelsX: Double, pixelsY: Double, dotsX: Double, dotsY: Double
    let cellWidth: Double, cellHeight: Double
    var pixels: [RGB]
    var dots: [UInt8]
    var dotColors: [RGB]
    var dotIsStrong: [Bool]
    var texts: [Placed] = []
    let background: RGB
    let theme: Theme
    let geometry = SceneGeometry(measurer: ChartCanvas.CellMeasurer())
    /// The plot's own box, in points: the axes' lines are kept inside it.
    var plot = Bounds()
    private var colors: [String: (RGB, Double)?] = [:]

    init(scene: Scene, columns: Int, rows: Int, theme: Theme) {
        self.columns = columns
        self.rows = rows
        self.theme = theme
        cellWidth = scene.width / Double(columns)
        cellHeight = scene.height / Double(rows)
        pixelsX = Double(columns * 2) / scene.width
        pixelsY = Double(rows * 2) / scene.height
        dotsX = Double(columns * 2) / scene.width
        dotsY = Double(rows * 4) / scene.height
        pixels = Array(repeating: noColor, count: columns * 2 * rows * 2)
        dots = Array(repeating: 0, count: columns * rows)
        dotColors = Array(repeating: noColor, count: columns * rows)
        dotIsStrong = Array(repeating: false, count: columns * rows)
        background = Raster.rgb(of: theme.background) ?? 0
    }

    static func rgb(of color: Color) -> RGB? {
        guard let c = color.components else { return nil }
        return RGB(c.r) << 16 | RGB(c.g) << 8 | RGB(c.b)
    }

    // MARK: colours

    /// A colour of the scene and how much of it there is; `nil` for none at all.
    func resolved(_ text: String) -> (RGB, Double)? {
        if let known = colors[text] { return known }
        var result: (RGB, Double)?
        switch text.lowercased() {
        case ChartCanvas.textMarker: result = Raster.rgb(of: theme.text).map { ($0, 1) }
        case ChartCanvas.axisMarker: result = Raster.rgb(of: theme.tertiary).map { ($0, 1) }
        case ChartCanvas.gridMarker: result = Raster.rgb(of: theme.separator).map { ($0, 1) }
        default:
            var css = text
            // A scene is made with the colours for a dark background: on a light one each
            // category has its light counterpart.
            if !theme.isDark, let index = ChartTheme.duckdbDarkCategories.firstIndex(of: text.lowercased()) { css = ChartTheme.duckdbLightCategories[index] }
            if let parsed = ChartColor(css) {
                let alpha = parsed.opacity.isNaN ? 1 : max(0, min(1, parsed.opacity))
                if alpha > 0 { result = (pack(parsed.r, parsed.g, parsed.b), alpha) }
            }
        }
        colors[text] = .some(result)
        return result
    }

    func blend(_ color: RGB, over under: RGB, _ alpha: Double) -> RGB {
        guard alpha < 0.999 else { return color }
        let a = components(color), b = components(under == noColor ? background : under)
        return pack(b.0 + (a.0 - b.0) * alpha, b.1 + (a.1 - b.1) * alpha, b.2 + (a.2 - b.2) * alpha)
    }

    /// What fills an item at a place of its box (fractions of the box): its colour, or its gradient there.
    func fill(of paint: Paint?, opacity: Double) -> ((Double, Double) -> (RGB, Double)?)? {
        guard opacity > 0, let paint else { return nil }
        switch paint {
        case .color(let text):
            guard let (color, alpha) = resolved(text) else { return nil }
            let value = (color, alpha * opacity)
            return { _, _ in value }
        case .gradient(let gradient):
            let stops = gradient.stops.compactMap { stop in resolved(stop.color).map { (stop.offset, $0.0, $0.1) } }.sorted { $0.0 < $1.0 }
            guard !stops.isEmpty else { return nil }
            let vx = gradient.x2 - gradient.x1, vy = gradient.y2 - gradient.y1
            let length = vx * vx + vy * vy
            return { fx, fy in
                let t = length > 0 ? ((fx - gradient.x1) * vx + (fy - gradient.y1) * vy) / length : 0
                guard let first = stops.first, let last = stops.last else { return nil }
                if t <= first.0 { return (first.1, first.2 * opacity) }
                if t >= last.0 { return (last.1, last.2 * opacity) }
                for index in 1..<stops.count where t <= stops[index].0 {
                    let a = stops[index - 1], b = stops[index]
                    let part = b.0 > a.0 ? (t - a.0) / (b.0 - a.0) : 0
                    let ca = components(a.1), cb = components(b.1)
                    return (pack(ca.0 + (cb.0 - ca.0) * part, ca.1 + (cb.1 - ca.1) * part, ca.2 + (cb.2 - ca.2) * part), (a.2 + (b.2 - a.2) * part) * opacity)
                }
                return (last.1, last.2 * opacity)
            }
        }
    }

    // MARK: pixels

    private static let quadrantDots: [[UInt8]] = [[0x01 | 0x02, 0x08 | 0x10], [0x04 | 0x40, 0x20 | 0x80]]

    func paint(_ px: Int, _ py: Int, _ color: RGB, _ alpha: Double, clip: Bounds?) {
        guard px >= 0, py >= 0, px < columns * 2, py < rows * 2 else { return }
        if let clip {
            let x = (Double(px) + 0.5) / pixelsX, y = (Double(py) + 0.5) / pixelsY
            guard clip.contains(x, y) else { return }
        }
        let index = py * columns * 2 + px
        pixels[index] = blend(color, over: pixels[index], alpha)
        // What is painted covers the dots that were there.
        let cell = (py / 2) * columns + px / 2
        if dots[cell] != 0 {
            dots[cell] &= ~Raster.quadrantDots[py % 2][px % 2]
            if dots[cell] == 0 { dotIsStrong[cell] = false }
        }
    }

    func fillRect(x0: Double, y0: Double, x1: Double, y1: Double, paint fill: (Double, Double) -> (RGB, Double)?, clip: Bounds?, edges: inout Edges) {
        let left = min(x0, x1), right = max(x0, x1), top = min(y0, y1), bottom = max(y0, y1)
        var px0 = Int((left * pixelsX).rounded()), px1 = Int((right * pixelsX).rounded())
        var py0 = Int((top * pixelsY).rounded()), py1 = Int((bottom * pixelsY).rounded())
        // Nothing is too small to be seen.
        if px1 <= px0 { px0 = Int((left * pixelsX).rounded(.down)); px1 = px0 + 1 }
        if py1 <= py0 {
            // (A bar that is no height at all is not there; one of some height is.)
            guard bottom - top > 0 || right - left == 0 else { return }
            py0 = Int((top * pixelsY).rounded(.down)); py1 = py0 + 1
        }
        // Room between two bars is kept.
        if px1 - px0 >= 2 {
            if let end = edges.rightEnds[px0], left - end > 0.5 { px0 += 1 }
            if px1 - px0 >= 2, let start = edges.leftStarts[px1], start - right > 0.5 { px1 -= 1 }
        }
        if py1 - py0 >= 2 {
            if let end = edges.bottomEnds[py0], top - end > 0.5 { py0 += 1 }
            if py1 - py0 >= 2, let start = edges.topStarts[py1], start - bottom > 0.5 { py1 -= 1 }
        }
        edges.rightEnds[px1] = max(edges.rightEnds[px1] ?? -.infinity, right)
        edges.leftStarts[px0] = min(edges.leftStarts[px0] ?? .infinity, left)
        edges.bottomEnds[py1] = max(edges.bottomEnds[py1] ?? -.infinity, bottom)
        edges.topStarts[py0] = min(edges.topStarts[py0] ?? .infinity, top)
        let width = Double(max(1, px1 - px0)), height = Double(max(1, py1 - py0))
        for py in max(0, py0)..<max(max(0, py0), min(rows * 2, py1)) {
            for px in max(0, px0)..<max(max(0, px0), min(columns * 2, px1)) {
                guard let (color, alpha) = fill((Double(px - px0) + 0.5) / width, (Double(py - py0) + 0.5) / height) else { continue }
                paint(px, py, color, alpha, clip: clip)
            }
        }
    }

    /// Fills what the outlines enclose (every second crossing ends a stretch), by the middles of the pixels.
    func fillPolygons(_ polygons: [[(Double, Double)]], paint fill: (Double, Double) -> (RGB, Double)?, clip: Bounds?) {
        var box = Bounds()
        for polygon in polygons { for point in polygon { box.add(point.0, point.1) } }
        guard !box.isEmpty else { return }
        let width = max(box.width, 1e-9), height = max(box.height, 1e-9)
        let first = max(0, Int((box.y1 * pixelsY).rounded(.down))), last = min(rows * 2 - 1, Int((box.y2 * pixelsY).rounded(.up)))
        guard first <= last else { return }
        for py in first...last {
            let y = (Double(py) + 0.5) / pixelsY
            var crossings: [Double] = []
            for polygon in polygons where polygon.count >= 3 {
                var previous = polygon[polygon.count - 1]
                for point in polygon {
                    if (previous.1 <= y) != (point.1 <= y) {
                        crossings.append(previous.0 + (y - previous.1) / (point.1 - previous.1) * (point.0 - previous.0))
                    }
                    previous = point
                }
            }
            crossings.sort()
            var index = 0
            while index + 1 < crossings.count {
                let from = Int((crossings[index] * pixelsX - 0.5).rounded(.up)), to = Int((crossings[index + 1] * pixelsX - 0.5).rounded(.down))
                if from <= to {
                    for px in max(0, from)...max(max(0, from), min(columns * 2 - 1, to)) where px <= to {
                        let x = (Double(px) + 0.5) / pixelsX
                        guard let (color, alpha) = fill((x - box.x1) / width, (y - box.y1) / height) else { continue }
                        paint(px, py, color, alpha, clip: clip)
                    }
                }
                index += 2
            }
        }
    }

    // MARK: dots

    private static let dotBits: [[UInt8]] = [[0x01, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]]

    /// `strong`: a mark of the data (a line, a point). The lines of the furniture give way to it.
    func dot(_ dx: Int, _ dy: Int, _ color: RGB, strong: Bool, clip: Bounds?) {
        guard dx >= 0, dy >= 0, dx < columns * 2, dy < rows * 4 else { return }
        if let clip {
            let x = (Double(dx) + 0.5) / dotsX, y = (Double(dy) + 0.5) / dotsY
            guard clip.contains(x, y) else { return }
        }
        let cell = (dy / 4) * columns + dx / 2
        if dots[cell] != 0, dotIsStrong[cell] != strong {
            if !strong { return }
            dots[cell] = 0
        }
        dots[cell] |= Raster.dotBits[dy % 4][dx % 2]
        dotColors[cell] = color
        dotIsStrong[cell] = strong
    }

    func line(from a: (Double, Double), to b: (Double, Double), _ color: RGB, strong: Bool, clip: Bounds?, within box: Bounds? = nil) {
        var x0 = Int((a.0 * dotsX).rounded(.down)), y0 = Int((a.1 * dotsY).rounded(.down))
        var x1 = Int((b.0 * dotsX).rounded(.down)), y1 = Int((b.1 * dotsY).rounded(.down))
        if let box, !box.isEmpty {
            // Kept inside the box: an axis' line on the plot's edge is drawn on the plot's last dots.
            let left = Int((box.x1 * dotsX).rounded(.down)), right = max(left, Int((box.x2 * dotsX).rounded(.up)) - 1)
            let top = Int((box.y1 * dotsY).rounded(.down)), bottom = max(top, Int((box.y2 * dotsY).rounded(.up)) - 1)
            x0 = max(left, min(right, x0)); x1 = max(left, min(right, x1))
            y0 = max(top, min(bottom, y0)); y1 = max(top, min(bottom, y1))
        }
        // (A line that is far outside is not walked dot by dot.)
        let limitX = columns * 2 + 2, limitY = rows * 4 + 2
        guard max(x0, x1) >= -2, min(x0, x1) <= limitX, max(y0, y1) >= -2, min(y0, y1) <= limitY, abs(x1 - x0) < 100_000, abs(y1 - y0) < 100_000 else { return }
        let stepX = x0 < x1 ? 1 : -1, stepY = y0 < y1 ? 1 : -1
        let deltaX = abs(x1 - x0), deltaY = -abs(y1 - y0)
        var error = deltaX + deltaY
        var x = x0, y = y0
        while true {
            dot(x, y, color, strong: strong, clip: clip)
            if x == x1, y == y1 { break }
            let twice = 2 * error
            if twice >= deltaY { error += deltaY; x += stepX }
            if twice <= deltaX { error += deltaX; y += stepY }
        }
    }

    func stroke(_ paths: [(points: [(Double, Double)], closed: Bool)], _ color: RGB, strong: Bool, clip: Bounds?) {
        for path in paths {
            guard var previous = path.points.first else { continue }
            if path.points.count == 1 { line(from: previous, to: previous, color, strong: strong, clip: clip) }
            for point in path.points.dropFirst() {
                line(from: previous, to: point, color, strong: strong, clip: clip)
                previous = point
            }
            if path.closed, let first = path.points.first, path.points.count > 2 { line(from: previous, to: first, color, strong: strong, clip: clip) }
        }
    }

    /// A path as runs of points, curves in short straight pieces.
    func flatten(_ commands: [PathCommand], at place: Place) -> [(points: [(Double, Double)], closed: Bool)] {
        var paths: [(points: [(Double, Double)], closed: Bool)] = []
        var current: [(Double, Double)] = []
        func end(closed: Bool) {
            if !current.isEmpty { paths.append((current, closed)) }
            current = []
        }
        for command in commands {
            switch command {
            case .move(let x, let y):
                end(closed: false)
                current = [(x + place.x, y + place.y)]
            case .line(let x, let y):
                current.append((x + place.x, y + place.y))
            case .curve(let a, let b, let c, let d, let x, let y):
                guard let from = current.last else { current = [(x + place.x, y + place.y)]; continue }
                let p1 = (a + place.x, b + place.y), p2 = (c + place.x, d + place.y), p3 = (x + place.x, y + place.y)
                for step in 1...12 {
                    let t = Double(step) / 12, u = 1 - t
                    current.append((u * u * u * from.0 + 3 * u * u * t * p1.0 + 3 * u * t * t * p2.0 + t * t * t * p3.0,
                                    u * u * u * from.1 + 3 * u * u * t * p1.1 + 3 * u * t * t * p2.1 + t * t * t * p3.1))
                }
            case .circle(let cx, let cy, let r):
                end(closed: false)
                current = (0..<24).map { index in
                    let angle = Double(index) / 24 * 2 * Double.pi
                    return (cx + place.x + r * cos(angle), cy + place.y + r * sin(angle))
                }
                end(closed: true)
            case .close:
                end(closed: true)
            }
        }
        end(closed: false)
        return paths
    }

    // MARK: the marks

    func draw(_ scene: Scene) {
        let size = scene.plotSize
        plot = Bounds(scene.originX, scene.originY, scene.originX + size.width, scene.originY + size.height)
        draw(scene.root, at: Place(x: scene.originX, y: scene.originY))
    }

    private func opacity(_ item: SceneItem, fill: Bool) -> Double {
        let value = (item.opacity ?? 1) * ((fill ? item.fillOpacity : item.strokeOpacity) ?? 1)
        return value.isNaN ? 1 : max(0, min(1, value))
    }

    private func strokeColor(_ item: SceneItem) -> RGB? {
        let amount = opacity(item, fill: false)
        guard amount > 0, (item.strokeWidth ?? 1) > 0, let text = item.stroke?.colorText, let (color, alpha) = resolved(text) else { return nil }
        return blend(color, over: background, alpha * amount)
    }

    private func draw(_ mark: SceneMark, at place: Place) {
        switch mark.type {
        case .group:
            // The entries of a legend, one under the other: a row each, from the first one's.
            var firstRow: Int?
            if mark.role == "scope", place.row == nil, let first = mark.items.first {
                firstRow = Int(((place.y + first.y + (first.height ?? 10) / 2) / cellHeight).rounded(.down))
            }
            for (number, item) in mark.items.enumerated() {
                var inner = place
                inner.x += item.x
                inner.y += item.y
                if let firstRow {
                    inner.row = firstRow + number
                    if let symbol = item.marks.first(where: { $0.role == "legend-symbol" })?.items.first {
                        inner.symbolColumn = Int(((inner.x + symbol.x) / cellWidth).rounded(.down))
                    }
                }
                let box = Bounds(inner.x, inner.y, inner.x + (item.width ?? 0), inner.y + (item.height ?? 0))
                if item.width != nil, item.height != nil, let paint = fill(of: item.fill, opacity: opacity(item, fill: true)) {
                    var edges = Edges()
                    fillRect(x0: box.x1, y0: box.y1, x1: box.x2, y1: box.y2, paint: paint, clip: place.clip, edges: &edges)
                }
                if item.clip ?? mark.clip {
                    if let outer = inner.clip {
                        inner.clip = Bounds(max(outer.x1, box.x1), max(outer.y1, box.y1), max(max(outer.x1, box.x1), min(outer.x2, box.x2)), max(max(outer.y1, box.y1), min(outer.y2, box.y2)))
                    } else {
                        inner.clip = box
                    }
                }
                // Lower zindex first; marks of the same zindex in the order they come.
                let ordered = item.marks.enumerated().sorted { ($0.element.zindex, $0.offset) < ($1.element.zindex, $1.offset) }
                for (_, child) in ordered { draw(child, at: inner) }
            }
        case .rect:
            var edges = Edges()
            for item in mark.items {
                let x0 = place.x + item.x, y0 = place.y + item.y
                let x1 = x0 + (item.width ?? 0), y1 = y0 + (item.height ?? 0)
                if let paint = fill(of: item.fill, opacity: opacity(item, fill: true)) {
                    fillRect(x0: x0, y0: y0, x1: x1, y1: y1, paint: paint, clip: place.clip, edges: &edges)
                } else if let color = strokeColor(item) {
                    // Only an outline.
                    stroke([(points: [(x0, y0), (x1, y0), (x1, y1), (x0, y1)], closed: true)], color, strong: mark.role == "mark", clip: place.clip)
                }
            }
        case .rule:
            // The small ticks of an axis are less than a cell: the labels say where they are.
            guard mark.role != "axis-tick" else { return }
            let isFurniture = mark.role == "axis-grid" || mark.role == "axis-domain"
            for item in mark.items {
                guard let color = strokeColor(item) else { continue }
                let from = (place.x + item.x, place.y + item.y), to = (place.x + (item.x2 ?? item.x), place.y + (item.y2 ?? item.y))
                line(from: from, to: to, color, strong: !isFurniture, clip: place.clip, within: isFurniture ? plot : nil)
            }
        case .symbol:
            for item in mark.items { symbol(item, role: mark.role, at: place) }
        case .line:
            guard let first = mark.items.first, let color = strokeColor(first) else { return }
            let interpolation = Interpolation(rawValue: first.interpolate ?? "linear") ?? .linear
            stroke(flatten(PathShape.line(mark.items, interpolate: interpolation), at: place), color, strong: true, clip: place.clip)
        case .area:
            guard let first = mark.items.first else { return }
            let interpolation = Interpolation(rawValue: first.interpolate ?? "linear") ?? .linear
            let paths = flatten(PathShape.area(mark.items, interpolate: interpolation, horizontal: first.orient == "horizontal"), at: place)
            if let paint = fill(of: first.fill, opacity: opacity(first, fill: true)) {
                fillPolygons(paths.map(\.points), paint: paint, clip: place.clip)
            }
            if let color = strokeColor(first) { stroke(paths, color, strong: true, clip: place.clip) }
        case .text:
            for item in mark.items { text(item, role: mark.role, at: place) }
        }
    }

    private func symbol(_ item: SceneItem, role: String, at place: Place) {
        let x = place.x + item.x, y = place.y + item.y
        // Its colour: what it is filled with, or the line around it. In full: a dot is there or
        // it is not, and a point that is half see-through on the Mac is still a point here.
        var found: RGB?
        if opacity(item, fill: true) > 0, let text = item.fill?.colorText, let (fill, _) = resolved(text) { found = fill }
        if found == nil, opacity(item, fill: false) > 0, let text = item.stroke?.colorText, let (line, _) = resolved(text) { found = line }
        guard let color = found else { return }
        if role == "legend-symbol" {
            // In a legend: one character in the entry's colour.
            let glyph: String
            switch item.shape ?? "circle" {
            case "square": glyph = "■"
            case "stroke": glyph = "━"
            case "diamond": glyph = "◆"
            case "triangle", "triangle-up": glyph = "▲"
            case "triangle-down": glyph = "▼"
            case "cross": glyph = "✚"
            default: glyph = "●"
            }
            texts.append(Placed(text: glyph, column: place.symbolColumn ?? Int((x / cellWidth).rounded(.down)), row: place.row ?? Int((y / cellHeight).rounded(.down)),
                                vertical: false, color: color, bold: false, priority: 1, order: texts.count, isGlyph: true))
            return
        }
        // The dots within the symbol's reach; the nearest one at least.
        // (A point of the usual size is two or three dots across: one dot alone is lost among the grid's.)
        let half = (item.size ?? 64).squareRoot() / 2
        let radius = max(4.0, half.isNaN ? 4 : half)
        let left = Int(((x - radius) * dotsX).rounded(.down)), right = Int(((x + radius) * dotsX).rounded(.up))
        let top = Int(((y - radius) * dotsY).rounded(.down)), bottom = Int(((y + radius) * dotsY).rounded(.up))
        guard right - left < 4000, bottom - top < 4000, left <= right, top <= bottom else { return }
        var any = false
        for dy in top...bottom {
            for dx in left...right {
                let cx = (Double(dx) + 0.5) / dotsX - x, cy = (Double(dy) + 0.5) / dotsY - y
                if cx * cx + cy * cy <= radius * radius {
                    dot(dx, dy, color, strong: true, clip: place.clip)
                    any = true
                }
            }
        }
        if !any { dot(Int((x * dotsX).rounded(.down)), Int((y * dotsY).rounded(.down)), color, strong: true, clip: place.clip) }
    }

    private func text(_ item: SceneItem, role: String, at place: Place) {
        let amount = opacity(item, fill: true)
        guard amount > 0, (item.fontSize ?? 11) > 0 else { return }
        let value = geometry.textValue(item)
        guard !value.isEmpty, let (base, alpha) = resolved(item.fill?.colorText ?? ChartCanvas.textMarker) else { return }
        let color = blend(base, over: background, alpha * amount)
        let priority: Int
        switch role {
        case "title-text", "axis-title", "legend-title": priority = 0
        case "legend-label": priority = 1
        case "axis-label": priority = 2
        default: priority = 3
        }
        let width = TextWidth.of(value)
        let bounds = geometry.textBounds(item).translated(place.x, place.y)
        let angle = (((item.angle ?? 0).truncatingRemainder(dividingBy: 180)) + 180).truncatingRemainder(dividingBy: 180)
        if angle > 45, angle < 135 {
            // Turned on its side: one letter under the other, around where it stands.
            let column = Int((((bounds.x1 + bounds.x2) / 2) / cellWidth).rounded(.down))
            let middle = ((bounds.y1 + bounds.y2) / 2) / cellHeight
            texts.append(Placed(text: value, column: column, row: Int((middle - Double(value.count) / 2).rounded()), vertical: true,
                                color: color, bold: item.fontWeight == "bold", priority: priority, order: texts.count))
            return
        }
        // Flat (also what the scene has at a slant): by where it begins, for its alignment.
        var left = place.x + item.x + (item.dx ?? 0)
        if item.align == "center" { left -= Double(width) * cellWidth / 2 } else if item.align == "right" { left -= Double(width) * cellWidth }
        let row = place.row ?? Int((((bounds.y1 + bounds.y2) / 2) / cellHeight).rounded(.down))
        let column = role == "legend-label" ? place.symbolColumn.map { $0 + 2 } : nil
        texts.append(Placed(text: value, column: column ?? Int((left / cellWidth).rounded()), row: row, vertical: false,
                            color: color, bold: item.fontWeight == "bold", priority: priority, order: texts.count))
    }

    // MARK: into the cells

    private static let quadrants: [Character] = [" ", "▘", "▝", "▀", "▖", "▌", "▞", "▛", "▗", "▚", "▐", "▜", "▄", "▙", "▟", "█"]

    private func distance(_ a: RGB, _ b: RGB) -> Double {
        let x = components(a == noColor ? background : a), y = components(b == noColor ? background : b)
        return (x.0 - y.0) * (x.0 - y.0) + (x.1 - y.1) * (x.1 - y.1) + (x.2 - y.2) * (x.2 - y.2)
    }

    @MainActor
    func write(to canvas: Canvas, at origin: Point, theme: Theme) {
        let ground = terminalColor(background)
        var cellBackground = [RGB](repeating: noColor, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let cell = row * columns + column
                let base = row * 2 * columns * 2 + column * 2
                let four = [pixels[base], pixels[base + 1], pixels[base + columns * 2], pixels[base + columns * 2 + 1]]
                // The colours of the cell's four pixels, the most frequent first.
                var counted: [(color: RGB, count: Int)] = []
                for pixel in four {
                    if let at = counted.firstIndex(where: { $0.color == pixel }) { counted[at].count += 1 } else { counted.append((pixel, 1)) }
                }
                counted.sort { $0.count > $1.count }
                let x = origin.x + column, y = origin.y + row
                if dots[cell] != 0 {
                    // Dots, over the fill when the cell has one colour (or mostly one, under a mark of the data).
                    var under = noColor
                    if counted.count == 1 { under = counted[0].color } else if dotIsStrong[cell] {
                        under = counted[0].count >= 2 ? counted[0].color : noColor
                    } else {
                        under = -2      // furniture over a cell of two colours: the fill stays
                    }
                    if under != -2 {
                        cellBackground[cell] = under
                        var color = dotColors[cell]
                        // (A line in the colour of what it crosses would not be seen.)
                        if under != noColor, distance(color, under) < 900 { color = Raster.rgb(of: theme.text) ?? color }
                        let glyph = Character(UnicodeScalar(0x2800 + UInt32(dots[cell]))!)
                        canvas.put(String(glyph), x: x, y: y, style: Style(fg: terminalColor(color), bg: under == noColor ? ground : terminalColor(under)))
                        continue
                    }
                }
                if counted.count == 1 {
                    guard counted[0].color != noColor else { continue }
                    cellBackground[cell] = counted[0].color
                    canvas.put(" ", x: x, y: y, style: Style(fg: ground, bg: terminalColor(counted[0].color)))
                    continue
                }
                // Two colours a cell: the pixels of the first are the glyph, the rest its background.
                var front = counted[0].color, back = counted[1].color
                if front == noColor { swap(&front, &back) }
                var mask = 0
                for (index, pixel) in four.enumerated() {
                    let isFront = pixel == front || (pixel != back && distance(pixel, front) <= distance(pixel, back))
                    if isFront { mask |= 1 << index }
                }
                canvas.put(String(Raster.quadrants[mask]), x: x, y: y, style: Style(fg: terminalColor(front), bg: back == noColor ? ground : terminalColor(back)))
            }
        }
        // The words: titles first, then the labels, each only where no other is (with a cell between them).
        var taken = [UInt8](repeating: 0, count: columns * rows)       // 1: a word's cell, 2: a symbol's
        for placed in texts.sorted(by: { ($0.priority, $0.order) < ($1.priority, $1.order) }) {
            var characters = Array(placed.text)
            if placed.vertical {
                guard placed.column >= 0, placed.column < columns else { continue }
                var row = placed.row
                if characters.count > rows { characters = Array(characters.prefix(max(1, rows - 1))) + ["…"] }
                row = max(0, min(rows - characters.count, row))
                guard !(row..<(row + characters.count)).contains(where: { taken[$0 * columns + placed.column] != 0 }) else { continue }
                for (offset, character) in characters.enumerated() {
                    let cell = (row + offset) * columns + placed.column
                    taken[cell] = 1
                    put(character, cell, placed, cellBackground[cell], ground, canvas, origin)
                }
                continue
            }
            guard placed.row >= 0, placed.row < rows else { continue }
            var width = TextWidth.of(placed.text)
            if width > columns {
                characters = Array(TextWidth.truncated(placed.text, to: columns))
                width = TextWidth.of(String(characters))
            }
            // Pushed back inside when it would stick out.
            let column = max(0, min(columns - width, placed.column))
            let from = max(0, column - 1), to = min(columns, column + width + 1)
            let rowStart = placed.row * columns
            guard !(column..<(column + width)).contains(where: { taken[rowStart + $0] != 0 }),
                  placed.isGlyph || !(from..<to).contains(where: { taken[rowStart + $0] == 1 }) else { continue }
            var at = column
            for character in characters {
                let cell = placed.row * columns + at
                let characterWidth = max(1, TextWidth.of(character))
                for covered in at..<min(columns, at + characterWidth) { taken[rowStart + covered] = placed.isGlyph ? 2 : 1 }
                put(character, cell, placed, cellBackground[cell], ground, canvas, origin)
                at += characterWidth
                if at >= columns { break }
            }
        }
    }

    @MainActor
    private func put(_ character: Character, _ cell: Int, _ placed: Placed, _ under: RGB, _ ground: Color, _ canvas: Canvas, _ origin: Point) {
        var color = placed.color
        // On a filled cell the word keeps the fill behind it, in a colour that shows on it.
        if under != noColor, distance(color, under) < 6000 {
            let c = components(under)
            color = (0.299 * c.0 + 0.587 * c.1 + 0.114 * c.2) > 140 ? 0x000000 : 0xffffff
        }
        var style = Style(fg: terminalColor(color), bg: under == noColor ? ground : terminalColor(under))
        if placed.bold { style.attributes.insert(.bold) }
        canvas.put(String(character), x: origin.x + cell % columns, y: origin.y + cell / columns, style: style)
    }
}
