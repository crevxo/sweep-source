import Foundation

/// Finds the big, forgotten files sitting in the home folder.
enum ClutterScanner {
    static let minimumSize: Int64 = 100 * 1024 * 1024   // 100 MB

    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await ScanWork.run {
            var collector = Collector()
            FileUtils.walkHome(extraSkips: ["Developer"]) { label in
                progress(label, -1)
            } onFile: { url, values in
                collector.add(url, values)
            }
            return collector.groups()
        }
    }

    /// Takes files from a home walk. Separate from the walk so Smart Care can feed this and
    /// the duplicate scanner from one pass over the home folder instead of two.
    struct Collector {
        private var big: [ScanItem] = []

        mutating func add(_ url: URL, _ values: URLResourceValues) {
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

        func groups() -> [ScanGroup] {
            let largest = Array(big.sorted { $0.size > $1.size }.prefix(300))
            guard !largest.isEmpty else { return [] }
            return [ScanGroup(
                name: "Large Files",
                icon: "doc.fill",
                note: "Everything over 100 MB in your home folder.",
                items: largest,
                expanded: true
            )]
        }
    }

    private static func locationLabel(_ url: URL) -> String {
        let folder = FileUtils.displayPath(url.deletingLastPathComponent())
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
