import AppKit

/// The menu bar version of Sweep's mark: the app icon's exact blades, zoomed to fill the space.
/// The icon's three colours become three opacities, and a thin gap keeps the front blade crisp.
/// A template image, so macOS tints it for light and dark menu bars.
enum SweepMark {
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            // These numbers are the icon's, from Tools/makeicon.swift, in its 0...1 space.
            // The low and span frame the blades' full width, curves included.
            let low: CGFloat = 0.185, span: CGFloat = 0.65
            func place(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: (x - low) / span * rect.width, y: (y - low) / span * rect.height)
            }
            func blade(_ tip: CGPoint, bow: CGFloat, belly: CGFloat) -> NSBezierPath {
                let origin = place(0.235, 0.235)
                let dx = tip.x - origin.x, dy = tip.y - origin.y
                let middle = CGPoint(x: origin.x + dx * 0.5, y: origin.y + dy * 0.5)
                let path = NSBezierPath()
                path.move(to: origin)
                path.curve(to: tip, controlPoint: CGPoint(x: middle.x - dy * bow, y: middle.y + dx * bow))
                path.curve(to: origin, controlPoint: CGPoint(x: middle.x - dy * (bow + belly), y: middle.y + dx * (bow + belly)))
                path.close()
                return path
            }
            NSColor.black.withAlphaComponent(0.5).setFill()
            blade(place(0.455, 0.825), bow: 0.26, belly: -0.48).fill()
            NSColor.black.withAlphaComponent(0.75).setFill()
            blade(place(0.825, 0.455), bow: -0.26, belly: 0.48).fill()

            let front = blade(place(0.685, 0.685), bow: 0.25, belly: -0.50)
            NSGraphicsContext.current?.compositingOperation = .clear
            front.lineWidth = rect.width * 0.06
            front.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            front.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
