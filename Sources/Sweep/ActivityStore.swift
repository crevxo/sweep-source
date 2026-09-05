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
}

/// Persists the running tally between launches. Small enough for UserDefaults.
@Observable
final class ActivityStore {
    private static let key = "sweep.activity.records"

    private(set) var records: [CleanRecord] = []

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Self.key),
           let decoded = try? JSONDecoder().decode([CleanRecord].self, from: data) {
            records = decoded
        }
    }

    func add(bytes: Int64, items: Int, kind: String) {
        guard bytes > 0 || items > 0 else { return }
        records.insert(CleanRecord(date: Date(), bytes: bytes, items: items, kind: kind, reclaimedBytes: bytes, movedBytes: 0), at: 0)
        records = Array(records.prefix(300))
        save()
    }

    func add(_ result: CleanupWorker.Result, kind: String) {
        guard !result.entries.isEmpty else { return }
        for entry in result.entries where entry.status == .erased {
            for ri in records.indices {
                guard let entries = records[ri].entries else { continue }
                for ei in entries.indices where entries[ei].status == .trashed
                    && entries[ei].trashPath == entry.originalPath
                    && entries[ei].identity == entry.identity {
                    records[ri].entries?[ei].status = .erased
                }
            }
        }
        records.insert(CleanRecord(date: Date(), bytes: result.bytes, items: result.removed, kind: kind,
            entries: result.entries, reclaimedBytes: result.bytes - result.trashed, movedBytes: result.trashed), at: 0)
        records = Array(records.prefix(300))
        save()
    }

    func markRestored(_ entryID: UUID) {
        for ri in records.indices {
            if let ei = records[ri].entries?.firstIndex(where: { $0.id == entryID }) {
                records[ri].entries?[ei].status = .restored
            }
        }
        save()
    }

    var pendingTrashBytes: Int64 {
        records.flatMap { $0.entries ?? [] }.filter { $0.status == .trashed }.reduce(0) { $0 + $1.bytes }
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        defaults.set(data, forKey: Self.key)
    }

    // MARK: - Totals

    var lifetimeBytes: Int64 { records.reduce(0) { $0 + ($1.reclaimedBytes ?? 0) } }

    var thisMonthBytes: Int64 {
        let start = Calendar.current.dateInterval(of: .month, for: Date())?.start ?? Date()
        return records.filter { $0.date >= start }.reduce(0) { $0 + ($1.reclaimedBytes ?? 0) }
    }

    var firstDate: Date? { records.last?.date }

    var lastMonthBytes: Int64 {
        let calendar = Calendar.current
        guard let lastMonth = calendar.date(byAdding: .month, value: -1, to: Date()),
              let interval = calendar.dateInterval(of: .month, for: lastMonth) else { return 0 }
        return records.filter { $0.date >= interval.start && $0.date < interval.end }
            .reduce(0) { $0 + ($1.reclaimedBytes ?? 0) }
    }

    /// Rough but honest: finding and checking each item by hand is the slow part, and every
    /// session costs you the hunt for where the junk even lives.
    var timeSaved: TimeInterval {
        records.reduce(0) { total, record in
            total + 90 + Double(record.items) * 8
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
