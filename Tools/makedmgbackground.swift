import AppKit

/// The installer window's background: white into the faintest lavender, one soft Smart Care
/// glow, a hairline arrow from the app to Applications, and one quiet line. Kept light because
/// Finder draws icon labels in black. Finder draws the two icons on top at the positions
/// Tools/make-dmg.sh sets.
/// Usage: swift Tools/makedmgbackground.swift <out.png> <scale>
let size = CGSize(width: 640, height: 400)
func up(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x, y: size.height - p.y) }   // Finder counts from the top
func c(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: a)
}

let args = CommandLine.arguments
let scale = CGFloat(Double(args[2]) ?? 1)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = size
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
let cg = NSGraphicsContext.current!.cgContext

NSGradient(colors: [c(0xFFFFFF), c(0xF3ECFB)])!.draw(in: CGRect(origin: .zero, size: size), angle: -90)
let middle = up(CGPoint(x: 320, y: 200))
NSGradient(colors: [c(0xC65CFF, 0.10), c(0xC65CFF, 0)])!.draw(fromCenter: middle, radius: 0, toCenter: middle, radius: 330, options: [])

// Between the icons, which sit at (170, 190) and (470, 190).
let start = up(CGPoint(x: 250, y: 186)), end = up(CGPoint(x: 392, y: 186)), bend = up(CGPoint(x: 321, y: 160))
cg.setStrokeColor(c(0x7B1FA2, 0.55).cgColor); cg.setLineWidth(1.5); cg.setLineCap(.round); cg.setLineJoin(.round)
cg.move(to: start); cg.addQuadCurve(to: end, control: bend); cg.strokePath()
let angle = atan2(end.y - bend.y, end.x - bend.x)
for side in [-1.0, 1.0] {
    let a = angle + .pi + side * 0.55
    cg.move(to: end); cg.addLine(to: CGPoint(x: end.x + cos(a) * 9, y: end.y + sin(a) * 9))
}
cg.strokePath()

// At the top: Finder's path and status bars, when someone has them on, cover the bottom.
let text = NSAttributedString(string: "Drag Sweep into Applications", attributes: [
    .font: NSFont.systemFont(ofSize: 14, weight: .medium), .foregroundColor: c(0x3A0F5C, 0.72), .kern: 0.2])
text.draw(at: CGPoint(x: (size.width - text.size().width) / 2, y: size.height - 70))

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
