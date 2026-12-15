// The colours of the map, as numbers: what a drawer on any toolkit fills and strokes with.
// The values are the ones the Mac's panel has (`GeometryTheme.standard(dark:)` in GeometryViews);
// the colours of the geometries are the charts' categories and are handed in, because this
// module does not know the charts.
import Foundation

/// A colour in sRGB, each part 0…1.
public struct MapColor: Equatable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha
    }

    /// 0xRRGGBB.
    public init(hex value: UInt32, alpha: Double = 1) {
        self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255, alpha: alpha)
    }

    public init(white: Double, alpha: Double = 1) {
        self.init(red: white, green: white, blue: white, alpha: alpha)
    }

    /// "#rrggbb"; a text that is none gives a middle grey.
    public init(css text: String) {
        self.init(hex: UInt32(text.dropFirst(), radix: 16) ?? 0x888888)
    }

    public func withAlpha(_ alpha: Double) -> MapColor {
        var c = self
        c.alpha = alpha
        return c
    }

    /// 0xAARRGGBB, not premultiplied.
    public var argb: UInt32 {
        func part(_ v: Double) -> UInt32 { UInt32((max(0, min(1, v)) * 255).rounded()) }
        return part(alpha) << 24 | part(red) << 16 | part(green) << 8 | part(blue)
    }
}

/// The colours of geometries and of the map, for a light or a dark window.
public struct MapPalette: Equatable, Sendable {
    public var isDark: Bool
    /// The colours geometries are drawn in, the first for a single one.
    public var shapes: [MapColor]
    public var water: MapColor
    public var land: MapColor
    /// Coasts and the borders of countries.
    public var border: MapColor
    public var stateBorder: MapColor
    public var countyBorder: MapColor
    public var river: MapColor
    public var grid: MapColor
    public var text: MapColor
    public var secondaryText: MapColor
    /// What is behind a text on the map, so that it reads over lines.
    public var halo: MapColor
    /// The ground of a geometry that is shown without a map.
    public var plane: MapColor
    /// The quiet box the scale and a note stand on.
    public var box: MapColor
    /// The line around a marker.
    public var markerEdge: MapColor

    /// The map is quiet on purpose: greys with a little blue for water, so that the geometry,
    /// in the charts' colours, is what is seen. `shapes` are those colours as "#rrggbb".
    public static func standard(dark: Bool, shapes: [String]) -> MapPalette {
        let colors = shapes.isEmpty ? [MapColor(hex: dark ? 0x2eafff : 0x0996e1)] : shapes.map { MapColor(css: $0) }
        if dark {
            return MapPalette(isDark: true, shapes: colors, water: MapColor(hex: 0x161b21), land: MapColor(hex: 0x2b2c2e), border: MapColor(hex: 0x6b6d70),
                              stateBorder: MapColor(hex: 0x4b4d50), countyBorder: MapColor(hex: 0x3d3f42), river: MapColor(hex: 0x27384a),
                              grid: MapColor(white: 1, alpha: 0.09), text: MapColor(hex: 0xe6e6e6), secondaryText: MapColor(hex: 0x9a9da1),
                              halo: MapColor(hex: 0x2b2c2e, alpha: 0.85), plane: MapColor(hex: 0x1e1e1e), box: MapColor(white: 0.12, alpha: 0.82),
                              markerEdge: MapColor(white: 0))
        }
        return MapPalette(isDark: false, shapes: colors, water: MapColor(hex: 0xdde8f0), land: MapColor(hex: 0xf8f7f3), border: MapColor(hex: 0xa3a199),
                          stateBorder: MapColor(hex: 0xc9c6bd), countyBorder: MapColor(hex: 0xdcd9d1), river: MapColor(hex: 0xb9d0e2),
                          grid: MapColor(white: 0, alpha: 0.09), text: MapColor(hex: 0x2d2d2d), secondaryText: MapColor(hex: 0x77756f),
                          halo: MapColor(hex: 0xf8f7f3, alpha: 0.85), plane: MapColor(hex: 0xffffff), box: MapColor(white: 1, alpha: 0.85),
                          markerEdge: MapColor(white: 1))
    }

    public func shape(_ index: Int) -> MapColor { shapes[((index % shapes.count) + shapes.count) % shapes.count] }
}
