import SwiftUI

/// One thing worth doing, surfaced on My Activity so the dashboard is not purely retrospective.
struct Recommendation: Identifiable {
    let id = UUID()
    var title: String
    var detail: String
    var icon: String
    var tint: Color
    var actionLabel: String
    var action: (AppModel) -> Void
}

@MainActor
enum Recommendations {
    static func current(for model: AppModel) -> [Recommendation] {
        var list: [Recommendation] = []

        if !model.hasFullDiskAccess {
            list.append(Recommendation(
                title: "Sweep cannot see your whole disk",
                detail: "Without Full Disk Access every scan under-reports, sometimes by gigabytes.",
                icon: "lock.fill",
                tint: Color(hex: 0xFFC24B),
                actionLabel: "Open Settings",
                action: { _ in FileUtils.openFullDiskAccessSettings() }
            ))
        }

        let freeFraction = model.totalSpace > 0
            ? Double(model.freeSpace) / Double(model.totalSpace) : 1
        if freeFraction < 0.15 {
            list.append(Recommendation(
                title: "Your drive is nearly full",
                detail: "Only \(formatBytes(model.freeSpace)) left. macOS needs headroom to stay quick.",
                icon: "internaldrive.fill",
                tint: Color(hex: 0xFF6B6B),
                actionLabel: "Run Smart Care",
                action: { $0.select(.smartCare); $0.scan() }
            ))
        }

        let stale = model.apps.filter(\.isStale)
        if stale.count >= 3 {
            let bytes = stale.reduce(0) { $0 + $1.totalSize }
            list.append(Recommendation(
                title: "\(stale.count) apps you have not opened in months",
                detail: "They are holding \(formatBytes(bytes)) between them.",
                icon: "square.grid.2x2.fill",
                tint: Color(hex: 0x4FA3FF),
                actionLabel: "Review Apps",
                action: { $0.section = .applications }
            ))
        }

        let duplicateBytes = model.duplicateGroups.reduce(0) { $0 + $1.selectedTotal }
        if duplicateBytes > 500 * 1024 * 1024 {
            list.append(Recommendation(
                title: "You have \(formatBytes(duplicateBytes)) of duplicate files",
                detail: "Identical copies of files you already have somewhere else.",
                icon: "square.on.square",
                tint: Color(hex: 0x49B6F5),
                actionLabel: "Review Duplicates",
                action: { $0.section = .duplicates }
            ))
        }

        if model.healthAssessment.memoryStrained, let hog = model.memory.idleCandidate() {
            list.append(Recommendation(
                title: "Memory strain has persisted",
                detail: "\(hog.name) alone is holding \(formatBytes(hog.bytes)).",
                icon: "memorychip.fill",
                tint: Color(hex: 0xFF7A3D),
                actionLabel: "Quit \(hog.name)…",
                action: { _ in MemoryAlertPanel.shared.show(hog: hog, manual: true) }
            ))
        }

        if model.activity.records.isEmpty {
            list.append(Recommendation(
                title: "You have not cleaned anything yet",
                detail: "Smart Care checks everything at once and takes about a minute.",
                icon: "sparkles",
                tint: Color(hex: 0xC65CFF),
                actionLabel: "Run Smart Care",
                action: { $0.select(.smartCare); $0.scan() }
            ))
        }

        return list
    }
}
