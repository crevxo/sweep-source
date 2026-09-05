import Foundation
import Observation

@Observable @MainActor
final class StorageOverview {
    struct Entry: Identifiable {
        enum Kind: String, CaseIterable { case applications, downloads, videos, caches, trash }
        var id: Kind
        var bytes: Int64
        var title: String {
            switch id {
            case .applications: return "Applications"
            case .downloads: return "Downloads"
            case .videos: return "Movies & videos"
            case .caches: return "App caches"
            case .trash: return "Trash"
            }
        }
        var icon: String {
            switch id {
            case .applications: return "app.fill"
            case .downloads: return "arrow.down.circle.fill"
            case .videos: return "film.fill"
            case .caches: return "arrow.clockwise.circle.fill"
            case .trash: return "trash.fill"
            }
        }
        var folder: URL {
            switch id {
            case .applications: return URL(fileURLWithPath: "/Applications")
            case .downloads: return FileUtils.home.appending(path: "Downloads")
            case .videos: return FileUtils.home.appending(path: "Movies")
            case .caches: return FileUtils.home.appending(path: "Library/Caches")
            case .trash: return FileUtils.home.appending(path: ".Trash")
            }
        }
    }
    var entries: [Entry] = []
    var measuring = false
    var updated: Date?

    func refresh() async {
        guard !measuring, updated.map({ Date().timeIntervalSince($0) > 60 }) ?? true else { return }
        measuring = true
        defer { measuring = false }
        let measured = await ScanWork.run {
            var result: [Entry] = []
            for kind in Entry.Kind.allCases {
                if ScanWork.isCancelled { return result }
                var entry = Entry(id: kind, bytes: 0)
                let deadline = Date().addingTimeInterval(3)
                entry.bytes = FileUtils.size(of: entry.folder, deadline: deadline)
                if kind == .applications {
                    entry.bytes += FileUtils.size(of: FileUtils.home.appending(path: "Applications"), deadline: deadline)
                }
                result.append(entry)
            }
            return result.sorted { $0.bytes > $1.bytes }
        }
        guard !Task.isCancelled else { return }
        entries = measured
        updated = Date()
    }
}
