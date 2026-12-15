// Makes the icon of DUX for Windows from DuckDB's official icon file, drawn as it is (not redrawn, not
// recoloured, no effect on it): Windows/DUX/Assets/DUX.ico (16 to 256 pixels) and DUX.png (64 pixels, for
// the window's title bar). Run on a Mac, from the checkout:  swift scripts/make-windows-icon.swift
// The icon is the yellow disc (ThirdParty/logo/DuckDB_icon-darkmode.svg; see the README beside it), on nothing.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("ThirdParty/logo/DuckDB_icon-darkmode.svg")
guard let image = NSImage(contentsOf: source) else { fatalError("no icon at \(source.path)") }

func png(_ pixels: Int) -> Data {
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8, samplesPerPixel: 4,
                                  hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    bitmap.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    NSGraphicsContext.current?.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels), from: .zero, operation: .copy, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()
    return bitmap.representation(using: .png, properties: [:])!
}

// An .ico file: a directory of pictures, each of them a PNG.
let sizes = [16, 20, 24, 32, 40, 48, 64, 256]
let pictures = sizes.map(png)
var ico = Data()
func append<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { ico.append(contentsOf: $0) } }
append(UInt16(0)); append(UInt16(1)); append(UInt16(sizes.count))
var offset = 6 + 16 * sizes.count
for (size, picture) in zip(sizes, pictures) {
    ico.append(UInt8(size == 256 ? 0 : size)); ico.append(UInt8(size == 256 ? 0 : size)); ico.append(0); ico.append(0)
    append(UInt16(1)); append(UInt16(32)); append(UInt32(picture.count)); append(UInt32(offset))
    offset += picture.count
}
for picture in pictures { ico.append(picture) }
let assets = root.appendingPathComponent("Windows/DUX/Assets")
try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
try ico.write(to: assets.appendingPathComponent("DUX.ico"))
try png(64).write(to: assets.appendingPathComponent("DUX.png"))
print("written: \(assets.path)/DUX.ico (\(ico.count) bytes), DUX.png")
