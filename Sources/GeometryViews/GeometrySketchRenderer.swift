// A geometry's sketch on screen: the small outline that stands in a grid cell before its
// label, and the same as a view and as a picture.
//
// What tells the kinds apart at 18 points of height: an area is filled (lightly) and
// outlined, a line is a stroke with round ends and nothing filled, a point is a dot. The
// colour is DuckDB's blue for data (`ChartTheme.duckdb`), as in a chart.
import AppKit
import Geometry
import VegaLite

/// The colours of geometries and of the map, for a light or a dark window.
public struct GeometryTheme: Equatable {
    public var isDark: Bool
    /// The colours geometries are drawn in, the first for a single one.
    public var shapes: [NSColor]
    public var water: NSColor
    public var land: NSColor
    /// Coasts and the borders of countries.
    public var border: NSColor
    public var stateBorder: NSColor
    public var countyBorder: NSColor
    public var river: NSColor
    public var grid: NSColor
    public var text: NSColor
    public var secondaryText: NSColor
    /// What is behind a text on the map, so that it reads over lines.
    public var halo: NSColor
    /// The ground of a geometry that is shown without a map.
    public var plane: NSColor

    static func hex(_ value: UInt32, alpha: CGFloat = 1) -> NSColor {
        NSColor(srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255, blue: CGFloat(value & 0xFF) / 255, alpha: alpha)
    }
    static func css(_ text: String) -> NSColor {
        hex(UInt32(text.dropFirst(), radix: 16) ?? 0x888888)
    }

    /// The map is quiet on purpose: greys with a little blue for water, so that the geometry,
    /// in DuckDB's colours, is what is seen.
    public static func standard(dark: Bool) -> GeometryTheme {
        let shapes = (dark ? ChartTheme.duckdbDarkCategories : ChartTheme.duckdbLightCategories).map(css)
        if dark {
            return GeometryTheme(isDark: true, shapes: shapes, water: hex(0x161b21), land: hex(0x2b2c2e), border: hex(0x6b6d70), stateBorder: hex(0x4b4d50),
                                 countyBorder: hex(0x3d3f42), river: hex(0x27384a), grid: NSColor(white: 1, alpha: 0.09), text: hex(0xe6e6e6),
                                 secondaryText: hex(0x9a9da1), halo: hex(0x2b2c2e, alpha: 0.85), plane: hex(0x1e1e1e))
        }
        return GeometryTheme(isDark: false, shapes: shapes, water: hex(0xdde8f0), land: hex(0xf8f7f3), border: hex(0xa3a199), stateBorder: hex(0xc9c6bd),
                             countyBorder: hex(0xdcd9d1), river: hex(0xb9d0e2), grid: NSColor(white: 0, alpha: 0.09), text: hex(0x2d2d2d),
                             secondaryText: hex(0x77756f), halo: hex(0xf8f7f3, alpha: 0.85), plane: hex(0xffffff))
    }

    public static func standard(for appearance: NSAppearance) -> GeometryTheme {
        standard(dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
    }

    public func shape(_ index: Int) -> NSColor { shapes[((index % shapes.count) + shapes.count) % shapes.count] }
}

public enum GeometrySketchRenderer {
    /// Draws a sketch with its top left corner at `origin`. The context has y pointing down
    /// (a flipped view, or a bitmap set up so).
    public static func draw(_ sketch: GeometrySketch, in context: CGContext, at origin: CGPoint = .zero, color: NSColor, lineWidth: CGFloat = 1.25) {
        guard !sketch.isEmpty else { return }
        context.saveGState()
        context.translateBy(x: origin.x, y: origin.y)
        context.setLineJoin(.round)
        context.setLineCap(.round)
        context.setLineWidth(lineWidth)
        context.setStrokeColor(color.cgColor)
        if !sketch.polygons.isEmpty {
            let path = CGMutablePath()
            for rings in sketch.polygons {
                for ring in rings {
                    path.addLines(between: ring.map { CGPoint(x: $0.x, y: $0.y) })
                    path.closeSubpath()
                }
            }
            context.addPath(path)
            context.setFillColor(color.withAlphaComponent(color.alphaComponent * 0.28).cgColor)
            context.fillPath(using: .evenOdd)
            context.addPath(path)
            context.strokePath()
        }
        if !sketch.lines.isEmpty {
            let path = CGMutablePath()
            for line in sketch.lines { path.addLines(between: line.map { CGPoint(x: $0.x, y: $0.y) }) }
            context.addPath(path)
            context.setLineWidth(lineWidth + 0.25)
            context.strokePath()
        }
        if !sketch.dots.isEmpty {
            // One point is a dot to be seen; many are a cloud of smaller ones.
            let radius: CGFloat = sketch.dots.count == 1 && sketch.lines.isEmpty && sketch.polygons.isEmpty ? 2.75 : (sketch.dots.count > 40 ? 1 : 1.75)
            context.setFillColor(color.cgColor)
            for p in sketch.dots {
                context.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: 2 * radius, height: 2 * radius))
            }
        }
        context.restoreGState()
    }

    /// A sketch as a picture, for a pasteboard, a tooltip or a test.
    public static func image(_ sketch: GeometrySketch, color: NSColor, background: NSColor? = nil, scale: CGFloat = 2) -> NSBitmapImageRep? {
        let w = Int((CGFloat(sketch.width) * scale).rounded(.up)), h = Int((CGFloat(sketch.height) * scale).rounded(.up))
        guard w > 0, h > 0, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        let context = graphics.cgContext
        context.translateBy(x: 0, y: CGFloat(h))
        context.scaleBy(x: scale, y: -scale)
        if let background {
            context.setFillColor(background.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: sketch.width, height: sketch.height))
        }
        draw(sketch, in: context, color: color)
        return rep
    }
}

/// The sketch and the label as one view, as a cell would show them: for the pictures and for
/// whoever wants the pair outside a grid.
public final class GeometrySketchView: NSView {
    public var content: GeometryCellContent? { didSet { needsDisplay = true; setAccessibilityLabel(content?.spoken) } }
    public var sketchWidth: CGFloat = 40
    public var font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)

    public override var isFlipped: Bool { true }

    public override init(frame: NSRect) {
        super.init(frame: frame)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
    }
    public required init?(coder: NSCoder) { fatalError("not used") }

    public override func draw(_ dirtyRect: NSRect) {
        guard let content, let context = NSGraphicsContext.current?.cgContext else { return }
        let theme = GeometryTheme.standard(for: effectiveAppearance)
        var textX: CGFloat = 4
        if let sketch = content.sketch {
            GeometrySketchRenderer.draw(sketch, in: context, at: CGPoint(x: 2, y: (bounds.height - CGFloat(sketch.height)) / 2), color: theme.shape(0))
            textX = CGFloat(sketch.width) + 8
        }
        let text = NSAttributedString(string: content.label, attributes: [.font: font, .foregroundColor: content.sketch == nil ? NSColor.secondaryLabelColor : NSColor.labelColor])
        let size = text.size()
        text.draw(at: CGPoint(x: textX, y: (bounds.height - size.height) / 2))
    }
}
