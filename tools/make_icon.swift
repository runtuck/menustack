// Draws MenuStack's app icon: swift tools/make_icon.swift Source/icon.png
// A signal-yellow tile, a black menu bar across the top and a white list dropping down from it.

import AppKit

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "icon.png"
let size: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                           bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let ctx = NSGraphicsContext.current!.cgContext
ctx.translateBy(x: 0, y: size); ctx.scaleBy(x: 1, y: -1) // top-left origin

func rgb(_ hex: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}
func rounded(_ r: CGRect, _ radius: CGFloat) -> NSBezierPath { NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius) }

// Tile (macOS icon grid: 824 px tile inside 1024 canvas)
let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: rgb(0x000000, 0.28).cgColor)
rgb(0xFFD60A).setFill(); rounded(tile, 185).fill()
ctx.restoreGState()
ctx.saveGState()
rounded(tile, 185).addClip()
NSGradient(colors: [rgb(0xFFE14D), rgb(0xFFC800)])!.draw(in: tile, angle: -90)

// Menu bar
let bar = CGRect(x: 100, y: 205, width: 824, height: 92)
rgb(0x111111).setFill(); NSBezierPath(rect: bar).fill()
for (i, w) in [44.0, 44.0, 44.0].enumerated() {
    rgb(0xFFFFFF, 0.55).setFill()
    NSBezierPath(ovalIn: CGRect(x: 600 + Double(i) * 80, y: 251 - w / 2, width: w * 0.62, height: w * 0.62).offsetBy(dx: 0, dy: w * 0.19)).fill()
}
// The MenuStack item, highlighted
rgb(0xFFD60A).setFill(); rounded(CGRect(x: 460, y: 220, width: 100, height: 62), 16).fill()
rgb(0x111111).setFill()
for i in 0..<3 { rounded(CGRect(x: 485, y: 232 + Double(i) * 15, width: 50, height: 8), 4).fill() }
ctx.restoreGState()

// Dropped list
let card = CGRect(x: 250, y: 330, width: 520, height: 520)
ctx.saveGState()
ctx.setShadow(offset: CGSize(width: 0, height: -18), blur: 40, color: rgb(0x6B4E00, 0.35).cgColor)
rgb(0xFFFFFF).setFill(); rounded(card, 64).fill()
ctx.restoreGState()
let rowColors: [UInt32] = [0xFF5A36, 0x2E7DF6, 0x1DB954, 0xA25BF5]
for i in 0..<4 {
    let y = 370 + Double(i) * 116
    if i == 0 {
        rgb(0x111111).setFill(); rounded(CGRect(x: 280, y: y, width: 460, height: 96), 28).fill()
    }
    rgb(rowColors[i]).setFill(); rounded(CGRect(x: 306, y: y + 22, width: 52, height: 52), 15).fill()
    (i == 0 ? rgb(0xFFFFFF) : rgb(0x1A1A1A, 0.82)).setFill()
    rounded(CGRect(x: 384, y: y + 30, width: [210, 250, 180, 230][i], height: 18), 9).fill()
    (i == 0 ? rgb(0xFFFFFF, 0.55) : rgb(0x1A1A1A, 0.3)).setFill()
    rounded(CGRect(x: 384, y: y + 58, width: [140, 120, 160, 100][i], height: 12), 6).fill()
}

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out)")
