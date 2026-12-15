import Foundation

/// Recommendations only. Selecting a row explicitly always wins.
struct SelectionMemory {
    private static let key = "sweep.unchecked.v1"
    private let defaults: UserDefaults
    private static let explicitKey = "sweep.alwaysUnchecked.v1"
    private var explicit: Set<String>
    private var counts: [String: Int]
    private var lastRows: [String: UUID] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        explicit = Set(defaults.stringArray(forKey: Self.explicitKey) ?? [])
        counts = defaults.dictionary(forKey: Self.key) as? [String: Int] ?? [:]
    }

    func remembers(_ item: ScanItem) -> Bool { explicit.contains(item.url.path) || counts[item.url.path] == 2 }

    mutating func record(_ item: ScanItem, always: Bool = false) {
        let path = item.url.path
        guard !path.hasPrefix("/loginitem/") else { return }
        if always || item.selected {
            if always { explicit.insert(path) } else { explicit.remove(path) }
            defaults.set(Array(explicit), forKey: Self.explicitKey)
            counts[path] = nil
            lastRows[path] = nil
        } else if !explicit.contains(path), lastRows[path] != item.id {
            if counts[path] == nil && counts.count >= 500 {
                guard let first = counts.first(where: { $0.value == 1 })?.key else { return }
                counts[first] = nil
                lastRows[first] = nil
            }
            counts[path] = min(2, (counts[path] ?? 0) + 1)
            lastRows[path] = item.id
        }
        defaults.set(counts, forKey: Self.key)
    }

    func applying(to groups: [ScanGroup]) -> [ScanGroup] {
        guard !counts.isEmpty || !explicit.isEmpty else { return groups }
        var result = groups
        for gi in result.indices {
            for i in result[gi].items.indices where remembers(result[gi].items[i]) {
                result[gi].items[i].selected = false
            }
        }
        return result
    }
}
