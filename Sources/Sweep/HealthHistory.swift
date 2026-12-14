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

    /// The readings to draw: the middle one by score from each evenly spaced stretch of time,
    /// so a brief dip does not read as noise. These are all real readings, never averages, so
    /// the score shown for a point always matches how high it sits.
    nonisolated static func trend(_ points: [Point], buckets: Int = 48) -> [Point] {
        guard let first = points.first, let last = points.last, points.count > 2, buckets > 0 else { return points }
        let span = last.date.timeIntervalSince(first.date)
        guard span > 0 else { return [first] }
        let stretches = Dictionary(grouping: points.dropFirst().dropLast()) {
            Int($0.date.timeIntervalSince(first.date) / span * Double(buckets))
        }
        let middles = stretches.sorted { $0.key < $1.key }.map { _, readings in
            readings.sorted { $0.score < $1.score }[readings.count / 2]
        }
        return [first] + middles + [last]
    }

    /// The range the graph covers. It fits the readings, since most Macs live in the top
    /// quarter, but never spans less than 20 points, so a one-point change stays small.
    nonisolated static func scoreRange(_ points: [Point]) -> ClosedRange<Double> {
        let low = Double(points.map(\.score).min() ?? 0), high = Double(points.map(\.score).max() ?? 100)
        let bottom = max(0, min(low - 5, high - 20))
        return bottom...max(high, bottom + 20)
    }

    /// The recorded reading closest to a moment.
    nonisolated static func nearest(_ points: [Point], to date: Date) -> Point? {
        points.min { abs($0.date.timeIntervalSince(date)) < abs($1.date.timeIntervalSince(date)) }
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
