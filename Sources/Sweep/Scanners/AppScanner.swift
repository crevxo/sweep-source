import Foundation
import CoreServices

enum AppScanner {
    private static var h: URL { FileUtils.home }

    private static let searchFolders: [URL] = [
        URL(fileURLWithPath: "/Applications"),
        URL(fileURLWithPath: "/Applications/Utilities"),
        FileUtils.home.appending(path: "Applications")
    ]

    static func scan(progress: @escaping ProgressReport) async -> [AppEntry] {
        await Task.detached(priority: .userInitiated) { collect(progress: progress) }.value
    }

    private static func collect(progress: @escaping ProgressReport) -> [AppEntry] {
        var bundles: [URL] = []
        for folder in searchFolders {
            guard FileUtils.exists(folder) else { continue }
            bundles += FileUtils.children(of: folder, includeHidden: false)
                .filter { $0.pathExtension == "app" }
        }

        // Read the cheap metadata first, so the expensive sizing can be done as one parallel
        // batch across every app at once rather than app by app.
        struct Pending {
            var name: String
            var bundle: URL
            var bundleID: String?
            var version: String?
            var lastUsed: Date?
            var leftovers: [URL]
        }

        var pending: [Pending] = []
        for (index, bundle) in bundles.enumerated() {
            let name = bundle.deletingPathExtension().lastPathComponent
            progress(name, Double(index) / Double(max(1, bundles.count)))

            let info = plist(at: bundle.appending(path: "Contents/Info.plist"))
            let bundleID = info?["CFBundleIdentifier"] as? String
            pending.append(Pending(
                name: name,
                bundle: bundle,
                bundleID: bundleID,
                version: (info?["CFBundleShortVersionString"] as? String)
                    ?? (info?["CFBundleVersion"] as? String),
                lastUsed: lastUsedDate(for: bundle),
                leftovers: supportFiles(name: name, bundleID: bundleID)
            ))
        }

        // Flatten every path that needs measuring into one list, size them all together,
        // then hand the results back to the app they belong to.
        var flat: [URL] = []
        var ranges: [Range<Int>] = []
        for item in pending {
            let start = flat.count
            flat.append(item.bundle)
            flat.append(contentsOf: item.leftovers)
            ranges.append(start..<flat.count)
        }

        let measured = FileUtils.sizes(of: flat)

        var entries: [AppEntry] = []
        for (item, range) in zip(pending, ranges) {
            let slice = measured[range]
            guard let bundleSize = slice.first else { continue }

            var entry = AppEntry(
                name: item.name,
                url: item.bundle,
                bundleID: item.bundleID,
                version: item.version,
                size: bundleSize,
                lastUsed: item.lastUsed
            )
            entry.leftovers = item.leftovers
            entry.leftoverSize = slice.dropFirst().reduce(0, +)
            entries.append(entry)
        }

        entries.sort { $0.totalSize > $1.totalSize }
        return entries
    }

    /// Everywhere an app is known to stash things under ~/Library.
    ///
    /// Two sources: Homebrew's curated per-app list where it has one, plus the naming
    /// conventions below for everything else. The curated list catches the paths guessing
    /// misses — cookies, shared file lists, helper caches under different names.
    static func supportFiles(name: String, bundleID: String?) -> [URL] {
        var found: [URL] = CaskCatalog.leftovers(forAppNamed: name + ".app")
        var keys: [String] = [name]
        if let bundleID { keys.append(bundleID) }

        let containers: [(String, String)] = [
            ("Library/Application Support", ""),
            ("Library/Caches", ""),
            ("Library/Containers", ""),
            ("Library/HTTPStorages", ""),
            ("Library/WebKit", ""),
            ("Library/Logs", ""),
            ("Library/Preferences", ".plist"),
            ("Library/Saved Application State", ".savedState")
        ]

        for (folder, suffix) in containers {
            for key in keys {
                let candidate = h.appending(path: folder).appending(path: key + suffix)
                if FileUtils.exists(candidate) { found.append(candidate) }
            }
        }

        // Group containers and launch agents use prefixed or team-ID'd names, so match loosely.
        if let bundleID {
            for folder in ["Library/Group Containers", "Library/LaunchAgents", "Library/Application Scripts"] {
                let dir = h.appending(path: folder)
                guard FileUtils.exists(dir) else { continue }
                for child in FileUtils.children(of: dir) where child.lastPathComponent.contains(bundleID) {
                    found.append(child)
                }
            }
        }

        // De-duplicate while keeping order.
        var seen = Set<String>()
        return found.filter { seen.insert($0.path).inserted }
    }

    private static func plist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// Spotlight records when each app was last launched.
    private static func lastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreate(nil, url.path as CFString) else { return nil }
        let value = MDItemCopyAttribute(item, "kMDItemLastUsedDate" as CFString)
        return value as? Date
    }
}
