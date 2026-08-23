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
        case .smartCare:    return "Every check at once — junk, leftovers, startup items, duplicates and big files."
        case .cleanup:      return "Caches, logs and build leftovers you will never miss."
        case .performance:  return "Stop things you never asked for from launching behind your back."
        case .duplicates:   return "The same file saved four times, found and matched byte for byte."
        case .applications: return "See which apps are biggest, and remove them cleanly."
        case .largeFiles:   return "The huge, forgotten files sitting in your home folder."
        case .spaceLens:    return "Walk your drive folder by folder and see where it all went."
        case .activity:     return "Everything Sweep has cleared for you, and how your Mac is doing right now."
        }
    }

    var bullets: [(String, String)] {
        switch self {
        case .smartCare:
            return [("gearshape.fill", "Junk & Leftovers"), ("bolt.fill", "Startup & Duplicates"), ("shippingbox.fill", "Big Apps & Files")]
        case .cleanup:
            return [("trash.fill", "System Junk"), ("hammer.fill", "Developer Junk"), ("trash.slash.fill", "Trash Bins")]
        case .performance:
            return [("power", "Login Items"), ("gearshape.2.fill", "Background Items"), ("wrench.and.screwdriver.fill", "Maintenance")]
        case .duplicates:
            return [("doc.on.doc.fill", "Exact Copies"), ("photo.stack.fill", "Same Photos"), ("checkmark.circle.fill", "Keeps One")]
        case .applications:
            return [("arrow.up.arrow.down", "Sorted by Size"), ("calendar", "Last Opened"), ("xmark.bin.fill", "Clean Uninstall")]
        case .largeFiles:
            return [("doc.fill", "Large Files"), ("hourglass", "Old Downloads"), ("film.fill", "Media")]
        case .spaceLens:
            return [("square.stack.3d.up.fill", "Folder Sizes"), ("arrow.down.right.circle.fill", "Drill Down"), ("percent", "Share of Disk")]
        case .activity:
            return [("heart.fill", "Mac Health"), ("chart.bar.fill", "Storage Cleared"), ("memorychip.fill", "Memory Watch")]
        }
    }

    /// Background gradient for the whole window.
    var gradient: [Color] {
        switch self {
        case .smartCare:
            return [Color(hex: 0x5B1E8C), Color(hex: 0x7B1FA2), Color(hex: 0x3A0F5C)]
        case .cleanup:
            return [Color(hex: 0x0E5F2E), Color(hex: 0x1B8A3A), Color(hex: 0x07331A)]
        case .performance:
            return [Color(hex: 0x7A3410), Color(hex: 0xC2410C), Color(hex: 0x3D1A06)]
        case .duplicates:
            return [Color(hex: 0x0F3D6E), Color(hex: 0x1D6FA5), Color(hex: 0x07223D)]
        case .applications:
            return [Color(hex: 0x123A78), Color(hex: 0x1E5FB0), Color(hex: 0x0A1F44)]
        case .largeFiles:
            return [Color(hex: 0x7A3410), Color(hex: 0xB5581A), Color(hex: 0x3D1A06)]
        case .spaceLens:
            return [Color(hex: 0x0B4F55), Color(hex: 0x11838C), Color(hex: 0x052A2E)]
        case .activity:
            return [Color(hex: 0x1E1B4B), Color(hex: 0x312A7A), Color(hex: 0x0F0D2B)]
        }
    }

    /// Bright accent used for buttons, glows and highlights.
    var accent: Color {
        switch self {
        case .smartCare:    return Color(hex: 0xC65CFF)
        case .cleanup:      return Color(hex: 0x39D96B)
        case .performance:  return Color(hex: 0xFF7A3D)
        case .duplicates:   return Color(hex: 0x49B6F5)
        case .applications: return Color(hex: 0x4FA3FF)
        case .largeFiles:   return Color(hex: 0xFF9F45)
        case .spaceLens:    return Color(hex: 0x35D6DE)
        case .activity:     return Color(hex: 0x8B7BFF)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red:   Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >>  8) & 0xFF) / 255,
            blue:  Double( hex        & 0xFF) / 255,
            opacity: 1
        )
    }
}

/// Frosted panel used for result rows and cards.
struct GlassCard: ViewModifier {
    var cornerRadius: CGFloat = 14
    func body(content: Content) -> some View {
        content
            .background(.white.opacity(0.08))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(.white.opacity(0.12), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

extension View {
    func glassCard(_ radius: CGFloat = 14) -> some View {
        modifier(GlassCard(cornerRadius: radius))
    }
}

func formatBytes(_ bytes: Int64) -> String {
    let f = ByteCountFormatter()
    f.countStyle = .file
    f.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
    f.allowsNonnumericFormatting = false   // otherwise zero renders as "Zero KB"
    return f.string(fromByteCount: max(0, bytes))
}
