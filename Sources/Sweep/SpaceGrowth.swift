import Foundation

enum SpaceGrowth {
    // One snapshot per calendar day, at most 8 snapshots of 2,000 folder sizes each.
    static let folderLimit = 2_000
    static let snapshotLimit = 8
    static let minimumGrowth: Int64 = 500_000_000

    struct Snapshot: Codable, Sendable {
        var date: Date
        var folders: [String: Int64]
    }

    struct Folder: Identifiable, Equatable, Sendable {
        var path: String
        var growth: Int64
        var id: String { path }
        var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    }

    struct Comparison: Sendable {
        var since: Date
        var folders: [Folder]
    }

    static func biggest(_ folders: [String: Int64]) -> [String: Int64] {
        Dictionary(uniqueKeysWithValues: folders.sorted {
            $0.value == $1.value ? $0.key < $1.key : $0.value > $1.value
        }.prefix(folderLimit).map { ($0.key, $0.value) })
    }

    static func retained(_ snapshots: [Snapshot], calendar: Calendar) -> [Snapshot] {
        var days: Set<Date> = []
        return Array(snapshots.sorted { $0.date > $1.date }.filter {
            days.insert(calendar.startOfDay(for: $0.date)).inserted
        }.prefix(snapshotLimit))
    }

    static func baseline(_ snapshots: [Snapshot], now: Date, calendar: Calendar) -> Snapshot? {
        let today = calendar.startOfDay(for: now)
        guard let target = calendar.date(byAdding: .day, value: -7, to: now) else { return nil }
        return snapshots.filter { $0.date < today }.min {
            let left = abs($0.date.timeIntervalSince(target))
            let right = abs($1.date.timeIntervalSince(target))
            return left == right ? $0.date < $1.date : left < right
        }
    }

    static func compare(_ current: [String: Int64], to previous: Snapshot, home: String) -> [Folder] {
        let prefix = home.hasSuffix("/") ? home : home + "/"
        var growth: [String: Int64] = [:]
        for (path, size) in current where path.hasPrefix(prefix) && path != home {
            // An absent path may have fallen outside the old snapshot's size limit.
            guard let old = previous.folders[path], old >= 0, size >= old,
                  size - old >= minimumGrowth else { continue }
            growth[path] = size - old
        }

        var children: [String: [String]] = [:]
        var roots: [String] = []
        for path in growth.keys {
            var parent = (path as NSString).deletingLastPathComponent
            while parent.hasPrefix(prefix), growth[parent] == nil {
                parent = (parent as NSString).deletingLastPathComponent
            }
            if growth[parent] != nil { children[parent, default: []].append(path) }
            else { roots.append(path) }
        }

        var folders: [Folder] = []
        func deepest(_ path: String) {
            guard let amount = growth[path] else { return }
            let dominant = (children[path] ?? []).filter { (growth[$0] ?? 0) >= amount / 2 + amount % 2 }
            if dominant.isEmpty { folders.append(Folder(path: path, growth: amount)) }
            else { dominant.forEach(deepest) }
        }
        roots.forEach(deepest)
        return Array(folders.sorted {
            $0.growth == $1.growth ? $0.path < $1.path : $0.growth > $1.growth
        }.prefix(4))
    }

    static func path(to folder: URL, home: URL) -> [URL] {
        let root = home.standardizedFileURL
        var current = folder.standardizedFileURL
        guard current.path.hasPrefix(root.path + "/") else { return [] }
        var path = [current]
        while current.path != root.path {
            current.deleteLastPathComponent()
            path.append(current)
        }
        return path.reversed()
    }

    struct Timeline: Sendable {
        var weekly: Comparison?
        var changes: [Comparison]
    }

    static func record(_ tree: SpaceLensScanner.Tree, home: URL = FileUtils.home,
                       now: Date = Date(), calendar: Calendar = .current) async -> Comparison? {
        await timeline(tree, home: home, now: now, calendar: calendar)?.weekly
    }

    static func timeline(_ tree: SpaceLensScanner.Tree, home: URL = FileUtils.home,
                       now: Date = Date(), calendar: Calendar = .current) async -> Timeline? {
        guard tree.complete, !Task.isCancelled else { return nil }
        return await ScanWork.run {
            guard !ScanWork.isCancelled else { return nil }
            let file = home.appending(path: "Library/Application Support/Sweep/space-growth.json")
            let saved = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Snapshot].self, from: $0) } ?? []
            let previous = baseline(saved, now: now, calendar: calendar)
            let snapshot = Snapshot(date: now, folders: biggest(tree.folders))
            let snapshots = retained([snapshot] + saved, calendar: calendar)
            guard !ScanWork.isCancelled else { return nil }
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshots).write(to: file, options: .atomic)
            } catch { return nil }

            guard !ScanWork.isCancelled else { return nil }
            let current = snapshot.folders.filter { path, _ in
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            }
            let changes = saved.filter { $0.date < now }.sorted { $0.date > $1.date }.prefix(snapshotLimit).map {
                Comparison(since: $0.date, folders: compare(current, to: $0, home: home.standardizedFileURL.path))
            }
            let weekly = changes.first { $0.since == previous?.date && !$0.folders.isEmpty }
            return Timeline(weekly: weekly, changes: changes)
        }
    }
}
