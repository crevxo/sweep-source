import AppKit

/// Sweep's mark: three blades sweeping out from one point, mirrored along the diagonal they
/// lean on, in the app's Smart Care colours. The shape lives in Sources/Sweep/MarkGeometry.swift,
/// which build.sh prepends to this file, so run it through build.sh rather than on its own.
/// Sources/Sweep/SweepMark.swift is the flat menu bar version of the same shape.
func c(_ h: UInt32) -> NSColor {
    NSColor(srgbRed: CGFloat(h >> 16 & 255) / 255, green: CGFloat(h >> 8 & 255) / 255, blue: CGFloat(h & 255) / 255, alpha: 1)
}

struct Palette {
    var bgTop: NSColor, bgBottom: NSColor, glow: NSColor
    var blades: [(NSColor, NSColor)]   // light end, dark end, darkest tone first
}

let smartCare = Palette(bgTop: c(0x8A2BC2), bgBottom: c(0x2E0B4C), glow: c(0xC65CFF),
    blades: [(c(0xB46BF0), c(0x6A2AA8)), (c(0xE0B4FF), c(0xA056E0)), (c(0xFFFFFF), c(0xE6CCFF))])

func bladePath(_ o: CGPoint, _ e: CGPoint, bow: CGFloat, belly: CGFloat) -> CGPath {
    let dx = e.x - o.x, dy = e.y - o.y, n = CGPoint(x: -dy, y: dx)
    let a = CGPoint(x: o.x + dx * 0.5 + n.x * bow, y: o.y + dy * 0.5 + n.y * bow)
    let b = CGPoint(x: o.x + dx * 0.5 + n.x * (bow + belly), y: o.y + dy * 0.5 + n.y * (bow + belly))
    let p = CGMutablePath(); p.move(to: o)
    p.addQuadCurve(to: e, control: a); p.addQuadCurve(to: o, control: b); p.closeSubpath()
    return p
}

func draw(_ pal: Palette, _ ctx: CGContext, size s: CGFloat) {
    let inset = s * 0.09, side = s - inset * 2
    let rect = CGRect(x: inset, y: inset, width: side, height: side)
    let tile = CGPath(roundedRect: rect, cornerWidth: side * 0.2237, cornerHeight: side * 0.2237, transform: nil)
    let space = CGColorSpaceCreateDeviceRGB()
    func grad(_ a: NSColor, _ b: NSColor) -> CGGradient {
        CGGradient(colorsSpace: space, colors: [a.cgColor, b.cgColor] as CFArray, locations: [0, 1])!
    }

    // The tile sits on the desktop.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -s * 0.025), blur: s * 0.05, color: NSColor.black.withAlphaComponent(0.55).cgColor)
    ctx.addPath(tile); ctx.setFillColor(pal.bgBottom.cgColor); ctx.fillPath()
    ctx.restoreGState()

    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    ctx.drawLinearGradient(grad(pal.bgTop, pal.bgBottom), start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.minY), options: [])
    // Light pooled behind the mark.
    let center = CGPoint(x: s * 0.56, y: s * 0.56)
    ctx.drawRadialGradient(grad(pal.glow.withAlphaComponent(0.42), pal.glow.withAlphaComponent(0)),
                           startCenter: center, startRadius: 0, endCenter: center, endRadius: side * 0.62, options: [])

    // Blades, back to front, each throwing a shadow on the one behind it.
    // Mirrored across the diagonal the mark leans on: the two outer blades are exact
    // reflections of each other and the middle one is symmetrical about that line.
    func scaled(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x * s, y: p.y * s) }
    let g = MarkGeometry.self
    let o = scaled(g.origin)
    let topTip = scaled(g.topTip)
    let mirror = CGAffineTransform(a: 0, b: 1, c: 1, d: 0, tx: 0, ty: 0)
    let topPath = bladePath(o, topTip, bow: g.outerBlade.bow, belly: g.outerBlade.belly)
    let tips = [topTip, scaled(g.frontTip), CGPoint(x: topTip.y, y: topTip.x)]
    let paths: [CGPath] = [topPath,
                           bladePath(o, tips[1], bow: g.frontBlade.bow, belly: g.frontBlade.belly),
                           topPath.copy(using: [mirror])!]
    // Back to front, as (blade, tone): dark on top, lilac below, white in the middle.
    let order = [(0, 0), (2, 1), (1, 2)]
    for (i, tone) in order {
        let path = paths[i]
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: -s * 0.006, height: -s * 0.012), blur: s * 0.028, color: NSColor.black.withAlphaComponent(0.55).cgColor)
        ctx.addPath(path); ctx.setFillColor(pal.blades[tone].1.cgColor); ctx.fillPath()
        ctx.restoreGState()
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.drawLinearGradient(grad(pal.blades[tone].0, pal.blades[tone].1), start: tips[i], end: o, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        ctx.restoreGState()
        // A thin lit edge along the upper curve.
        ctx.saveGState()
        ctx.addPath(path); ctx.clip()
        ctx.addPath(path); ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.30).cgColor); ctx.setLineWidth(s * 0.006); ctx.strokePath()
        ctx.restoreGState()
    }

    // Glass: sheen across the top, then a light rim and a dark lower edge.
    ctx.drawLinearGradient(grad(NSColor.white.withAlphaComponent(0.13), NSColor.white.withAlphaComponent(0)),
                           start: CGPoint(x: 0, y: rect.maxY), end: CGPoint(x: 0, y: rect.midY + side * 0.1), options: [])
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile); ctx.clip()
    ctx.addPath(tile)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.20).cgColor); ctx.setLineWidth(s * 0.008); ctx.strokePath()
    ctx.restoreGState()
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "./Sweep.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

let sizes: [(Int, String)] = [
    (16, "icon_16x16"), (32, "icon_16x16@2x"), (32, "icon_32x32"), (64, "icon_32x32@2x"),
    (128, "icon_128x128"), (256, "icon_128x128@2x"), (256, "icon_256x256"),
    (512, "icon_256x256@2x"), (512, "icon_512x512"), (1024, "icon_512x512@2x")
]

for (px, name) in sizes {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    draw(smartCare, NSGraphicsContext.current!.cgContext, size: CGFloat(px))
    try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
print("icon written to \(out)")
