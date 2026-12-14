import AppKit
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

    func testGraphHasOneScorePerDay() {
        let points: [HealthHistory.Point] = [
            .init(date: date(1, hour: 9), score: 100), .init(date: date(1, hour: 10), score: 60), .init(date: date(1, hour: 11), score: 98),
            .init(date: date(3, hour: 8), score: 70), .init(date: date(3, hour: 9), score: 90), .init(date: date(3, hour: 10), score: 95)
        ]
        let days = HealthHistory.daily(points, calendar: calendar)
        // The dip on the first day does not decide it, and the last day is the latest reading.
        XCTAssertEqual(days, [.init(date: date(1), score: 98), .init(date: date(3), score: 95)])
        XCTAssertEqual(HealthHistory.nearest(days, to: date(1, hour: 20)), days[0])
        XCTAssertEqual(HealthHistory.nearest(days, to: date(2, hour: 4)), days[1])
        XCTAssertTrue(HealthHistory.daily([], calendar: calendar).isEmpty)

        // Thirty days counting today: the 30th goes back to the 1st, the 31st drops it.
        let edge: [HealthHistory.Point] = [.init(date: date(1, hour: 5), score: 50), .init(date: date(30, hour: 9), score: 90)]
        XCTAssertEqual(HealthHistory.graphStart(endingOn: date(30, hour: 9), calendar: calendar), date(1))
        XCTAssertEqual(HealthHistory.daily(edge, calendar: calendar).count, 2)
        let later = edge + [.init(date: date(31, hour: 9), score: 80)]
        XCTAssertEqual(HealthHistory.daily(later, calendar: calendar).map(\.score), [90, 80])
        XCTAssertNil(HealthHistory.nearest([], to: date(1)))

        // Back after more than a month away: old readings exist, but there is no line to draw.
        XCTAssertTrue(HealthHistory.hasLine(edge, calendar: calendar))
        XCTAssertFalse(HealthHistory.hasLine([edge[0], .init(date: date(40), score: 90)], calendar: calendar))
    }

    @MainActor
    func testEveryMouseMoveScrubsAndLeavingStops() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 100), styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        let view = ScrubView(frame: NSRect(x: 100, y: 0, width: 200, height: 100))
        window.contentView?.addSubview(view)
        var seen: [Double?] = []
        view.onScrub = { seen.append($0) }
        func event(_ type: NSEvent.EventType, _ x: CGFloat) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: 50), modifierFlags: [], timestamp: 0,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        }
        for x in [100, 150, 151, 300] as [CGFloat] { view.mouseMoved(with: try event(.mouseMoved, x)) }
        view.mouseDragged(with: try event(.leftMouseDragged, 390))
        XCTAssertTrue(view.pointerHidden)
        view.mouseUp(with: try event(.leftMouseUp, 390))
        XCTAssertEqual(seen, [0, 0.25, 0.255, 1, 1, nil])
        XCTAssertFalse(view.pointerHidden)

        // With a margin, the strip beside the graph holds the first or last reading.
        seen = []
        view.margin = 20
        for x in [105, 120, 200, 280, 295] as [CGFloat] { view.mouseMoved(with: try event(.mouseMoved, x)) }
        XCTAssertEqual(seen, [0, 0, 0.5, 1, 1])

        // The window is not on screen, which is how closing or minimizing it looks: the
        // pointer has to come back without any event saying the mouse left.
        XCTAssertTrue(view.pointerHidden)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        XCTAssertFalse(view.pointerHidden)
        XCTAssertEqual(seen.last, .some(nil))
    }

    func testScoreRangeNeverZoomsPastTwentyPoints() {
        func range(_ scores: Int...) -> ClosedRange<Double> {
            HealthHistory.scoreRange(scores.map { .init(date: date(1), score: $0) })
        }
        XCTAssertEqual(range(100, 99), 80...100)
        XCTAssertEqual(range(100, 40), 35...100)
        XCTAssertEqual(range(0, 3), 0...20)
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
