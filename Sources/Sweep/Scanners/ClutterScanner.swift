import Foundation

/// Finds the big, forgotten files sitting in the home folder.
enum ClutterScanner {
    static let minimumSize: Int64 = 100 * 1024 * 1024   // 100 MB

    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await Task.detached(priority: .userInitiated) { walk(progress: progress) }.value
    }

    private static func walk(progress: @escaping ProgressReport) -> [ScanGroup] {
        var big: [ScanItem] = []

        FileUtils.walkHome(extraSkips: ["Developer"]) { label in
            progress(label, -1)
        } onFile: { url, values in
            let size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            guard size >= minimumSize else { return }
            big.append(ScanItem(
                name: url.lastPathComponent,
                url: url,
                size: size,
                detail: locationLabel(url) + ageLabel(values.contentModificationDate),
                selected: false
            ))
        }

        big.sort { $0.size > $1.size }
        big = Array(big.prefix(300))

        guard !big.isEmpty else { return [] }
        return [ScanGroup(
            name: "Large Files",
            icon: "doc.fill",
            note: "Everything over 100 MB in your home folder.",
            items: big,
            expanded: true
        )]
    }

    private static func locationLabel(_ url: URL) -> String {
        let folder = url.deletingLastPathComponent().path(percentEncoded: false)
            .replacingOccurrences(of: FileUtils.home.path(percentEncoded: false), with: "~/")
        return folder
    }

    private static func ageLabel(_ date: Date?) -> String {
        guard let date else { return "" }
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        if days < 30 { return "  ·  modified \(days)d ago" }
        if days < 365 { return "  ·  modified \(days / 30)mo ago" }
        return "  ·  modified over a year ago"
    }
}
