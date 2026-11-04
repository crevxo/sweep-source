import XCTest
@testable import Sweep

final class HealthHistoryTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ day: Int, hour: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    func testHourlyRuleUsesElapsedTimeAcrossHourBoundariesAndClockRollback() {
        let last = date(1).addingTimeInterval(3_599)
        XCTAssertTrue(HealthHistory.shouldRecord(after: nil, now: last))
        XCTAssertFalse(HealthHistory.shouldRecord(after: last, now: last))
        XCTAssertFalse(HealthHistory.shouldRecord(after: last, now: date(1, hour: 1)))
        XCTAssertFalse(HealthHistory.shouldRecord(after: last, now: last.addingTimeInterval(3_599)))
        XCTAssertTrue(HealthHistory.shouldRecord(after: last, now: last.addingTimeInterval(3_600)))
        XCTAssertTrue(HealthHistory.shouldRecord(after: last, now: last.addingTimeInterval(100 * 3_600)))
        XCTAssertFalse(HealthHistory.shouldRecord(after: last, now: last.addingTimeInterval(-1)))
    }

    func testRetentionTrimsByAgeSortsAndRejectsFutureOrInvalidPoints() {
        let now = date(4)
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        let points: [HealthHistory.Point] = [
            .init(date: now, score: 100), .init(date: cutoff.addingTimeInterval(-1), score: 70),
            .init(date: cutoff, score: 0), .init(date: now.addingTimeInterval(1), score: 80),
            .init(date: date(3), score: -1), .init(date: date(2), score: 101)
        ]
        XCTAssertEqual(HealthHistory.retained(points, now: now), [points[2], points[0]])
        XCTAssertTrue(HealthHistory.retained([], now: now).isEmpty)
    }

    func testRetentionCapsAtTheNewest2160Points() {
        let now = date(4)
        let points = (0..<2_162).map {
            HealthHistory.Point(date: now.addingTimeInterval(-Double($0)), score: $0 % 101)
        }
        let kept = HealthHistory.retained(points, now: now)
        XCTAssertEqual(kept.count, 2_160)
        XCTAssertEqual(kept.first, points[2_159])
        XCTAssertEqual(kept.last, points[0])
    }

    func testGraphNeedsAFull24HoursRatherThanAPointCount() {
        let first = HealthHistory.Point(date: date(1), score: 75)
        XCTAssertFalse(HealthHistory.canGraph([]))
        XCTAssertFalse(HealthHistory.canGraph([first]))
        XCTAssertFalse(HealthHistory.canGraph([first, .init(date: date(2).addingTimeInterval(-1), score: 80)]))
        XCTAssertTrue(HealthHistory.canGraph([first, .init(date: date(2), score: 80)]))
        let crowded = (0..<30).map { HealthHistory.Point(date: date(1).addingTimeInterval(Double($0)), score: 75) }
        XCTAssertFalse(HealthHistory.canGraph(crowded))
    }

    func testCleanMarkersUseOneDotPerDayAndInterpolateAcrossSamplingGaps() {
        let points: [HealthHistory.Point] = [
            .init(date: date(1), score: 40), .init(date: date(3), score: 80), .init(date: date(4), score: 50)
        ]
        let markers = HealthHistory.cleanMarkers(points, dates: [
            date(5), date(3, hour: 12), date(2, hour: 12), date(2), date(1).addingTimeInterval(-1)
        ], calendar: calendar)
        XCTAssertEqual(markers.map(\.date), [date(2), date(3, hour: 12)])
        XCTAssertEqual(markers.map(\.score), [60, 65])
        XCTAssertTrue(HealthHistory.cleanMarkers(points, dates: [], calendar: calendar).isEmpty)
        XCTAssertTrue(HealthHistory.cleanMarkers([], dates: [date(2)], calendar: calendar).isEmpty)
    }

    func testCleanDaysAtGraphEdgesStayOnTheLine() {
        let points: [HealthHistory.Point] = [.init(date: date(1, hour: 12), score: 30), .init(date: date(2, hour: 12), score: 90)]
        let markers = HealthHistory.cleanMarkers(points, dates: [date(1), date(2, hour: 23)], calendar: calendar)
        XCTAssertEqual(markers.map(\.date), points.map(\.date))
        XCTAssertEqual(markers.map(\.score), [30, 90])
    }

    func testCleanDaysUseTheLocalCalendarAcrossDaylightSavingTime() {
        var local = calendar
        local.timeZone = TimeZone(identifier: "America/New_York")!
        let points: [HealthHistory.Point] = [.init(date: date(1), score: 50), .init(date: date(3), score: 50)]
        let markers = HealthHistory.cleanMarkers(points, dates: [date(1, hour: 5), date(1, hour: 6), date(2, hour: 4)], calendar: local)
        XCTAssertEqual(markers.map(\.date), [date(1, hour: 5)])
    }

    @MainActor
    func testRecordingPersistsHourlyAcrossReloadsWithoutPublishingHiddenSamples() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sweep-health-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appending(path: "Library/Application Support/Sweep/health-history.json")
        let history = HealthHistory(file: file)
        XCTAssertFalse(history.needsRecord(at: date(1)))
        await history.load(now: date(1))
        XCTAssertTrue(history.needsRecord(at: date(1)))
        await history.record(score: 71, at: date(1))
        await history.record(score: 99, at: date(1).addingTimeInterval(3_599))
        XCTAssertTrue(history.points.isEmpty)
        history.publish()
        XCTAssertEqual(history.points, [.init(date: date(1), score: 71)])

        let reloaded = HealthHistory(file: file)
        await reloaded.load(now: date(1, hour: 1))
        XCTAssertTrue(reloaded.points.isEmpty)
        XCTAssertFalse(reloaded.needsRecord(at: date(1).addingTimeInterval(3_599)))
        XCTAssertTrue(reloaded.needsRecord(at: date(1, hour: 1)))
        await reloaded.record(score: 82, at: date(1, hour: 1))
        await reloaded.record(score: 90, at: date(4))
        XCTAssertTrue(reloaded.points.isEmpty)
        reloaded.publish()
        XCTAssertEqual(reloaded.points.map(\.score), [71, 82, 90])
        XCTAssertEqual(reloaded.points.map(\.date), [date(1), date(1, hour: 1), date(4)])
        let data = try Data(contentsOf: file)
        XCTAssertLessThan(data.count, HealthHistory.fileLimit)
        XCTAssertEqual(try JSONDecoder().decode([HealthHistory.Point].self, from: data), reloaded.points)
    }

    @MainActor
    func testLoadingAndRecordingTrimOldHistoryAndKeepTheFileBounded() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sweep-health-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "health-history.json")
        let now = date(4)
        let points = (1...2_161).map {
            HealthHistory.Point(date: now.addingTimeInterval(-Double($0) * 3_600), score: $0 % 101)
        }
        try JSONEncoder().encode(points).write(to: file)
        let history = HealthHistory(file: file)
        await history.load(now: now)
        XCTAssertTrue(history.points.isEmpty)
        await history.record(score: 100, at: now)
        history.publish()
        XCTAssertEqual(history.points.count, 2_160)
        XCTAssertEqual(history.points.first?.date, now.addingTimeInterval(-2_159 * 3_600))
        XCTAssertEqual(history.points.last, .init(date: now, score: 100))
        XCTAssertEqual(try JSONDecoder().decode([HealthHistory.Point].self, from: Data(contentsOf: file)), history.points)
        XCTAssertLessThan(try Data(contentsOf: file).count, HealthHistory.fileLimit)
    }

    @MainActor
    func testMalformedAndOversizedHistoryStartEmpty() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sweep-health-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appending(path: "health-history.json")
        for data in [Data("not JSON".utf8), Data(repeating: 32, count: HealthHistory.fileLimit + 1)] {
            try data.write(to: file)
            let history = HealthHistory(file: file)
            await history.load(now: date(1))
            history.publish()
            XCTAssertTrue(history.points.isEmpty)
            XCTAssertTrue(history.needsRecord(at: date(1)))
        }
    }
}
