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
}
