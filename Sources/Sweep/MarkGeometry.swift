import CoreGraphics

/// The shape of Sweep's mark, in a 0...1 square, as numbers only. The app icon
/// (Tools/makeicon.swift, which build.sh runs with this file prepended) and the menu bar
/// icon (SweepMark.swift) both read it, so the two cannot drift apart.
///
/// Three blades share one origin and lean on the diagonal. `topTip` and its mirror across
/// that diagonal are the outer blades; `frontTip` sits on the diagonal. `bow` bends a blade
/// sideways and `belly` is how far its far edge swells, both as a share of the blade's length.
enum MarkGeometry {
    static let origin = CGPoint(x: 0.235, y: 0.235)
    static let topTip = CGPoint(x: 0.455, y: 0.825)
    static let frontTip = CGPoint(x: 0.685, y: 0.685)
    static let outerBlade: (bow: CGFloat, belly: CGFloat) = (0.26, -0.48)
    static let frontBlade: (bow: CGFloat, belly: CGFloat) = (0.25, -0.50)
}
