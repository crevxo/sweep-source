import AppKit

/// The menu bar version of Sweep's mark: the app icon's exact blades, scaled to fill the space.
/// The icon's three colours become three opacities, and a thin gap keeps the front blade crisp.
/// A template image, so macOS tints it for light and dark menu bars.
enum SweepMark {
    static let menuBarImage: NSImage = {
        let g = MarkGeometry.self
        func blade(_ tip: CGPoint, bow: CGFloat, belly: CGFloat) -> NSBezierPath {
            let dx = tip.x - g.origin.x, dy = tip.y - g.origin.y
            let middle = CGPoint(x: g.origin.x + dx * 0.5, y: g.origin.y + dy * 0.5)
            let path = NSBezierPath()
            path.move(to: g.origin)
            path.curve(to: tip, controlPoint: CGPoint(x: middle.x - dy * bow, y: middle.y + dx * bow))
            path.curve(to: g.origin, controlPoint: CGPoint(x: middle.x - dy * (bow + belly), y: middle.y + dx * (bow + belly)))
            path.close()
            return path
        }
        // Built in the icon's own space, then fitted to the image from the blades' real extent.
        // The second outer blade is the first mirrored across the diagonal.
        let outer = [blade(g.topTip, bow: g.outerBlade.bow, belly: g.outerBlade.belly),
                     blade(CGPoint(x: g.topTip.y, y: g.topTip.x), bow: -g.outerBlade.bow, belly: -g.outerBlade.belly)]
        let front = blade(g.frontTip, bow: g.frontBlade.bow, belly: g.frontBlade.belly)
        let extent = outer.reduce(front.bounds) { $0.union($1.bounds) }

        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { rect in
            var fit = AffineTransform(translationByX: rect.midX, byY: rect.midY)
            fit.scale(min(rect.width / extent.width, rect.height / extent.height))
            fit.translate(x: -extent.midX, y: -extent.midY)
            func fitted(_ path: NSBezierPath) -> NSBezierPath {
                let copy = path.copy() as! NSBezierPath
                copy.transform(using: fit)
                return copy
            }

            NSColor.black.withAlphaComponent(0.5).setFill()
            fitted(outer[0]).fill()
            NSColor.black.withAlphaComponent(0.75).setFill()
            fitted(outer[1]).fill()

            let frontBlade = fitted(front)
            NSGraphicsContext.current?.compositingOperation = .clear
            frontBlade.lineWidth = rect.width * 0.06
            frontBlade.stroke()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            frontBlade.fill()
            return true
        }
        image.isTemplate = true
        return image
    }()
}
