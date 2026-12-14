import SwiftUI

/// A glass plate drawn by hand: a translucent tint whatever is behind shows through, a sheen
/// across the top, a rim that catches light on the upper-left edge and a soft inner glow.
/// Real Liquid Glass (`glassEffect`) draws far larger than its frame inside the transformed
/// hero artwork, so it is not used for plates that tilt, float or scale.
struct GlassPlate<S: InsettableShape>: View {
    let shape: S
    let accent: Color
    /// Multiplies the edge widths, so they keep their proportion to the plate.
    var scale: CGFloat = 1
    /// The soft inner glow is a blur, so small plates repeated down a list leave it out.
    var glows = true

    var body: some View {
        ZStack {
            shape
                .fill(
                    LinearGradient(
                        colors: [accent.opacity(0.62), accent.opacity(0.28)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )

            // Sheen: light falling on the top half of the glass.
            shape
                .fill(
                    LinearGradient(
                        colors: [.white.opacity(0.38), .white.opacity(0.06), .clear],
                        startPoint: .topLeading,
                        endPoint: .center
                    )
                )

            // Inner glow along the edges, so the plate reads as thick rather than flat.
            if glows {
                shape
                    .stroke(.white.opacity(0.28), lineWidth: 10 * scale)
                    .blur(radius: 7 * scale)
                    .clipShape(shape)
            }

            // Rim: bright where the light hits, fading round the far side.
            shape
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.9), .white.opacity(0.15), .white.opacity(0.45)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: max(1, 1.5 * scale)
                )
        }
    }
}

/// The round "all done" mark, in the same glass and lighting as the hero icons.
struct GlassCheckmark: View {
    let accent: Color
    let size: CGFloat
    /// False holds the tick small and hidden, for screens that spring it into place.
    var landed = true

    var body: some View {
        let scale = size / 190

        ZStack {
            GlassPlate(shape: Circle(), accent: accent, scale: scale)

            Image(systemName: "checkmark")
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(
                    LinearGradient(colors: [.white, .white.opacity(0.78)], startPoint: .top, endPoint: .bottom)
                )
                .shadow(color: .black.opacity(0.28), radius: 2 * scale, y: 2 * scale)
                .shadow(color: accent.opacity(0.9), radius: 14 * scale, y: 10 * scale)
                .scaleEffect(landed ? 1 : 0.4)
                .opacity(landed ? 1 : 0)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
