import Foundation

/// One completed clean, kept so My Activity can show a history rather than just a running total.
struct CleanRecord: Codable, Identifiable, Equatable {
    var id: UUID = UUID()
    var date: Date
    var bytes: Int64
    var items: Int
    /// "System Junk", "Applications" or "Personal Files".
    var kind: String
    var entries: [CleanupEntry]? = nil
    var reclaimedBytes: Int64? = nil
    var movedBytes: Int64? = nil
    var detailPages: Int? = nil
    var loadedPage: Int? = nil
    var pendingBytes: Int64? = nil
}

/// Small summaries stay in defaults; per-file details are paged on disk.
@Observable
final class ActivityStore {
    private static let key = "sweep.activity.records"

    private(set) var records: [CleanRecord] = []

    private let defaults: UserDefaults
    private let historyDirectory: URL
    private var detailGeneration = UUID()
    @ObservationIgnored private var loadingTask: Task<Void, Never>?
    private(set) var isLoading = false
    private(set) var persistenceError: String?

    init(defaults: UserDefaults = .standard, historyDirectory: URL? = nil) {
        self.defaults = defaults
        self.historyDirectory = historyDirectory ?? FileUtils.home.appending(path: "Library/Application Support/Sweep/History")
        if let data = defaults.data(forKey: Self.key) {
            isLoading = true
            let root = self.historyDirectory
            loadingTask = Task { @MainActor in
                defer { isLoading = false; loadingTask = nil }
                do {
                    let loaded = try await Task.detached(priority: .utility) {
                        var records = Array(try JSONDecoder().decode([CleanRecord].self, from: data).prefix(300))
                        for ri in records.indices where records[ri].detailPages == nil {
                            guard let entries = records[ri].entries else { continue }
                            let pages = max(1, (entries.count + 999) / 1000)
                            for page in 0..<pages {
                                let start = page * 1000
                                try Self.writePage(Array(entries[start..<min(start + 1000, entries.count)]), id: records[ri].id, page: page, root: root)
                            }
                            records[ri].pendingBytes = entries.filter { $0.status == .trashed }.reduce(0) { $0 + $1.bytes }
                            records[ri].detailPages = pages
                            records[ri].entries = nil
                            records[ri].loadedPage = nil
                        }
                        return (records, try JSONEncoder().encode(records))
                    }.value
                    records = loaded.0
                    defaults.set(loaded.1, forKey: Self.key)
                } catch { persistenceError = "Cleanup history could not be loaded: " + error.localizedDescription }
            }
        }
    }

    @MainActor
    func ready() async { await loadingTask?.value }

    private struct ErasedKey: Hashable {
        var path: String
        var identity: FileIdentity?
    }

