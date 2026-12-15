// A chart as a picture: a compiled scene (VegaLite) drawn with GDI+, the system's own drawing library. The same
// scene the Mac draws with Core Graphics, mark for mark; no web view. Positions are taken as the scene has
// them (Vega offsets axes by half a pixel itself), scaled to the screen's density. The window shows the picture.
#if os(Windows)
import CWinGraphics
import Foundation
import VegaLite
import WinSDK
import Workbench

extension String {
    /// The text as the system takes it: UTF-16 with a zero at the end.
    var wide: [WCHAR] { Array(utf16) + [0] }
}

/// GDI+, started once for the program.
enum GdiPlus {
    static let started: Bool = {
        var token: UInt = 0
        var input = DuxGdiplusStartupInput(GdiplusVersion: 1, DebugEventCallback: nil, SuppressBackgroundThread: 0, SuppressExternalCodecs: 0)
        return GdiplusStartup(&token, &input, nil) == 0
    }()

    static func argb(_ text: String, opacity: Double = 1) -> UInt32? {
        guard let c = ChartColor(text) else { return nil }
        let a = (c.opacity.isNaN ? 1 : c.opacity) * opacity
        guard a > 0 else { return nil }
        func u(_ v: Double) -> UInt32 { UInt32(max(0, min(255, v.isNaN ? 0 : v)).rounded()) }
        return (UInt32((min(1, a) * 255).rounded()) << 24) | (u(c.r) << 16) | (u(c.g) << 8) | u(c.b)
    }
}

/// The fonts a chart is measured and drawn with: Segoe UI, regular, bold or italic, by size in pixels.
final class ChartFonts: @unchecked Sendable {
    static let shared = ChartFonts()
    private let lock = NSLock()
    private var family: OpaquePointer?
    private var fonts: [String: OpaquePointer] = [:]
    private var format: OpaquePointer?
    private var measuring: OpaquePointer?
    private var ascentRatio = 0.8

    private init() {
        _ = GdiPlus.started
        var made: OpaquePointer?
        _ = "Segoe UI".wide.withUnsafeBufferPointer { GdipCreateFontFamilyFromName($0.baseAddress, nil, &made) }
        family = made
        var generic: OpaquePointer?
        GdipStringFormatGetGenericTypographic(&generic)
        GdipCloneStringFormat(generic, &format)
        // (MeasureTrailingSpaces | NoWrap | NoClip: a label is one line, as wide as it is.)
        GdipSetStringFormatFlags(format, 0x0800 | 0x1000 | 0x4000)
        GdipCreateFromHDC(UnsafeMutableRawPointer(CreateCompatibleDC(nil)), &measuring)
        GdipSetTextRenderingHint(measuring, 4)
        var ascent: UInt16 = 0, em: UInt16 = 0
        if GdipGetCellAscent(family, 0, &ascent) == 0, GdipGetEmHeight(family, 0, &em) == 0, em > 0 { ascentRatio = Double(ascent) / Double(em) }
    }

    var stringFormat: OpaquePointer? { format }

    func font(size: Double, bold: Bool, italic: Bool = false) -> OpaquePointer? {
        let key = "\(size)|\(bold)|\(italic)"
        return lock.withLock {
            if let font = fonts[key] { return font }
            var font: OpaquePointer?
            GdipCreateFont(family, Float(size), (bold ? 1 : 0) | (italic ? 2 : 0), 2 /* pixels */, &font)
            if let font { fonts[key] = font }
            return font
        }
    }

    /// How far under the top of its line a text's baseline is.
    func ascent(size: Double) -> Double { ascentRatio * size }

    func width(of text: String, size: Double, bold: Bool) -> Double {
        guard !text.isEmpty, size > 0, let font = font(size: size, bold: bold) else { return 0 }
        let units = Array(text.utf16)
        var layout = DuxRectF(X: 0, Y: 0, Width: 0, Height: 0), bounds = DuxRectF(X: 0, Y: 0, Width: 0, Height: 0)
        return lock.withLock {
            GdipMeasureString(measuring, units, Int32(units.count), font, &layout, format, &bounds, nil, nil)
            return Double(bounds.Width)
        }
    }
}

