import AppKit

/// The menu bar version of Sweep's mark: the app icon's blades as one flat shape, with a thin
/// gap around the front blade because a single colour has no shading to separate them.
/// A template image, so macOS tints it for light and dark menu bars.
enum SweepMark {
    static let menuBarImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            let s = rect.width
            func blade(to tip: CGPoint, bow: CGFloat, belly: CGFloat) -> NSBezierPath {
                let origin = CGPoint(x: s * 0.08, y: s * 0.08)
                let dx = tip.x - origin.x, dy = tip.y - origin.y
                let middle = CGPoint(x: origin.x + dx * 0.5, y: origin.y + dy * 0.5)
                let upper = CGPoint(x: middle.x - dy * bow, y: middle.y + dx * bow)
                let lower = CGPoint(x: middle.x - dy * (bow + belly), y: middle.y + dx * (bow + belly))
                let path = NSBezierPath()
                path.move(to: origin)
                path.curve(to: tip, controlPoint1: upper, controlPoint2: upper)
                path.curve(to: origin, controlPoint1: lower, controlPoint2: lower)
                path.close()
                return path
            }
            let top = CGPoint(x: s * 0.38, y: s * 0.96)
            NSColor.black.setFill()
            blade(to: top, bow: 0.26, belly: -0.48).fill()
            blade(to: CGPoint(x: top.y, y: top.x), bow: -0.26, belly: 0.48).fill()

            let front = blade(to: CGPoint(x: s * 0.72, y: s * 0.72), bow: 0.25, belly: -0.50)
            NSGraphicsContext.current?.compositingOperation = .clear
            front.lineWidth = s * 0.075
            front.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            front.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