    @MainActor
    func add(_ result: CleanupWorker.Result, kind: String) async {
        await ready()
        guard !result.entries.isEmpty else { return }
        detailGeneration = UUID()
        let previous = records
        let root = historyDirectory
        do {
            let updated = try await Task.detached(priority: .utility) {
                var records = previous
                let erased = Set(result.entries.filter { $0.status == .erased }.map { ErasedKey(path: $0.originalPath, identity: $0.identity) })
                for ri in records.indices {
                    if records[ri].detailPages == nil && records[ri].entries == nil { continue }
                    var pending: Int64 = 0
                    for page in 0..<(records[ri].detailPages ?? 1) {
                        var entries = try Self.readPage(records[ri], page: page, root: root)
                        var changed = false
                        for ei in entries.indices where entries[ei].status == .trashed {
                            if erased.contains(ErasedKey(path: entries[ei].trashPath ?? "", identity: entries[ei].identity)) {
                                entries[ei].status = .erased
                                changed = true
                            } else { pending += entries[ei].bytes }
                        }
                        if changed || records[ri].detailPages == nil { try Self.writePage(entries, id: records[ri].id, page: page, root: root) }
                    }
                    records[ri].pendingBytes = pending
                    records[ri].detailPages = records[ri].detailPages ?? 1
                    records[ri].entries = nil
                    records[ri].loadedPage = nil
                }
                let pages = max(1, (result.entries.count + 999) / 1000)
                let record = CleanRecord(date: Date(), bytes: result.bytes, items: result.removed, kind: kind,
                    reclaimedBytes: result.bytes - result.trashed, movedBytes: result.trashed,
                    detailPages: pages, pendingBytes: result.trashed)
                for page in 0..<pages {
                    let start = page * 1000
                    try Self.writePage(Array(result.entries[start..<min(start + 1000, result.entries.count)]), id: record.id, page: page, root: root)
                }
                records.insert(record, at: 0)
                records = Array(records.prefix(300))
                return (records, try JSONEncoder().encode(records))
            }.value
            detailGeneration = UUID()
            records = Array(updated.0.prefix(300))
            defaults.set(updated.1, forKey: Self.key)
            persistenceError = nil
            let kept = Set(records.map(\.id))
            let root = historyDirectory
            Task.detached(priority: .utility) { Self.removePages(notIn: kept, root: root) }
        } catch {
            // Keep recovery details in memory if storage failed; never silently discard them.
            records.insert(CleanRecord(date: Date(), bytes: result.bytes, items: result.removed, kind: kind,
                entries: result.entries, reclaimedBytes: result.bytes - result.trashed, movedBytes: result.trashed), at: 0)
            persistenceError = "Cleanup history could not be saved: " + error.localizedDescription
        }
    }