struct GdiTextMeasurer: TextMeasurer {
    func width(of text: String, fontSize: Double, bold: Bool) -> Double {
        ChartFonts.shared.width(of: text, size: fontSize, bold: bold)
    }
}

/// Draws a scene into a device context.
struct GdiSceneRenderer {
    var geometry = SceneGeometry(measurer: GdiTextMeasurer())

    /// The scene as a PNG file, `scale` pixels to the scene's unit, on nothing (the window's own surface shows through).
    func png(_ scene: Scene, scale: Double, to file: URL) -> Bool {
        guard GdiPlus.started else { return false }
        let width = max(1, Int32((scene.width * scale).rounded(.up))), height = max(1, Int32((scene.height * scale).rounded(.up)))
        var bitmap: OpaquePointer?
        guard GdipCreateBitmapFromScan0(width, height, 0, 0x0026200A /* 32 bits, with alpha */, nil, &bitmap) == 0, let bitmap else { return false }
        defer { GdipDisposeImage(bitmap) }
        var graphics: OpaquePointer?
        guard GdipGetImageGraphicsContext(bitmap, &graphics) == 0, let graphics else { return false }
        GdipGraphicsClear(graphics, 0)
        GdipSetSmoothingMode(graphics, 4)
        GdipSetPixelOffsetMode(graphics, 4)
        GdipSetTextRenderingHint(graphics, 4)
        GdipScaleWorldTransform(graphics, Float(scale), Float(scale), 0)
        GdipTranslateWorldTransform(graphics, Float(scene.originX), Float(scene.originY), 0)
        draw(scene.root, on: graphics)
        GdipDeleteGraphics(graphics)
        // (The PNG encoder's class: {557CF406-1A04-11D3-9A73-0000F81EF32E}.)
        let encoder: [UInt8] = [0x06, 0xF4, 0x7C, 0x55, 0x04, 0x1A, 0xD3, 0x11, 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E]
        return file.path.wide.withUnsafeBufferPointer { name in
            encoder.withUnsafeBytes { GdipSaveImageToFile(bitmap, name.baseAddress, $0.baseAddress, nil) == 0 }
        }
    }

    private func path(_ commands: [PathCommand]) -> OpaquePointer? {
        var path: OpaquePointer?
        GdipCreatePath(1 /* winding */, &path)
        var x = 0.0, y = 0.0
        for command in commands {
            switch command {
            case .move(let a, let b):
                GdipStartPathFigure(path)
                x = a; y = b
            case .line(let a, let b):
                GdipAddPathLine(path, Float(x), Float(y), Float(a), Float(b))
                x = a; y = b
            case .curve(let a, let b, let c, let d, let e, let f):
                GdipAddPathBezier(path, Float(x), Float(y), Float(a), Float(b), Float(c), Float(d), Float(e), Float(f))
                x = e; y = f
            case .circle(let cx, let cy, let r):
                GdipStartPathFigure(path)
                GdipAddPathEllipse(path, Float(cx - r), Float(cy - r), Float(2 * r), Float(2 * r))
                GdipStartPathFigure(path)
            case .close:
                GdipClosePathFigure(path)
            }
        }
        return path
    }

    private func rectPath(x: Double, y: Double, width: Double, height: Double, radius: Double = 0) -> OpaquePointer? {
        var path: OpaquePointer?
        GdipCreatePath(1, &path)
        let r = min(radius, width / 2, height / 2)
        if r > 0 {
            let d = Float(2 * r)
            GdipAddPathArc(path, Float(x), Float(y), d, d, 180, 90)
            GdipAddPathArc(path, Float(x + width) - d, Float(y), d, d, 270, 90)
            GdipAddPathArc(path, Float(x + width) - d, Float(y + height) - d, d, d, 0, 90)
            GdipAddPathArc(path, Float(x), Float(y + height) - d, d, d, 90, 90)
            GdipClosePathFigure(path)
        } else {
            GdipAddPathRectangle(path, Float(x), Float(y), Float(width), Float(height))
        }
        return path
    }

