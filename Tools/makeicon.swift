import AppKit

/// Flat single-colour mark: one glyph on one background, no gradient, no glow.
/// Small sizes are where a Mac icon actually lives, and detail disappears there.
func render(size: CGFloat) -> NSImage {
    let image = NSImage(size: NSSize(width: size, height: size))
    image.lockFocus()

    let rect = NSRect(x: 0, y: 0, width: size, height: size)
    let radius = size * 0.2237   // Apple's squircle ratio
    NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).addClip()

    NSColor(srgbRed: 0.42, green: 0.24, blue: 0.90, alpha: 1).setFill()
    rect.fill()

    let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .semibold)
    guard let symbol = NSImage(systemSymbolName: "sparkles", accessibilityDescription: nil)?
        .withSymbolConfiguration(config) else {
        image.unlockFocus()
        return image
    }

    // Recolour the symbol to solid white by masking, since SF Symbols draw in their own colour.
    let white = NSImage(size: symbol.size)
    white.lockFocus()
    NSColor.white.set()
    NSRect(origin: .zero, size: symbol.size).fill(using: .sourceOver)
    symbol.draw(at: .zero, from: .zero, operation: .destinationIn, fraction: 1)
    white.unlockFocus()

    let target = NSRect(
        x: (size - symbol.size.width) / 2,
        y: (size - symbol.size.height) / 2,
        width: symbol.size.width,
        height: symbol.size.height
    )

    // Glow first, as a soft halo behind the mark. The background itself stays flat —
    // this is light coming off the glyph, not a gradient.
    NSGraphicsContext.saveGraphicsState()
    let glow = NSShadow()
    glow.shadowColor = NSColor(srgbRed: 0.85, green: 0.75, blue: 1, alpha: 0.85)
    glow.shadowBlurRadius = size * 0.11
    glow.shadowOffset = .zero
    glow.set()
    white.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)
    NSGraphicsContext.restoreGraphicsState()

    // Then the mark itself, crisply on top of its own halo.
    white.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1)

    image.unlockFocus()
    return image
}

let out = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "./Sweep.iconset"
try? FileManager.default.createDirectory(atPath: out, withIntermediateDirectories: true)

let sizes: [(Int, String)] = [
    (16, "icon_16x16"), (32, "icon_16x16@2x"), (32, "icon_32x32"), (64, "icon_32x32@2x"),
    (128, "icon_128x128"), (256, "icon_128x128@2x"), (256, "icon_256x256"),
    (512, "icon_256x256@2x"), (512, "icon_512x512"), (1024, "icon_512x512@2x")
]

for (px, name) in sizes {
    let image = render(size: CGFloat(px))
    guard let tiff = image.tiffRepresentation,
          let rep = NSBitmapImageRep(data: tiff),
          let png = rep.representation(using: .png, properties: [:]) else { continue }
    try? png.write(to: URL(fileURLWithPath: "\(out)/\(name).png"))
}
print("icon written to \(out)")
