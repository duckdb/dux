// Makes the icons of dux for Windows from DuckDB's official icon (ThirdParty/logo; the README beside it says
// where the files come from). Run on a Mac, from the checkout:
//
//   swift scripts/make-windows-icon.swift [folder for two sheets to look at]
//
// Three files in Windows/DUX/Assets, each with the sizes Windows asks for (16 to 256 pixels):
//
//   dux-light.ico   for a light surface: the dark disc with the yellow shapes (DuckDB_icon-lightmode.svg)
//   dux-dark.ico    for a dark surface: the yellow disc with the dark shapes (DuckDB_icon-darkmode.svg)
//   DUX.ico         for where nobody knows the surface (the program's file, shortcuts, the installer, the list of
//                   installed apps, high contrast): the dark disc with the yellow shapes and a thin yellow ring
//                   at its edge, so that the disc has an outline on a dark surface too
//
// The window chooses between them while it runs (Windows/DUX/IconChoice.cs, WindowIcon.cs).
//
// And Document.ico, a database file's icon in Explorer: a sheet of paper with the icon for a light surface on it.
//
// The colours are read from the two logo files. The shapes are drawn here, from the measures of the files'
// paths, and not by scaling the files down: at 16 to 48 pixels the straight edges of the small shape are put
// on whole pixels, which a renderer that knows nothing of pixels does not do. The script holds its drawing
// against the files at 256 pixels and stops when the two differ, so the measures cannot drift from the logo.
// With a folder it also writes icons-sheet.png (all three at 16, 24, 32, 48 and 256 pixels on white, light
// grey, dark grey and black) and icons-zoom.png (the small sizes eight times enlarged).
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let logo = root.appendingPathComponent("ThirdParty/logo")

// MARK: the colours, from the logo files

/// The two fills of a logo file, the yellow one first.
func fills(_ name: String) -> (yellow: CGColor, dark: CGColor) {
    guard let text = try? String(contentsOf: logo.appendingPathComponent(name), encoding: .utf8) else { fatalError("no logo file \(name)") }
    var colours: [(CGColor, CGFloat)] = []
    var rest = text[...]
    while let found = rest.range(of: "fill: #") {
        let hex = rest[found.upperBound...].prefix(6)
        guard hex.count == 6, let value = UInt32(hex, radix: 16) else { fatalError("\(name): a fill that is not six hex digits") }
        let r = CGFloat((value >> 16) & 0xff) / 255, g = CGFloat((value >> 8) & 0xff) / 255, b = CGFloat(value & 0xff) / 255
        colours.append((CGColor(srgbRed: r, green: g, blue: b, alpha: 1), r + g + b))
        rest = rest[found.upperBound...]
    }
    guard colours.count == 2 else { fatalError("\(name): expected two fills, found \(colours.count)") }
    colours.sort { $0.1 > $1.1 }
    return (colours[0].0, colours[1].0)
}
let onLight = fills("DuckDB_icon-lightmode.svg")     // the dark disc, yellow shapes
let onDark = fills("DuckDB_icon-darkmode.svg")       // the yellow disc, dark shapes

struct Look {
    let name: String
    let disc: CGColor
    let shapes: CGColor
    /// The colour of a ring at the disc's edge, and its width as a part of the disc's width.
    var ring: CGColor? = nil
    var ringWidth: CGFloat = 0
}
let light = Look(name: "light", disc: onLight.dark, shapes: onLight.yellow)
let dark = Look(name: "dark", disc: onDark.yellow, shapes: onDark.dark)
let both = Look(name: "both", disc: onLight.dark, shapes: onLight.yellow, ring: onLight.yellow, ringWidth: 0.045)
/// (Not written to a file: the other way of making one icon for every surface, on the sheets to compare.)
let bothYellow = Look(name: "yellow with a dark ring", disc: onDark.yellow, shapes: onDark.dark, ring: onDark.dark, ringWidth: 0.045)