    private func bounds(of path: OpaquePointer?) -> DuxRectF {
        var box = DuxRectF(X: 0, Y: 0, Width: 0, Height: 0)
        GdipGetPathWorldBounds(path, &box, nil, nil)
        return box
    }

    private func fill(_ path: OpaquePointer?, _ item: SceneItem, box: DuxRectF, on graphics: OpaquePointer) {
        let opacity = (item.opacity ?? 1) * (item.fillOpacity ?? 1)
        guard opacity > 0 else { return }
        var brush: OpaquePointer?
        switch item.fill {
        case nil: return
        case .color(let text):
            guard let color = GdiPlus.argb(text, opacity: opacity) else { return }
            GdipCreateSolidFill(color, &brush)
        case .gradient(let g):
            var colors: [UInt32] = [], positions: [Float] = []
            for stop in g.stops {
                colors.append(GdiPlus.argb(stop.color, opacity: opacity) ?? 0)
                positions.append(Float(max(0, min(1, stop.offset))))
            }
            guard let first = colors.first, let last = colors.last else { return }
            // (GDI+ wants the blend to begin at 0 and end at 1.)
            if positions.first != 0 { colors.insert(first, at: 0); positions.insert(0, at: 0) }
            if positions.last != 1 { colors.append(last); positions.append(1) }
            var from = DuxPointF(X: box.X + Float(g.x1) * box.Width, Y: box.Y + Float(g.y1) * box.Height)
            var to = DuxPointF(X: box.X + Float(g.x2) * box.Width, Y: box.Y + Float(g.y2) * box.Height)
            if from.X == to.X && from.Y == to.Y {
                GdipCreateSolidFill(last, &brush)
            } else {
                GdipCreateLineBrush(&from, &to, first, last, 3 /* tile, flipped: no seam */, &brush)
                GdipSetLinePresetBlend(brush, colors, positions, Int32(colors.count))
            }
        }
        guard let brush else { return }
        GdipFillPath(graphics, brush, path)
        GdipDeleteBrush(brush)
    }

    private func stroke(_ path: OpaquePointer?, _ item: SceneItem, on graphics: OpaquePointer) {
        let opacity = (item.opacity ?? 1) * (item.strokeOpacity ?? 1)
        let width = item.strokeWidth ?? 1
        guard opacity > 0, width > 0, let text = item.stroke?.colorText, let color = GdiPlus.argb(text, opacity: opacity) else { return }
        var pen: OpaquePointer?
        GdipCreatePen1(color, Float(width), 2, &pen)
        guard let pen else { return }
        // (GDI+ counts a dash in widths of the pen.)
        if let dash = item.strokeDash, !dash.isEmpty {
            let lengths = dash.map { Float($0 / width) }
            GdipSetPenDashArray(pen, lengths, Int32(lengths.count))
        }
        let cap: Int32 = item.strokeCap == "round" ? 2 : item.strokeCap == "square" ? 1 : 0
        GdipSetPenLineCap197819(pen, cap, cap, 0)
        GdipSetPenLineJoin(pen, 0)
        GdipSetPenMiterLimit(pen, 4)
        GdipDrawPath(graphics, pen, path)
        GdipDeletePen(pen)
    }

    private static func interpolation(_ item: SceneItem) -> Interpolation {
        Interpolation(rawValue: item.interpolate ?? "linear") ?? .linear
    }

