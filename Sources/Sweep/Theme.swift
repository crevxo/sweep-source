import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case smartCare, cleanup, performance, applications, duplicates, largeFiles, spaceLens, activity

    /// The five scanning sections; My Activity sits on its own at the foot of the sidebar.
    static var scanSections: [Section] { [.smartCare, .cleanup, .performance, .applications, .duplicates, .largeFiles, .spaceLens] }

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smartCare:    return "Smart Care"
        case .cleanup:      return "Cleanup"
        case .performance:  return "Performance"
        case .duplicates:   return "Duplicates"
        case .applications: return "Applications"
        case .largeFiles:   return "My Clutter"
        case .spaceLens:    return "Space Lens"
        case .activity:     return "My Activity"
        }
    }

    var icon: String {
        switch self {
        case .smartCare:    return "sparkles"
        case .cleanup:      return "bubbles.and.sparkles.fill"
        case .performance:  return "bolt.fill"
        case .duplicates:   return "square.on.square"
        case .applications: return "square.grid.2x2.fill"
        case .largeFiles:   return "folder.fill"
        case .spaceLens:    return "chart.pie.fill"
        case .activity:     return "chart.line.uptrend.xyaxis"
        }
    }

    var headline: String {
        switch self {
        case .smartCare:    return "Smart Care"
        case .cleanup:      return "Junk Cleanup"
        case .performance:  return "Performance"
        case .duplicates:   return "Duplicates"
        case .applications: return "Applications"
        case .largeFiles:   return "My Clutter"
        case .spaceLens:    return "Space Lens"
        case .activity:     return "My Activity"
        }
    }

    var blurb: String {
        switch self {
        case .smartCare:    return "Checks junk, leftovers, startup items, duplicates and big files in one pass."
        case .cleanup:      return "Caches, logs and build leftovers you will never miss."
        case .performance:  return "Stop things you never asked for from launching behind your back."
        case .duplicates:   return "The same file saved four times, found and matched byte for byte."
        case .applications: return "See which apps are biggest, and remove them cleanly."
        case .largeFiles:   return "The huge, forgotten files sitting in your home folder."
        case .spaceLens:    return "Walk your drive folder by folder and see where it all went."
        case .activity:     return "Everything Sweep has cleared for you, and how your Mac is doing right now."
        }
    }

    /// Background gradient for the whole window.
    var gradient: [Color] {
        switch self {
        case .smartCare:
            return [Color(hex: 0x461F92), Color(hex: 0x6126AC), Color(hex: 0x240F55)]
        case .cleanup:
            return [Color(hex: 0x0E5F2E), Color(hex: 0x1B8A3A), Color(hex: 0x07331A)]
        case .performance:
            return [Color(hex: 0x7A3410), Color(hex: 0xC2410C), Color(hex: 0x3D1A06)]
        case .duplicates:
            return [Color(hex: 0x7A1032), Color(hex: 0xC0234E), Color(hex: 0x3D0819)]
        case .applications:
            return [Color(hex: 0x123A78), Color(hex: 0x1E5FB0), Color(hex: 0x0A1F44)]
        case .largeFiles:
            return [Color(hex: 0x6E6318), Color(hex: 0xB5A62B), Color(hex: 0x302B08)]
        case .spaceLens:
            return [Color(hex: 0x0B4F55), Color(hex: 0x11838C), Color(hex: 0x052A2E)]
        case .activity:
            return [Color(hex: 0x1E1B4B), Color(hex: 0x312A7A), Color(hex: 0x0F0D2B)]
        }
    }

    /// Bright accent used for buttons, glows and highlights.
    var accent: Color {
        switch self {
        case .smartCare:    return Color(hex: 0xA96BFF)
        case .cleanup:      return Color(hex: 0x39D96B)
        case .performance:  return Color(hex: 0xFF7A3D)
        case .duplicates:   return Color(hex: 0xFF6B8F)
        case .applications: return Color(hex: 0x4FA3FF)
        case .largeFiles:   return Color(hex: 0xF2E06B)
        case .spaceLens:    return Color(hex: 0x35D6DE)
        case .activity:     return Color(hex: 0x8B7BFF)
        }
    }
}

extension Color {
    /// How vivid the whole app reads. Every colour in Sweep is defined through `init(hex:)`,
    /// so this single number lifts all of them together rather than needing two dozen hexes
    /// retuned by hand. 1.0 is the raw value; higher is more saturated.
    static let vividness: Double = 1.14

