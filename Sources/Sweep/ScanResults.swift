import Foundation

enum ScanResults {
    /// Review can only narrow a selection. Closing an app later cannot opt it back in.
    @discardableResult
    static func excludeOpenCaches(_ groups: inout [ScanGroup], running: [String: String]) -> Bool {
        guard !running.isEmpty else { return false }
        var changed = false
        for gi in groups.indices where groups[gi].isAppCache {
            for i in groups[gi].items.indices {
                let item = groups[gi].items[i]
                guard item.selected, let owner = JunkScanner.openOwner(of: item.url, running: running) else { continue }
                groups[gi].items[i].selected = false
                groups[gi].items[i].detail = JunkScanner.openNote(owner)
                changed = true
            }
        }
        return changed
    }

    /// Only junk starts selected in the combined scan. Keep each tool's own defaults intact.
    static func smartCare(junk: [ScanGroup], startup: [ScanGroup], duplicates: [ScanGroup]) -> [ScanGroup] {
        let review = (startup.filter { !$0.isBackgroundHelpers } + duplicates).map { group in
            var copy = group
            for index in copy.items.indices { copy.items[index].selected = false }
            if copy.duplicateKind != nil { copy.expanded = false }
            return copy
        }
        return unique(junk + review)
    }

    /// Keep the first category's ownership of a path, including children covered by a row.
    static func unique(_ input: [ScanGroup]) -> [ScanGroup] {
        var seen = PathIndex([])
        return input.compactMap { original in
            // A partial set can lose its recommended copy or leave a singleton.
            // Check before inserting anything so skipped sets don't claim other paths.
            if original.duplicateKind != nil,
               original.items.count < 2 || original.items.contains(where: { seen.overlaps($0.url) }) {
                return nil
            }
            var group = original
            group.items = original.items.compactMap { original in
                if original.url.path.hasPrefix("/loginitem/") { return original }
                var item = original
                let paths = ([item.url] + item.extraURLs).filter { candidate in
                    guard !seen.overlaps(candidate) else { return false }
                    seen.insert(candidate)
                    return true
                }
                guard let first = paths.first else { return nil }
                if paths.count != item.extraURLs.count + 1 {
                    item.url = first
                    item.extraURLs = Array(paths.dropFirst())
                    item.size = paths.reduce(0) { $0 + FileUtils.size(of: $1) }
                    let kept = Set(paths)
                    item.snapshots = item.snapshots.filter { kept.contains($0.key) }
                }
                return item
            }
            return group.items.isEmpty ? nil : group
        }
    }

    /// What a clean removed, for checking other tools' results against without rescanning.
    struct Removed {
        private let paths: Set<String>
        /// Every folder above a removed path: a row for one of these now measures smaller.
        private let ancestors: Set<String>

        init(_ removed: [String]) {
            let standardized = removed.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
            paths = Set(standardized)
            var above = Set<String>()
            for path in standardized {
                var current = (path as NSString).deletingLastPathComponent
                while current.count > 1, above.insert(current).inserted {
                    current = (current as NSString).deletingLastPathComponent
                }
            }
            ancestors = above
        }

        var isEmpty: Bool { paths.isEmpty }

        /// Whether the clean removed this path, something inside it, or a folder holding it.
        func touches(_ url: URL) -> Bool {
            let path = url.standardizedFileURL.path
            if paths.contains(path) || ancestors.contains(path) { return true }
            var current = (path as NSString).deletingLastPathComponent
            while current.count > 1 {
                if paths.contains(current) { return true }
                current = (current as NSString).deletingLastPathComponent
            }
            return false
        }
    }

    /// Another tool's results after a clean: rows the clean touched are dropped, since they
    /// are gone or now measure wrong, and everything else stays, so that tool does not have
    /// to scan again. A duplicate set that lost any copy is dropped whole, because which
    /// copy is kept and how many remain are no longer what it shows.
    static func pruning(_ groups: [ScanGroup], removed: Removed) -> [ScanGroup] {
        guard !removed.isEmpty else { return groups }
        return groups.compactMap { original in
            func touched(_ item: ScanItem) -> Bool {
                removed.touches(item.url) || item.extraURLs.contains(where: removed.touches)
            }
            if original.duplicateKind != nil {
                return original.items.contains(where: touched) ? nil : original
            }
            var group = original
            group.items.removeAll(where: touched)
            return group.items.isEmpty ? nil : group
        }
    }
}