    private func draw(_ mark: SceneMark, on graphics: OpaquePointer) {
        switch mark.type {
        case .group:
            for item in mark.items {
                var state: UInt32 = 0
                GdipSaveGraphics(graphics, &state)
                GdipTranslateWorldTransform(graphics, Float(item.x), Float(item.y), 0)
                let width = item.width ?? 0, height = item.height ?? 0
                if item.fill != nil || item.stroke != nil, item.width != nil, item.height != nil {
                    let path = rectPath(x: 0, y: 0, width: width, height: height)
                    fill(path, item, box: DuxRectF(X: 0, Y: 0, Width: Float(width), Height: Float(height)), on: graphics)
                    stroke(path, item, on: graphics)
                    GdipDeletePath(path)
                }
                if item.clip ?? mark.clip { GdipSetClipRect(graphics, 0, 0, Float(width), Float(height), 1) }
                // Lower zindex first; marks of the same zindex in the order they come.
                let ordered = item.marks.enumerated().sorted { ($0.element.zindex, $0.offset) < ($1.element.zindex, $1.offset) }
                for (_, child) in ordered { draw(child, on: graphics) }
                GdipRestoreGraphics(graphics, state)
            }
        case .rect:
            for item in mark.items {
                let width = item.width ?? 0, height = item.height ?? 0
                let path = rectPath(x: item.x, y: item.y, width: width, height: height, radius: item.cornerRadius ?? 0)
                fill(path, item, box: DuxRectF(X: Float(item.x), Y: Float(item.y), Width: Float(width), Height: Float(height)), on: graphics)
                stroke(path, item, on: graphics)
                GdipDeletePath(path)
            }
        case .rule:
            for item in mark.items {
                let path = self.path([.move(item.x, item.y), .line(item.x2 ?? item.x, item.y2 ?? item.y)])
                stroke(path, item, on: graphics)
                GdipDeletePath(path)
            }
        case .symbol:
            for item in mark.items {
                let path = self.path(SymbolShape.path(item.shape ?? "circle", size: item.size ?? 64, x: item.x, y: item.y))
                fill(path, item, box: bounds(of: path), on: graphics)
                stroke(path, item, on: graphics)
                GdipDeletePath(path)
            }
        case .line:
            guard let first = mark.items.first else { return }
            let path = self.path(PathShape.line(mark.items, interpolate: GdiSceneRenderer.interpolation(first)))
            fill(path, first, box: bounds(of: path), on: graphics)
            stroke(path, first, on: graphics)
            GdipDeletePath(path)
        case .area:
            guard let first = mark.items.first else { return }
            let path = self.path(PathShape.area(mark.items, interpolate: GdiSceneRenderer.interpolation(first), horizontal: first.orient == "horizontal"))
            fill(path, first, box: bounds(of: path), on: graphics)
            stroke(path, first, on: graphics)
            GdipDeletePath(path)
        case .text:
            for item in mark.items { drawText(item, on: graphics) }
        }
    }

    private func drawText(_ item: SceneItem, on graphics: OpaquePointer) {
        let opacity = (item.opacity ?? 1) * (item.fillOpacity ?? 1)
        let size = item.fontSize ?? 11
        guard opacity > 0, size > 0 else { return }
        let value = geometry.textValue(item)
        let bold = item.fontWeight == "bold"
        guard !value.isEmpty, let color = GdiPlus.argb(item.fill?.colorText ?? "#000", opacity: opacity),
              let font = ChartFonts.shared.font(size: size, bold: bold, italic: item.fontStyle == "italic") else { return }
        let width = ChartFonts.shared.width(of: value, size: size, bold: bold)
        var dx = item.dx ?? 0
        if item.align == "center" { dx -= width / 2 } else if item.align == "right" { dx -= width }
        let dy = (item.dy ?? 0) + SceneGeometry.baselineOffset(item)
        var state: UInt32 = 0
        GdipSaveGraphics(graphics, &state)
        GdipTranslateWorldTransform(graphics, Float(item.x), Float(item.y), 0)
        if let angle = item.angle, angle != 0 { GdipRotateWorldTransform(graphics, Float(angle), 0) }
        var brush: OpaquePointer?
        GdipCreateSolidFill(color, &brush)
        // (GDI+ places a text by the top of its line; the scene by its baseline.)
        var layout = DuxRectF(X: Float(dx), Y: Float(dy - ChartFonts.shared.ascent(size: size)), Width: 0, Height: 0)
        let units = Array(value.utf16)
        GdipDrawString(graphics, units, Int32(units.count), font, &layout, ChartFonts.shared.stringFormat, brush)
        GdipDeleteBrush(brush)
        GdipRestoreGraphics(graphics, state)
    }
}
#endif