// MARK: the shapes, in parts of the disc's width (the files' paths are in a box of 500)

let circleX: CGFloat = 190.0545 / 500, circleRadius: CGFloat = 103.4092 / 500
let pillLeft: CGFloat = 326.9913 / 500, pillRight: CGFloat = 413.3545 / 500, pillHeight: CGFloat = 74.4329 / 500

func bitmap(_ pixels: Int, _ draw: (CGContext) -> Void) -> NSBitmapImageRep {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.cgContext.interpolationQuality = .high
    draw(context.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

/// The icon at a size. `fitted`: the small shape's straight edges on whole pixels, and a ring of whole pixels.
func icon(_ pixels: Int, _ look: Look, fitted: Bool) -> NSBitmapImageRep {
    bitmap(pixels) { context in
        let n = CGFloat(pixels)
        if let ring = look.ring {
            let width = fitted ? max(1, (look.ringWidth * n).rounded()) : look.ringWidth * n
            context.setFillColor(ring)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: n, height: n))
            context.setFillColor(look.disc)
            context.fillEllipse(in: CGRect(x: width, y: width, width: n - 2 * width, height: n - 2 * width))
        } else {
            context.setFillColor(look.disc)
            context.fillEllipse(in: CGRect(x: 0, y: 0, width: n, height: n))
        }
        context.setFillColor(look.shapes)
        let radius = circleRadius * n
        context.fillEllipse(in: CGRect(x: circleX * n - radius, y: n / 2 - radius, width: 2 * radius, height: 2 * radius))
        var left = pillLeft * n, right = pillRight * n, height = pillHeight * n
        if fitted {
            // An even height, so that the shape stays in the middle of a disc of an even width; never less than
            // a whole pixel between it and the circle; never narrower than three pixels.
            height = max(2, 2 * (height / 2 + 0.1).rounded())
            left = left.rounded()
            if left - (circleX * n + radius) < 0.9 { left += 1 }
            right = left + max(3, (right - pillLeft * n).rounded())
        }
        let cap = min(height / 2, right - left)
        let pill = CGMutablePath()
        pill.move(to: CGPoint(x: left, y: n / 2 - height / 2))
        pill.addLine(to: CGPoint(x: right - cap, y: n / 2 - height / 2))
        pill.addArc(center: CGPoint(x: right - cap, y: n / 2), radius: cap, startAngle: -.pi / 2, endAngle: .pi / 2, clockwise: false)
        pill.addLine(to: CGPoint(x: left, y: n / 2 + height / 2))
        pill.closeSubpath()
        context.addPath(pill)
        context.fillPath()
    }
}

/// Up to this size the shapes are fitted to the pixels; above it they are the files' own, to the hundredth.
let fittedUpTo = 48
func icon(_ pixels: Int, _ look: Look) -> NSBitmapImageRep { icon(pixels, look, fitted: pixels <= fittedUpTo) }

// MARK: held against the logo files

func rendered(_ name: String, _ pixels: Int) -> NSBitmapImageRep {
    guard let image = NSImage(contentsOf: logo.appendingPathComponent(name)) else { fatalError("no logo file \(name)") }
    return bitmap(pixels) { _ in image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1) }
}
/// The share of the picture that differs by more than the rounding of an edge.
func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> Double {
    var differing = 0
    let count = a.pixelsWide * a.pixelsHigh * 4
    for i in 0..<count where abs(Int(a.bitmapData![i]) - Int(b.bitmapData![i])) > 40 { differing += 1 }
    return Double(differing) / Double(count)
}
for (look, file) in [(light, "DuckDB_icon-lightmode.svg"), (dark, "DuckDB_icon-darkmode.svg")] {
    let differs = difference(icon(256, look, fitted: false), rendered(file, 256))
    print("held against \(file): \((differs * 10000).rounded() / 100) % differs")
    guard differs < 0.002 else { fatalError("the drawing of \(look.name) is not \(file)") }
}

// MARK: the files

