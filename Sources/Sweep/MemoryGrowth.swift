import Foundation

enum MemoryGrowth {
    struct Sample: Equatable {
        var date: Date
        var bytes: Int64
    }

    struct Change: Equatable {
        var first: Sample
        var latest: Sample

        var detail: String {
            let minutes = Int(latest.date.timeIntervalSince(first.date) / 60)
            let duration = minutes >= 90 ? "2 hours" : "1 hour"
            return "Grew from \(formatBytes(first.bytes)) to \(formatBytes(latest.bytes)) in \(duration)"
        }
    }

    static let window: TimeInterval = 2 * 60 * 60
    private static let interval: TimeInterval = 5 * 60
    private static let minimumBytes: Int64 = 200 * 1024 * 1024

    /// Memory only: at most 24 samples per running app, all within the last two hours.
    static func recording(_ history: [pid_t: [Sample]], readings: [MemoryHog],
                          running: Set<pid_t>, now: Date) -> [pid_t: [Sample]] {
        let cutoff = now.addingTimeInterval(-window)
        var result = history.filter { running.contains($0.key) }.compactMapValues { samples -> [Sample]? in
            let kept = samples.filter { $0.date >= cutoff && $0.date <= now }
            return kept.isEmpty ? nil : Array(kept.suffix(24))
        }
        for hog in readings where running.contains(hog.id) && hog.bytes > minimumBytes {
            var samples = result[hog.id] ?? []
            if let last = samples.last, now.timeIntervalSince(last.date) < interval { continue }
            samples.append(Sample(date: now, bytes: hog.bytes))
            result[hog.id] = Array(samples.suffix(24))
        }
        return result
    }

    static func detect(_ samples: [Sample], latest: Sample) -> Change? {
        let cutoff = latest.date.addingTimeInterval(-window)
        let recent = samples.filter { $0.date >= cutoff && $0.date <= latest.date }
        guard let first = recent.first, first.bytes > minimumBytes,
              latest.date.timeIntervalSince(first.date) >= 60 * 60,
              latest.bytes / 2 >= first.bytes,
              latest.bytes - first.bytes >= 1024 * 1024 * 1024,
              let peak = recent.map(\.bytes).max() else { return nil }
        // Within 10% of the peak. Use the fresh reading so a recovered spike stops qualifying.
        guard latest.bytes >= peak - peak / 10 else { return nil }
        return Change(first: first, latest: latest)
    }

    static func warningAllowed(suggestsWhenLow: Bool, suggestsBrowsers: Bool, isBrowser: Bool,
                               isSnoozed: Bool, lastWarning: Date?, now: Date) -> Bool {
        suggestsWhenLow && (suggestsBrowsers || !isBrowser) && !isSnoozed
            && (lastWarning.map { now.timeIntervalSince($0) >= window } ?? true)
    }
}
