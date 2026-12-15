// The map as a picture: a scene (Geometry's `MapScene`, the list of what to fill, stroke and write) drawn with
// GDI+ into a PNG the window shows, as the charts are. Nothing is decided here: which tiles, which names, which
// colours and widths are the list's. The text is Segoe UI; the list asks this file how large a text is in it.
#if os(Windows)
import CWinGraphics
import Foundation
import Geometry
import WinSDK

/// The fonts of the map: Segoe UI in two weights, by size in pixels of the scene.
final class MapFonts: @unchecked Sendable {
    static let shared = MapFonts()
    private let lock = NSLock()
    private var regular: OpaquePointer?
    private var medium: OpaquePointer?
    private var fonts: [MapFont: OpaquePointer] = [:]
    private var format: OpaquePointer?
    private var measuring: OpaquePointer?

    private init() {
        _ = GdiPlus.started
        _ = "Segoe UI".wide.withUnsafeBufferPointer { GdipCreateFontFamilyFromName($0.baseAddress, nil, &regular) }
        // (Between regular and bold, as the Mac's medium is; where it is not installed, regular.)
        _ = "Segoe UI Semibold".wide.withUnsafeBufferPointer { GdipCreateFontFamilyFromName($0.baseAddress, nil, &medium) }
        if medium == nil { medium = regular }
        var generic: OpaquePointer?
        GdipStringFormatGetGenericTypographic(&generic)
        GdipCloneStringFormat(generic, &format)
        // (MeasureTrailingSpaces | NoWrap | NoClip: a label is one line, as wide as it is.)
        GdipSetStringFormatFlags(format, 0x0800 | 0x1000 | 0x4000)
        GdipCreateFromHDC(UnsafeMutableRawPointer(CreateCompatibleDC(nil)), &measuring)
        GdipSetTextRenderingHint(measuring, 4)
    }

    var stringFormat: OpaquePointer? { format }
    func family(_ font: MapFont) -> OpaquePointer? { font.weight == .medium ? medium : regular }

    func font(_ font: MapFont) -> OpaquePointer? {
        lock.withLock {
            if let made = fonts[font] { return made }
            var made: OpaquePointer?
            GdipCreateFont(family(font), Float(font.size), 0, 2 /* pixels */, &made)
            if let made { fonts[font] = made }
            return made
        }
    }

    /// How wide a text is and how high its line.
    func size(of text: String, _ font: MapFont) -> MapSize {
        guard font.size > 0, let made = self.font(font) else { return MapSize(width: 0, height: 0) }
        let units = Array(text.utf16)
        var layout = DuxRectF(X: 0, Y: 0, Width: 0, Height: 0), bounds = DuxRectF(X: 0, Y: 0, Width: 0, Height: 0)
        return lock.withLock {
            GdipMeasureString(measuring, units, Int32(units.count), made, &layout, format, &bounds, nil, nil)
            return MapSize(width: Double(bounds.Width), height: Double(bounds.Height))
        }
    }
}

enum MapPicture {
    static func measure(_ text: String, _ font: MapFont) -> MapSize { MapFonts.shared.size(of: text, font) }

    /// The scene as a PNG file, `scale` pixels to a point.
    static func png(_ scene: MapScene, scale: Double, to file: URL) -> Bool {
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
        for op in scene.ops { draw(op, on: graphics) }
        GdipDeleteGraphics(graphics)
        // (The PNG encoder's class: {557CF406-1A04-11D3-9A73-0000F81EF32E}.)
        let encoder: [UInt8] = [0x06, 0xF4, 0x7C, 0x55, 0x04, 0x1A, 0xD3, 0x11, 0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E]
        return file.path.wide.withUnsafeBufferPointer { name in
            encoder.withUnsafeBytes { GdipSaveImageToFile(bitmap, name.baseAddress, $0.baseAddress, nil) == 0 }
        }
    }

    private static func brush(_ color: MapColor) -> OpaquePointer? {
        var brush: OpaquePointer?
        GdipCreateSolidFill(color.argb, &brush)
        return brush
    }