    init(hex: UInt32) {
        let red   = Double((hex >> 16) & 0xFF) / 255
        let green = Double((hex >>  8) & 0xFF) / 255
        let blue  = Double( hex        & 0xFF) / 255

        // Saturation is lifted in HSB so hue and brightness stay exactly where they were.
        // Scaling the RGB channels directly would darken and shift the colour instead.
        let maximum = max(red, green, blue)
        let minimum = min(red, green, blue)
        let delta = maximum - minimum

        guard delta > 0, maximum > 0 else {
            self.init(.sRGB, red: red, green: green, blue: blue, opacity: 1)
            return
        }

        let saturation = min(1, (delta / maximum) * Color.vividness)
        // Rebuild the channels around the untouched brightness and hue.
        let floor = maximum * (1 - saturation)
        let scale = delta > 0 ? (maximum - floor) / delta : 0

        self.init(
            .sRGB,
            red:   floor + (red   - minimum) * scale,
            green: floor + (green - minimum) * scale,
            blue:  floor + (blue  - minimum) * scale,
            opacity: 1
        )
    }
}

/// The one glass surface behind every card, pill and panel, so the whole interface is cut from
/// the same material. Liquid Glass on macOS 26 and later; earlier systems get a frosted look.
struct GlassSurface<S: InsettableShape>: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let shape: S
    var tint: Color?
    /// Reacts to the pointer and to presses. For controls, not for cards.
    var interactive = false

    func body(content: Content) -> some View {
        if reduceTransparency {
            content
                .background(tint ?? Color(white: interactive ? 0.26 : 0.16))
                .background(Color(white: 0.16))
                .clipShape(shape)
                .overlay(shape.strokeBorder(.white.opacity(0.24), lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content
                .clipShape(shape)
                .glassEffect(.regular.tint(tint ?? .white.opacity(0.03)).interactive(interactive), in: shape)
        } else {
            content
                .background(tint ?? .white.opacity(interactive ? 0.14 : 0.08))
                .overlay(shape.strokeBorder(.white.opacity(interactive ? 0.22 : 0.12), lineWidth: 1))
                .clipShape(shape)
        }
    }
}

private struct PillHover: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    func body(content: Content) -> some View {
        let active = enabled && hovering
        content
            .overlay {
                Capsule().fill(.white.opacity(active ? 0.10 : 0))
                    .overlay(Capsule().strokeBorder(.white.opacity(active ? 0.26 : 0), lineWidth: 1))
                    .allowsHitTesting(false)
            }
            .offset(y: active && !reduceMotion ? -1 : 0)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: active)
            // Keep the hit area stationary as the button lifts.
            .contentShape(Capsule())
            .onHover { hovering = $0 }
    }
}

/// Every button with a plain title. Buttons with a label of their own use `glassPill`.
struct GlassButton: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .glassPill(tint)
            .opacity(isEnabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)
    }
}

extension View {
    func glassCard(_ radius: CGFloat = 14, tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: RoundedRectangle(cornerRadius: radius, style: .continuous), tint: tint))
    }

    /// For alerts floating over the desktop. The system drops the tint from Liquid Glass in
    /// any window that is not active, and these never are, so the colour is painted over the
    /// glass instead. Earlier systems have no glass to blur what is behind, so it is solid.
    @ViewBuilder
    func glassPanel(_ radius: CGFloat, color: Color) -> some View {
        if #available(macOS 26.0, *) {
            background(color.opacity(0.85)).glassCard(radius)
        } else {
            glassCard(radius, tint: color)
        }
    }

    /// The main button in a `glassPanel`, painted for the same reason.
    func glassPanelPill(_ color: Color) -> some View {
        background(color.opacity(0.9)).glassPill()
    }

    /// The shape of every button. A colour marks the main action; the rest stay clear.
    func glassPill(_ tint: Color? = nil) -> some View {
        modifier(GlassSurface(shape: Capsule(), tint: tint?.opacity(0.55), interactive: true))
            .modifier(PillHover())
    }

    /// For long lists of glass rows. Without a container every row is its own glass layer
    /// sampling the backdrop separately; inside one they render as a single pass.
    @ViewBuilder
    func glassGroup(spacing: CGFloat = 8) -> some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { self }
        } else {
            self
        }
    }
}

func formatBytes(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
    f.allowsNonnumericFormatting = false   // otherwise zero renders as "Zero KB"
    return f.string(fromByteCount: max(0, bytes))
}