    /// Detail pages of records that have aged out. Only ever files named like a page, and only
    /// after the shorter list has been saved, so nothing still listed can lose its details.
    nonisolated static func removePages(notIn kept: Set<UUID>, root: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "json" {
            let name = file.deletingPathExtension().lastPathComponent
            guard let id = UUID(uuidString: String(name.prefix(36))), !kept.contains(id) else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    private static func pageURL(_ id: UUID, page: Int, root: URL) -> URL {
        root.appendingPathComponent(id.uuidString + "-\(page).json")
    }

    private static func readPage(_ record: CleanRecord, page: Int, root: URL) throws -> [CleanupEntry] {
        guard record.detailPages != nil else { return record.entries ?? [] }
        return try JSONDecoder().decode([CleanupEntry].self, from: Data(contentsOf: pageURL(record.id, page: page, root: root)))
    }

    private static func writePage(_ entries: [CleanupEntry], id: UUID, page: Int, root: URL) throws {
        _ = try DirectoryHandle(root, create: true)
        try JSONEncoder().encode(entries).write(to: pageURL(id, page: page, root: root), options: [.atomic])
    }

    @MainActor
    func loadDetails(_ id: UUID, page: Int = 0) async {
        await ready()
        guard let record = records.first(where: { $0.id == id }), page >= 0, page < (record.detailPages ?? 1) else { return }
        let generation = detailGeneration
        let root = historyDirectory
        do {
            let entries = try await Task.detached(priority: .utility) { try Self.readPage(record, page: page, root: root) }.value
            guard generation == detailGeneration, let index = records.firstIndex(where: { $0.id == id }) else { return }
            for ri in records.indices where records[ri].detailPages != nil { records[ri].entries = nil; records[ri].loadedPage = nil }
            records[index].entries = entries
            records[index].loadedPage = page
        } catch {
            if generation == detailGeneration { persistenceError = "History details could not be read: " + error.localizedDescription }
        }
    }

    @MainActor
    func markRestored(_ entryID: UUID) async {
        await markRestored([entryID])
    }

    @MainActor
    func markRestored(_ ids: Set<UUID>) async {
        await recordRestore(.init(restored: ids))
    }

    @MainActor
    func recordRestore(_ report: CleanupEntry.RestoreReport) async {
        guard !report.restored.isEmpty || !report.failures.isEmpty else { return }
        await ready()
        detailGeneration = UUID()
        let previous = records
        let root = historyDirectory
        do {
            let updated = try await Task.detached(priority: .utility) {
                var records = previous
                for ri in records.indices {
                    var pending: Int64 = 0
                    for page in 0..<(records[ri].detailPages ?? 1) {
                        var entries = try Self.readPage(records[ri], page: page, root: root)
                        var changed = false
                        for ei in entries.indices where entries[ei].status == .trashed {
                            let id = entries[ei].id
                            if report.restored.contains(id) {
                                entries[ei].status = .restored
                                entries[ei].message = nil
                            } else if let reason = report.failures[id] {
                                entries[ei].message = reason
                                if report.unavailable.contains(id) { entries[ei].status = .unavailable }
                            } else { continue }
                            changed = true
                        }
                        if changed {
                            try Self.writePage(entries, id: records[ri].id, page: page, root: root)
                            if records[ri].loadedPage == page || records[ri].detailPages == nil { records[ri].entries = entries }
                        }
                        pending += entries.filter { $0.status == .trashed }.reduce(0) { $0 + $1.bytes }
                    }
                    records[ri].pendingBytes = pending
                }
                var summaries = records
                for ri in summaries.indices where summaries[ri].detailPages != nil { summaries[ri].entries = nil; summaries[ri].loadedPage = nil }
                return (records, try JSONEncoder().encode(summaries))
            }.value
            detailGeneration = UUID()
            records = Array(updated.0.prefix(300))
            defaults.set(updated.1, forKey: Self.key)
        } catch { persistenceError = "Restore history could not be saved: " + error.localizedDescription }
    }

    var pendingTrashBytes: Int64 {
        records.reduce(0) { $0 + ($1.pendingBytes ?? $1.entries?.filter { $0.status == .trashed }.reduce(0) { $0 + $1.bytes } ?? 0) }
    }

    // MARK: - Totals

    var lifetimeBytes: Int64 { records.reduce(0) { $0 + ($1.reclaimedBytes ?? 0) } }

    var thisMonthBytes: Int64 {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        return records.filter { $0.date >= start }.reduce(0) { $0 + ($1.reclaimedBytes ?? 0) }
    }


    var lastMonthBytes: Int64 {
        let calendar = Calendar.current
        guard let lastMonth = calendar.date(byAdding: .month, value: -1, to: Date()),
              let interval = calendar.dateInterval(of: .month, for: lastMonth) else { return 0 }
        return records.filter { $0.date >= interval.start && $0.date < interval.end }
            .reduce(0) { $0 + ($1.reclaimedBytes ?? 0) }
    }

    var timeSaved: TimeInterval {
        records.reduce(0) { $0 + Self.timeByHand(kind: $1.kind, items: $1.items) }
    }

    /// An estimate of doing the same clean by hand. What costs time is finding things, so it
    /// depends on where they were: junk sits in hidden folders most people never open, and
    /// each item has to be found, looked up and judged safe. Your own files are easy to find
    /// and only need checking, and emptying the Trash is one click however full it is.
    nonisolated static func timeByHand(kind: String, items: Int) -> TimeInterval {
        guard items > 0 else { return 0 }
        let count = Double(items)
        switch kind {
        case "System Junk":   return 90 + count * 30
        case "Applications":  return 60 + count * 120   // hunting down what the app leaves behind
        case "Startup Items": return 60 + count * 30
        case "Trash":         return 10
        default:              return 90 + count * 10
        }
    }

    static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        let days = total / 86_400
        let hours = (total % 86_400) / 3600
        let minutes = (total % 3600) / 60
        if days > 0 { return "\(days)d \(hours)h" }
        if hours > 0 { return "\(hours)h \(minutes)m" }
        return "\(minutes)m"
    }

    /// Lifetime totals split by what was removed, for the breakdown bar.
    func byKind() -> [(kind: String, bytes: Int64)] {
        let order = ["System Junk", "Personal Files", "Applications", "Trash"]
        return order.compactMap { kind in
            let total = records.filter { $0.kind == kind }.reduce(0) { $0 + ($1.reclaimedBytes ?? 0) }
            return total > 0 ? (kind, total) : nil
        }
    }
}
