import Foundation
import CoreServices
import AppKit

enum AppScanner {
    private static var h: URL { FileUtils.home }

    struct Inventory {
        var urls: [URL]
        var complete: Bool
    }

    static func installedApps(roots: [URL]? = nil, budget: TimeInterval = 20) -> Inventory {
        let roots = roots ?? [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/System/Applications"),
                              FileUtils.home, URL(fileURLWithPath: "/Volumes"), URL(fileURLWithPath: "/")]
        let deadline = Date().addingTimeInterval(budget)
        var found = Set<URL>()
        var complete = true
        for root in roots where FileUtils.exists(root) {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey],
                options: [.skipsPackageDescendants], errorHandler: { _, _ in complete = false; return true }) else {
                complete = false
                continue
            }
            for case let url as URL in walker {
                if ScanWork.isCancelled || Date() > deadline { return Inventory(urls: Array(found), complete: false) }
                if [".Trash", ".Trashes"].contains(url.lastPathComponent) { walker.skipDescendants(); continue }
                if url.pathExtension.lowercased() == "app" {
                    found.insert(url.standardizedFileURL.resolvingSymlinksInPath())
                    walker.skipDescendants()
                }
            }
        }
        return Inventory(urls: Array(found), complete: complete)
    }

    static func unclaimedIdentifiers(_ ids: [String], inventory: Inventory) -> [String] {
        guard inventory.complete else { return [] }
        let installed = Set(inventory.urls.compactMap { Bundle(url: $0)?.bundleIdentifier?.lowercased() })
        return ids.filter { !installed.contains($0.lowercased()) }
    }

    static func sharedPaths(_ paths: [URL], otherClaims: PathIndex, inventoryComplete: Bool) -> [URL] {
        guard inventoryComplete else { return paths }
        return paths.filter { otherClaims.overlaps($0) }
    }

    static func scan(progress: @escaping ProgressReport) async -> [AppEntry] {
        await ScanWork.run { collect(progress: progress) }
    }

    private static func collect(progress: @escaping ProgressReport) -> [AppEntry] {
        let inventory = installedApps()
        let bundles = inventory.urls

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
            var sharedFiles: [URL] = []
        }

        let looseChildren = Self.looseChildren()
        var pending: [Pending] = []
        for (index, bundle) in bundles.enumerated() {
            if ScanWork.isCancelled { return [] }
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
                leftovers: supportFiles(name: name, bundleID: bundleID, looseChildren: looseChildren)
            ))
        }

        let claims = pending.map { $0.leftovers.map(PathIndex.canonical) }
        for index in pending.indices {
            if ScanWork.isCancelled { return [] }
            let otherPaths = claims.indices.filter { $0 != index }.flatMap { claims[$0] }
            let others = PathIndex(canonicalPaths: otherPaths)
            pending[index].sharedFiles = sharedPaths(pending[index].leftovers, otherClaims: others, inventoryComplete: inventory.complete)
            let shared = Set(pending[index].sharedFiles)
            pending[index].leftovers.removeAll { shared.contains($0) }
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
            entry.sharedFiles = item.sharedFiles
            entry.ownershipVerified = inventory.complete
            entry.leftovers = item.leftovers
            entry.leftoverSize = slice.dropFirst().reduce(0, +)
            entry.settingsSize = zip(item.leftovers, slice.dropFirst())
                .filter { keepForReinstall($0.0) }.reduce(0) { $0 + $1.1 }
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
    static func supportFiles(name: String, bundleID: String?, looseChildren: [URL]? = nil) -> [URL] {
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
        for child in looseChildren ?? Self.looseChildren() {
            let component = child.lastPathComponent.lowercased()
            let matches = keys.contains { raw in
                let key = raw.lowercased()
                return key.count > 3 && (component == key
                    || component.hasPrefix(key + ".")
                    || component.hasPrefix(key + "-")
                    || component.contains("." + key + "."))
            }
            if matches { found.append(child) }
        }

        return uniqueSupportPaths(found)
    }

    /// Curated and inferred paths can name the same folder, or a child already covered by it.
    static func uniqueSupportPaths(_ urls: [URL]) -> [URL] {
        let candidates = urls.map { ($0.standardizedFileURL, PathIndex.canonical($0)) }
            .sorted { $0.1.count < $1.1.count }
        var kept: [(URL, String)] = []
        for candidate in candidates {
            if !kept.contains(where: { candidate.1 == $0.1 || candidate.1.hasPrefix($0.1 + "/") }) {
                kept.append(candidate)
            }
        }
        return kept.map { $0.0 }
    }

    private static func looseChildren() -> [URL] {
        let looseFolders = [
            "Library/Group Containers",
            "Library/LaunchAgents",
            "Library/Application Scripts",
            "Library/Preferences/ByHost",
            "Library/Application Support/CrashReporter",
            "Library/Caches/com.apple.helpd/Generated"
        ]
        return looseFolders.flatMap { FileUtils.children(of: h.appending(path: $0)) }
    }

    static func keepForReinstall(_ url: URL) -> Bool {
        let path = url.path
        return !path.contains("/Caches/") && !path.contains("/Logs/")
            && !path.contains("/CrashReporter/") && !path.contains("/LaunchAgents/")
    }

    /// Let the app handle unsaved work. A refusal or timeout leaves it installed.
    @MainActor
    static func quitIfRunning(_ bundleURL: URL) async -> Bool {
        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleURL?.standardizedFileURL == bundleURL.standardizedFileURL
        }
        running.forEach { $0.terminate() }
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline, running.contains(where: { !$0.isTerminated }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        return running.allSatisfy(\.isTerminated)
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
