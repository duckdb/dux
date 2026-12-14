// What a terminal's screen is made of: cells with a character, two colours and attributes;
// points and rectangles counted in cells. Plain values, no terminal needed.
import Foundation

public struct Point: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public init(_ x: Int, _ y: Int) {
        self.x = x
        self.y = y
    }
    public static let zero = Point(0, 0)
}

public struct Rect: Equatable, Hashable, Sendable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public static let zero = Rect(x: 0, y: 0, width: 0, height: 0)
    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
    public var isEmpty: Bool { width <= 0 || height <= 0 }
    public var origin: Point { Point(x, y) }

    public func contains(_ point: Point) -> Bool {
        point.x >= x && point.x < maxX && point.y >= y && point.y < maxY
    }

    public func intersection(_ other: Rect) -> Rect {
        let left = max(x, other.x), top = max(y, other.y)
        let right = min(maxX, other.maxX), bottom = min(maxY, other.maxY)
        return Rect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The rectangle made smaller on every side.
    public func inset(_ dx: Int, _ dy: Int) -> Rect {
        Rect(x: x + dx, y: y + dy, width: width - 2 * dx, height: height - 2 * dy)
    }

    public func inset(left: Int = 0, top: Int = 0, right: Int = 0, bottom: Int = 0) -> Rect {
        Rect(x: x + left, y: y + top, width: width - left - right, height: height - top - bottom)
    }

    /// Cuts `count` rows off the top and returns them; what is left stays in `self`.
    public mutating func takeTop(_ count: Int) -> Rect {
        let taken = min(max(0, count), height)
        let top = Rect(x: x, y: y, width: width, height: taken)
        self = Rect(x: x, y: y + taken, width: width, height: height - taken)
        return top
    }

    public mutating func takeBottom(_ count: Int) -> Rect {
        let taken = min(max(0, count), height)
        let bottom = Rect(x: x, y: maxY - taken, width: width, height: taken)
        self = Rect(x: x, y: y, width: width, height: height - taken)
        return bottom
    }

    public mutating func takeLeft(_ count: Int) -> Rect {
        let taken = min(max(0, count), width)
        let left = Rect(x: x, y: y, width: taken, height: height)
        self = Rect(x: x + taken, y: y, width: width - taken, height: height)
        return left
    }

    public mutating func takeRight(_ count: Int) -> Rect {
        let taken = min(max(0, count), width)
        let right = Rect(x: maxX - taken, y: y, width: taken, height: height)
        self = Rect(x: x, y: y, width: width - taken, height: height)
        return right
    }

    /// A rectangle of the given size in the middle of this one (never larger than it).
    public func centered(width: Int, height: Int) -> Rect {
        let w = min(width, self.width), h = min(height, self.height)
        return Rect(x: x + (self.width - w) / 2, y: y + (self.height - h) / 2, width: w, height: h)
    }
}

public enum Color: Equatable, Hashable, Sendable {
    /// The terminal's own foreground or background.
    case standard
    /// One of the 256 colours of the palette.
    case indexed(UInt8)
    case rgb(UInt8, UInt8, UInt8)

    public init(hex: UInt32) {
        self = .rgb(UInt8((hex >> 16) & 0xff), UInt8((hex >> 8) & 0xff), UInt8(hex & 0xff))
    }

    public var components: (r: UInt8, g: UInt8, b: UInt8)? {
        if case .rgb(let r, let g, let b) = self { return (r, g, b) }
        return nil
    }

    /// This colour moved towards `other` by `amount` (0 = this, 1 = the other). Only between
    /// two RGB colours; anything else stays what it is.
    public func mixed(with other: Color, _ amount: Double) -> Color {
        guard let a = components, let b = other.components else { return self }
        func mix(_ x: UInt8, _ y: UInt8) -> UInt8 { UInt8(max(0, min(255, (Double(x) + (Double(y) - Double(x)) * amount).rounded()))) }
        return .rgb(mix(a.r, b.r), mix(a.g, b.g), mix(a.b, b.b))
    }

    /// The nearest of the 256 palette colours (the 6×6×6 cube and the grey ramp), for
    /// terminals without 24-bit colour.
    public var nearestIndexed: Color {
        guard let c = components else { return self }
        let r = Int(c.r), g = Int(c.g), b = Int(c.b)
        func level(_ v: Int) -> Int { v < 48 ? 0 : v < 115 ? 1 : (v - 35) / 40 }
        let steps = [0, 95, 135, 175, 215, 255]
        let lr = level(r), lg = level(g), lb = level(b)
        let cube = (steps[lr], steps[lg], steps[lb])
        let cubeDistance = (cube.0 - r) * (cube.0 - r) + (cube.1 - g) * (cube.1 - g) + (cube.2 - b) * (cube.2 - b)
        let grey = (r + g + b) / 3
        let greyIndex = grey < 8 ? 0 : grey > 238 ? 23 : (grey - 8) / 10
        let greyValue = 8 + greyIndex * 10
        let greyDistance = (greyValue - r) * (greyValue - r) + (greyValue - g) * (greyValue - g) + (greyValue - b) * (greyValue - b)
        return greyDistance < cubeDistance ? .indexed(UInt8(232 + greyIndex)) : .indexed(UInt8(16 + 36 * lr + 6 * lg + lb))
    }
}

public struct Attributes: OptionSet, Hashable, Sendable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }
    public static let bold = Attributes(rawValue: 1)
    public static let dim = Attributes(rawValue: 2)
    public static let italic = Attributes(rawValue: 4)
    public static let underline = Attributes(rawValue: 8)
    public static let reverse = Attributes(rawValue: 16)
    public static let strikethrough = Attributes(rawValue: 32)
    /// An underline in waves, where the terminal has one (an error); a plain one elsewhere.
    public static let curly = Attributes(rawValue: 64)
}

public struct Style: Equatable, Hashable, Sendable {
    public var fg: Color
    public var bg: Color
    public var attributes: Attributes

    public init(fg: Color = .standard, bg: Color = .standard, _ attributes: Attributes = []) {
        self.fg = fg
        self.bg = bg
        self.attributes = attributes
    }

    public static let plain = Style()

    public func with(fg: Color? = nil, bg: Color? = nil) -> Style {
        Style(fg: fg ?? self.fg, bg: bg ?? self.bg, attributes)
    }
    public func adding(_ more: Attributes) -> Style { Style(fg: fg, bg: bg, attributes.union(more)) }
    public var bold: Style { adding(.bold) }
    public var dim: Style { adding(.dim) }
    public var italic: Style { adding(.italic) }
    public var underlined: Style { adding(.underline) }
    public var reversed: Style { adding(.reverse) }
}

public struct Cell: Equatable, Sendable {
    public var character: Character
    /// 1 or 2 columns; 0 for the second half of a wide character (nothing is written for it).
    public var width: UInt8
    public var style: Style

    public init(_ character: Character = " ", width: UInt8 = 1, style: Style = .plain) {
        self.character = character
        self.width = width
        self.style = style
    }

    public static let blank = Cell()
}
