import Foundation
import CoreServices
import AppKit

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
            var summary: String?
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
                summary: appSummary(for: bundle, info: info, name: name),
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
                summary: item.summary,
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
            ("Library/Saved Application State", ".savedState"),
            // Traces that name-matching used to miss entirely.
            ("Library/Cookies", ".binarycookies"),
            ("Library/HTTPStorages", ".binarycookies"),
            ("Library/Autosave Information", ""),
            ("Library/Application Scripts", ""),
            ("Library/Containers", ".savedState")
        ]

        for (folder, suffix) in containers {
            for key in keys {
                let candidate = h.appending(path: folder).appending(path: key + suffix)
                if FileUtils.exists(candidate) { found.append(candidate) }
            }
        }

        // Several folders name things with a team-ID prefix, a suffix, or the app's name
        // rather than a bare bundle ID, so those are matched loosely rather than exactly.
        let looseFolders = [
            "Library/Group Containers",
            "Library/LaunchAgents",
            "Library/Application Scripts",
            "Library/Preferences/ByHost",
            "Library/Application Support/CrashReporter",
            "Library/Caches/com.apple.helpd/Generated"
        ]
        for folder in looseFolders {
            let dir = h.appending(path: folder)
            guard FileUtils.exists(dir) else { continue }
            for child in FileUtils.children(of: dir) {
                let component = child.lastPathComponent
                let matches = keys.contains { key in
                    key.count > 3 && component.localizedCaseInsensitiveContains(key)
                }
                if matches { found.append(child) }
            }
        }

        // De-duplicate while keeping order.
        var seen = Set<String>()
        return found.filter { seen.insert($0.path).inserted }
    }

    /// Asks an app to quit and gives it a moment, so it is not still writing files while
    /// they are being removed. Falls back to a forced exit only if it ignores the request.
    static func quitIfRunning(_ bundleURL: URL) {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.standardizedFileURL == bundleURL.standardizedFileURL
        }
        guard !running.isEmpty else { return }

        running.forEach { $0.terminate() }

        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, running.contains(where: { !$0.isTerminated }) {
            Thread.sleep(forTimeInterval: 0.2)
        }
        running.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
        Thread.sleep(forTimeInterval: 0.3)
    }

    private static func plist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// Apps can provide an About-style line in their bundle metadata, while Spotlight carries
    /// the description for some apps that do not. We show either one, never an invented guess.
    private static func appSummary(for url: URL, info: [String: Any]?, name: String) -> String? {
        let spotlight = metadataValue(for: url, key: "kMDItemDescription")
        let bundle = Bundle(url: url)
        let candidates = [
            spotlight,
            bundle?.object(forInfoDictionaryKey: "CFBundleGetInfoString") as? String,
            info?["CFBundleGetInfoString"] as? String,
            info?["CFBundleDescription"] as? String
        ]

        for candidate in candidates {
            guard let candidate else { continue }
            let text = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard text.count > 12,
                  !text.localizedCaseInsensitiveContains("copyright"),
                  text.localizedCaseInsensitiveCompare(name) != .orderedSame else { continue }
            return text
        }
        return nil
    }

    private static func metadataValue(for url: URL, key: String) -> String? {
        guard let item = MDItemCreate(nil, url.path as CFString) else { return nil }
        return MDItemCopyAttribute(item, key as CFString) as? String
    }

    /// Spotlight records when each app was last launched.
    private static func lastUsedDate(for url: URL) -> Date? {
        guard let item = MDItemCreate(nil, url.path as CFString) else { return nil }
        let value = MDItemCopyAttribute(item, "kMDItemLastUsedDate" as CFString)
        return value as? Date
    }
}