func png(_ rep: NSBitmapImageRep) -> Data { rep.representation(using: .png, properties: [:])! }

/// An .ico file: a directory of pictures, each of them a PNG.
func ico(_ look: Look) -> Data { ico([16, 20, 24, 30, 32, 36, 40, 48, 60, 64, 72, 80, 96, 256]) { icon($0, look) } }
func ico(_ sizes: [Int], _ draw: (Int) -> NSBitmapImageRep) -> Data {
    let pictures = sizes.map { png(draw($0)) }
    var file = Data()
    func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
    append(UInt16(0)); append(UInt16(1)); append(UInt16(sizes.count))
    var offset = 6 + 16 * sizes.count
    for (size, picture) in zip(sizes, pictures) {
        file.append(UInt8(size == 256 ? 0 : size)); file.append(UInt8(size == 256 ? 0 : size)); file.append(0); file.append(0)
        append(UInt16(1)); append(UInt16(32)); append(UInt32(picture.count)); append(UInt32(offset))
        offset += picture.count
    }
    for picture in pictures { file.append(picture) }
    return file
}
let assets = root.appendingPathComponent("Windows/DUX/Assets")
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
for (look, name) in [(light, "dux-light.ico"), (dark, "dux-dark.ico"), (both, "DUX.ico")] {
    let file = ico(look)
    try file.write(to: assets.appendingPathComponent(name))
    print("written: Windows/DUX/Assets/\(name) (\(file.count) bytes)")
}

/// A database file as Explorer shows it when dux opens it: a sheet of paper with its corner folded, as Windows
/// draws documents, and the icon on it: the one for a light surface, the sheet being white.
func document(_ pixels: Int) -> NSBitmapImageRep {
    bitmap(pixels) { context in
        let unit = CGFloat(pixels) / 32
        let line = max(1, (unit * 0.5).rounded())
        // (On whole pixels, so that the outline is sharp at 16.)
        let left = (unit * 5).rounded() + line / 2, right = (unit * 27).rounded() - line / 2, bottom = (unit * 1).rounded() + line / 2, top = (unit * 31).rounded() - line / 2
        let fold = (unit * 8).rounded()
        let sheet = CGMutablePath()
        sheet.move(to: CGPoint(x: left, y: bottom))
        sheet.addLine(to: CGPoint(x: right, y: bottom))
        sheet.addLine(to: CGPoint(x: right, y: top - fold))
        sheet.addLine(to: CGPoint(x: right - fold, y: top))
        sheet.addLine(to: CGPoint(x: left, y: top))
        sheet.closeSubpath()
        let corner = CGMutablePath()
        corner.move(to: CGPoint(x: right - fold, y: top))
        corner.addLine(to: CGPoint(x: right - fold, y: top - fold))
        corner.addLine(to: CGPoint(x: right, y: top - fold))
        corner.closeSubpath()
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(sheet)
        context.fillPath()
        context.setFillColor(CGColor(gray: 0.9, alpha: 1))
        context.addPath(corner)
        context.fillPath()
        context.setStrokeColor(CGColor(gray: 0.55, alpha: 1))
        context.setLineWidth(line)
        context.addPath(sheet)
        context.strokePath()
        context.addPath(corner)
        context.strokePath()
        let side = Int((unit * 16).rounded())
        if let disc = icon(side, light).cgImage {
            context.draw(disc, in: CGRect(x: ((CGFloat(pixels) - CGFloat(side)) / 2).rounded(), y: (unit * 5).rounded(), width: CGFloat(side), height: CGFloat(side)))
        }
    }
}
do {
    let file = ico([16, 20, 24, 32, 40, 48, 64, 256], document)
    try file.write(to: assets.appendingPathComponent("Document.ico"))
    print("written: Windows/DUX/Assets/Document.ico (\(file.count) bytes)")
}

// MARK: the sheets, to look at

