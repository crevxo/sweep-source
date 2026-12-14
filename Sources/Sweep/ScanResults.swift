import Foundation

enum ScanResults {
    /// Keep the first category's ownership of a path, including children covered by a row.
    static func unique(_ input: [ScanGroup]) -> [ScanGroup] {
        var seen = PathIndex([])
        return input.compactMap { original in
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
