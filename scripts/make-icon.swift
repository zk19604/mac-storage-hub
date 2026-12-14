// Draws the StorageHub app icon (grid sheet: paper, hairline grid, ink capacity bars, red asterisk).
// Usage: swift scripts/make-icon.swift <output .appiconset folder>
import AppKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
func color(_ hex: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
}

func draw(_ px: Int) -> Data {
    let s = CGFloat(px)
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    // macOS icon grid: content inset ~10% with a continuous-corner square.
    let inset = s * 0.1, side = s - inset * 2
    let rect = CGRect(x: inset, y: inset, width: side, height: side)
    let shape = NSBezierPath(roundedRect: rect, xRadius: side * 0.225, yRadius: side * 0.225)
    color(0xE6E6E3).setFill(); shape.fill()
    ctx.saveGState(); shape.addClip()
    // Hairline grid.
    color(0xB9B9B5).setStroke()
    let cells = 6
    for i in 1..<cells {
        let t = inset + side * CGFloat(i) / CGFloat(cells)
        let v = NSBezierPath(); v.move(to: CGPoint(x: t, y: inset)); v.line(to: CGPoint(x: t, y: inset + side)); v.lineWidth = max(1, s / 512); v.stroke()
        let h = NSBezierPath(); h.move(to: CGPoint(x: inset, y: t)); h.line(to: CGPoint(x: inset + side, y: t)); h.lineWidth = max(1, s / 512); h.stroke()
    }
    // Three capacity bars, the last nearly full.
    let barX = inset + side * 0.16, barW = side * 0.68, barH = side * 0.1
    let fills: [CGFloat] = [0.38, 0.62, 0.9]
    for (i, f) in fills.enumerated() {
        let y = inset + side * (0.22 + CGFloat(i) * 0.17)
        let track = NSBezierPath(rect: CGRect(x: barX, y: y, width: barW, height: barH))
        color(0x111111).setStroke(); track.lineWidth = max(1, s / 200); track.stroke()
        color(0x111111).setFill(); NSBezierPath(rect: CGRect(x: barX, y: y, width: barW * f, height: barH)).fill()
    }
    // Red asterisk, top right.
    let star = NSString(string: "✱")
    let font = NSFont.systemFont(ofSize: side * 0.26, weight: .black)
    star.draw(at: CGPoint(x: inset + side * 0.64, y: inset + side * 0.7), withAttributes: [.font: font, .foregroundColor: color(0xE5412D)])
    ctx.restoreGState()
    color(0x111111).setStroke(); shape.lineWidth = max(1, s / 256); shape.stroke()
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for base in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(base)x\(base)\(scale == 2 ? "@2x" : "").png"
        try! draw(base * scale).write(to: out.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(base)x\(base)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["version": 1, "author": "xcode"]]
try! JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: out.appendingPathComponent("Contents.json"))
