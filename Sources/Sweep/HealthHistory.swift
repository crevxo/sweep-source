import Foundation
import Observation

@Observable
@MainActor
final class HealthHistory {
    struct Point: Codable, Equatable, Sendable {
        var date: Date
        var score: Int
    }

    // At most 2,160 hourly points from the last 90 days. Reads are capped at 256 KB.
    nonisolated static let pointLimit = 2_160
    nonisolated static let hour: TimeInterval = 3_600
    nonisolated static let retention: TimeInterval = 90 * 86_400
    nonisolated static let fileLimit = 256 * 1_024

    private(set) var points: [Point] = []
    @ObservationIgnored private var storedPoints: [Point] = []
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var recording = false
    private let file: URL

    init(file: URL = FileUtils.home.appending(path: "Library/Application Support/Sweep/health-history.json")) {
        self.file = file
    }

    nonisolated static func shouldRecord(after last: Date?, now: Date) -> Bool {
        guard let last else { return true }
        return now.timeIntervalSince(last) >= hour
    }

    nonisolated static func retained(_ points: [Point], now: Date) -> [Point] {
        let cutoff = now.addingTimeInterval(-retention)
        return Array(points.filter {
            $0.date >= cutoff && $0.date <= now && (0...100).contains($0.score)
        }.sorted { $0.date < $1.date }.suffix(pointLimit))
    }

    nonisolated static func canGraph(_ points: [Point]) -> Bool {
        guard let first = points.first, let last = points.last else { return false }
        return last.date.timeIntervalSince(first.date) >= 24 * hour
    }

    nonisolated static func cleanMarkers(_ points: [Point], dates: [Date], calendar: Calendar) -> [(date: Date, score: Double)] {
        guard points.count > 1, let first = points.first, let last = points.last else { return [] }
        let startDay = calendar.startOfDay(for: first.date)
        let endDay = calendar.startOfDay(for: last.date)
        var days: Set<Date> = []
        var index = 1
        return dates.sorted().compactMap { date in
            let day = calendar.startOfDay(for: date)
            guard day >= startDay, day <= endDay, days.insert(day).inserted else { return nil }
            let date = min(last.date, max(first.date, date))
            while index < points.count - 1 && points[index].date < date { index += 1 }
            let left = points[index - 1], right = points[index]
            let span = right.date.timeIntervalSince(left.date)
            let fraction = span > 0 ? date.timeIntervalSince(left.date) / span : 0
            return (date, Double(left.score) + Double(right.score - left.score) * fraction)
        }
    }

    func load(now: Date = Date()) async {
        let file = file
        storedPoints = await Task.detached(priority: .utility) {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return [Point]() }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: Self.fileLimit + 1), data.count <= Self.fileLimit,
                  let points = try? JSONDecoder().decode([Point].self, from: data) else { return [] }
            return Self.retained(points, now: now)
        }.value
        loaded = true
    }

    func needsRecord(at now: Date) -> Bool {
        loaded && !recording && Self.shouldRecord(after: storedPoints.last?.date, now: now)
    }

    func record(score: Int, at now: Date) async {
        guard needsRecord(at: now), (0...100).contains(score) else { return }
        recording = true
        defer { recording = false }
        storedPoints = Self.retained(storedPoints + [Point(date: now, score: score)], now: now)
        let snapshot = storedPoints, file = file
        await Task.detached(priority: .utility) {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
            } catch { return }
        }.value
    }

    // Only called while visible. Hidden samples must not invalidate the card's layout.
    func publish() {
        if points != storedPoints { points = storedPoints }
    }
}