guard CommandLine.arguments.count > 1 else { exit(0) }
let folder = URL(fileURLWithPath: CommandLine.arguments[1])
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
let surfaces: [(String, CGColor)] = [("white", CGColor(gray: 1, alpha: 1)), ("light grey", CGColor(gray: 0.953, alpha: 1)),
                                     ("dark grey", CGColor(gray: 0.125, alpha: 1)), ("black", CGColor(gray: 0, alpha: 1))]
let looks = [light, dark, both, bothYellow]
func label(_ text: String, at point: CGPoint, on surface: CGColor) {
    let bright = (surface.components?.first ?? 0) > 0.5
    NSString(string: text).draw(at: point, withAttributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: bright ? NSColor.black : NSColor.white])
}
func sheet(width: Int, height: Int, _ draw: (CGContext) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: width, height: height)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(NSGraphicsContext.current!.cgContext)
    NSGraphicsContext.restoreGraphicsState()
    return png(rep)
}
/// A picture of the icon as it is, pixel for pixel, `times` enlarged.
func place(_ rep: NSBitmapImageRep, at point: CGPoint, times: CGFloat, in context: CGContext) {
    context.saveGState()
    context.interpolationQuality = .none
    context.draw(rep.cgImage!, in: CGRect(x: point.x, y: point.y, width: CGFloat(rep.pixelsWide) * times, height: CGFloat(rep.pixelsHigh) * times))
    context.restoreGState()
}

// All of them at the sizes of the title bar, the taskbar, Explorer and the Start menu, on four surfaces.
let shown = [16, 24, 32, 48, 256]
let cellWidth = 470, cellHeight = 300
try sheet(width: cellWidth * surfaces.count, height: cellHeight * looks.count) { context in
    for (column, surface) in surfaces.enumerated() {
        for (row, look) in looks.enumerated() {
            let origin = CGPoint(x: column * cellWidth, y: (looks.count - 1 - row) * cellHeight)
            context.setFillColor(surface.1)
            context.fill(CGRect(x: origin.x, y: origin.y, width: CGFloat(cellWidth), height: CGFloat(cellHeight)))
            label("\(look.name) on \(surface.0)", at: CGPoint(x: origin.x + 12, y: origin.y + CGFloat(cellHeight) - 20), on: surface.1)
            var x = origin.x + 16
            for size in shown {
                place(icon(size, look), at: CGPoint(x: x, y: origin.y + 14), times: 1, in: context)
                x += CGFloat(size) + 18
            }
        }
    }
}.write(to: folder.appendingPathComponent("icons-sheet.png"))

// The small sizes eight times enlarged, on the light and the dark grey.
let small = [16, 20, 24, 32]
let zoom: CGFloat = 8
let zoomWidth = small.reduce(24) { $0 + Int(CGFloat($1) * zoom) + 24 }, zoomHeight = Int(32 * zoom) + 48
try sheet(width: zoomWidth * 2, height: zoomHeight * looks.count) { context in
    for (column, surface) in [surfaces[1], surfaces[2]].enumerated() {
        for (row, look) in looks.enumerated() {
            let origin = CGPoint(x: column * zoomWidth, y: (looks.count - 1 - row) * zoomHeight)
            context.setFillColor(surface.1)
            context.fill(CGRect(x: origin.x, y: origin.y, width: CGFloat(zoomWidth), height: CGFloat(zoomHeight)))
            label("\(look.name) on \(surface.0): 16, 20, 24, 32 pixels, eight times enlarged", at: CGPoint(x: origin.x + 12, y: origin.y + CGFloat(zoomHeight) - 20), on: surface.1)
            var x = origin.x + 24
            for size in small {
                place(icon(size, look), at: CGPoint(x: x, y: origin.y + 14), times: zoom, in: context)
                x += CGFloat(size) * zoom + 24
            }
        }
    }
}.write(to: folder.appendingPathComponent("icons-zoom.png"))
print("written: \(folder.path)/icons-sheet.png, icons-zoom.png")