    private static func pen(_ stroke: MapStroke) -> OpaquePointer? {
        var pen: OpaquePointer?
        GdipCreatePen1(stroke.color.argb, Float(stroke.width), 2, &pen)
        // (Round joins and ends for the geometries; bevelled and flat for the world's many short pieces.)
        let cap: Int32 = stroke.round ? 2 : 0
        GdipSetPenLineCap197819(pen, cap, cap, 0)
        GdipSetPenLineJoin(pen, stroke.round ? 2 : 1)
        return pen
    }

    private static func draw(_ op: MapSceneOp, on graphics: OpaquePointer) {
        switch op {
        case .fill(let rect, let color):
            let brush = brush(color)
            GdipFillRectangle(graphics, brush, Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height))
            GdipDeleteBrush(brush)
        case .clip(let rect):
            GdipSetClipRect(graphics, Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height), 0 /* in place of what was */)
        case .unclip:
            GdipResetClip(graphics)
        case .path(let path, let fill, let evenOdd, let stroke):
            var made: OpaquePointer?
            GdipCreatePath(evenOdd ? 0 : 1, &made)
            let points = path.points.map { DuxPointF(X: Float($0.x), Y: Float($0.y)) }
            points.withUnsafeBufferPointer { all in
                for figure in path.figures where figure.count > 0 {
                    GdipStartPathFigure(made)
                    if figure.count == 1 {
                        // (A figure of one point: a line of no length, which a round pen makes a dot.)
                        let p = all[figure.start]
                        GdipAddPathLine(made, p.X, p.Y, p.X, p.Y)
                    } else {
                        GdipAddPathLine2(made, all.baseAddress! + figure.start, Int32(figure.count))
                    }
                    if figure.closed { GdipClosePathFigure(made) }
                }
            }
            if let fill {
                let brush = brush(fill)
                GdipFillPath(graphics, brush, made)
                GdipDeleteBrush(brush)
            }
            if let stroke {
                let pen = pen(stroke)
                GdipDrawPath(graphics, pen, made)
                GdipDeletePen(pen)
            }
            GdipDeletePath(made)
        case .ellipse(let rect, let fill, let stroke):
            if let fill {
                let brush = brush(fill)
                GdipFillEllipse(graphics, brush, Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height))
                GdipDeleteBrush(brush)
            }
            if let stroke {
                let pen = pen(stroke)
                GdipDrawEllipse(graphics, pen, Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height))
                GdipDeletePen(pen)
            }
        case .box(let rect, let radius, let fill):
            var made: OpaquePointer?
            GdipCreatePath(1, &made)
            let r = min(radius, rect.width / 2, rect.height / 2)
            if r > 0 {
                let d = Float(2 * r), x = Float(rect.x), y = Float(rect.y), right = Float(rect.maxX), bottom = Float(rect.maxY)
                GdipAddPathArc(made, x, y, d, d, 180, 90)
                GdipAddPathArc(made, right - d, y, d, d, 270, 90)
                GdipAddPathArc(made, right - d, bottom - d, d, d, 0, 90)
                GdipAddPathArc(made, x, bottom - d, d, d, 90, 90)
                GdipClosePathFigure(made)
            } else {
                GdipAddPathRectangle(made, Float(rect.x), Float(rect.y), Float(rect.width), Float(rect.height))
            }
            let brush = brush(fill)
            GdipFillPath(graphics, brush, made)
            GdipDeleteBrush(brush)
            GdipDeletePath(made)
        case .text(let text):
            let fonts = MapFonts.shared
            guard !text.string.isEmpty, let font = fonts.font(text.font) else { return }
            let units = Array(text.string.utf16)
            var layout = DuxRectF(X: Float(text.origin.x), Y: Float(text.origin.y), Width: 0, Height: 0)
            if let halo = text.halo, text.haloWidth > 0 {
                // The letters' outlines, stroked: what stands behind the name so that it reads across lines.
                var outline: OpaquePointer?
                GdipCreatePath(1, &outline)
                GdipAddPathString(outline, units, Int32(units.count), fonts.family(text.font), 0, Float(text.font.size), &layout, fonts.stringFormat)
                let pen = pen(MapStroke(color: halo, width: text.haloWidth, round: true))
                GdipDrawPath(graphics, pen, outline)
                GdipDeletePen(pen)
                GdipDeletePath(outline)
            }
            let brush = brush(text.color)
            GdipDrawString(graphics, units, Int32(units.count), font, &layout, fonts.stringFormat, brush)
            GdipDeleteBrush(brush)
        }
    }
}
#endif
