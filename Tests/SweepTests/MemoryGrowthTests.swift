import XCTest
@testable import Sweep

final class MemoryGrowthTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let mb: Int64 = 1024 * 1024
    private let gb: Int64 = 1024 * 1024 * 1024

    private func sample(_ minutes: Double, _ bytes: Int64) -> MemoryGrowth.Sample {
        .init(date: start.addingTimeInterval(minutes * 60), bytes: bytes)
    }

    private func hog(_ id: pid_t, _ bytes: Int64) -> MemoryHog {
        MemoryHog(id: id, name: "Example", bytes: bytes, bundleURL: nil)
    }

    func testGrowthNeedsAnHourAGigabyteAndDoubling() {
        let first = sample(0, gb)
        XCTAssertNil(MemoryGrowth.detect([], latest: sample(60, 2 * gb)))
        XCTAssertNil(MemoryGrowth.detect([first], latest: sample(59.5, 2 * gb)))
        XCTAssertNil(MemoryGrowth.detect([sample(0, 300 * mb)], latest: sample(60, 900 * mb)))
        XCTAssertNil(MemoryGrowth.detect([sample(0, 2 * gb)], latest: sample(60, 3 * gb)))
        XCTAssertNil(MemoryGrowth.detect([first], latest: sample(60, 2 * gb - 1)))
        let latest = sample(60, 2 * gb)
        XCTAssertEqual(MemoryGrowth.detect([first], latest: latest), .init(first: first, latest: latest))
    }

    func testSteadyGrowthAcrossFiveMinuteSamples() {
        let samples = (0..<24).map { sample(Double($0 * 5), 800 * mb + Int64($0) * 100 * mb) }
        let growth = MemoryGrowth.detect(samples, latest: samples.last!)
        XCTAssertEqual(growth?.first, samples.first)
        XCTAssertEqual(growth?.latest, samples.last)
    }

    func testSpikeThatCameBackDownDoesNotCountEvenIfItStillDoubled() {
        let samples = [sample(0, gb), sample(30, 4 * gb), sample(60, 3 * gb)]
        XCTAssertNil(MemoryGrowth.detect(samples, latest: samples.last!))
    }

    func testFreshReadingRejectsRecoveryBeforeTheNextFiveMinuteSample() {
        let samples = [sample(0, gb), sample(60, 4 * gb)]
        XCTAssertNotNil(MemoryGrowth.detect(samples, latest: samples.last!))
        XCTAssertNil(MemoryGrowth.detect(samples, latest: sample(60.5, 3 * gb)))
    }

    func testLatestMustBeWithinTenPercentOfPeak() {
        let peak: Int64 = 4_000_000_000
        let samples = [sample(0, gb), sample(30, peak)]
        XCTAssertNotNil(MemoryGrowth.detect(samples, latest: sample(60, 3_600_000_000)))
        XCTAssertNil(MemoryGrowth.detect(samples, latest: sample(60, 3_599_999_999)))
        XCTAssertNotNil(MemoryGrowth.detect(samples, latest: sample(60, peak + 1)))
    }

    func testDetectionRejectsOldFutureAndSmallBaselines() {
        XCTAssertNil(MemoryGrowth.detect([sample(0, gb)], latest: sample(120.5, 3 * gb)))
        XCTAssertNil(MemoryGrowth.detect([sample(90, gb)], latest: sample(60, 3 * gb)))
        XCTAssertNil(MemoryGrowth.detect([sample(0, 200 * mb)], latest: sample(60, 3 * gb)))
        XCTAssertNotNil(MemoryGrowth.detect([sample(0, gb)], latest: sample(120, 3 * gb)))
    }

    func testRecordsOnlyAboveTwoHundredMBAndAtFiveMinuteIntervalsPerPID() {
        var history = MemoryGrowth.recording([:], readings: [hog(1, 200 * mb), hog(2, 200 * mb + 1)],
                                             running: [1, 2], now: start)
        XCTAssertNil(history[1])
        XCTAssertEqual(history[2], [sample(0, 200 * mb + 1)])
        history = MemoryGrowth.recording(history, readings: [hog(1, gb), hog(2, gb)],
                                          running: [1, 2], now: start.addingTimeInterval(299))
        XCTAssertEqual(history[1]?.count, 1)
        XCTAssertEqual(history[2]?.count, 1)
        history = MemoryGrowth.recording(history, readings: [hog(1, gb), hog(2, gb)],
                                          running: [1, 2], now: start.addingTimeInterval(300))
        XCTAssertEqual(history[1]?.count, 1)
        XCTAssertEqual(history[2]?.count, 2)
        history = MemoryGrowth.recording(history, readings: [hog(2, 100 * mb)],
                                          running: [1, 2], now: start.addingTimeInterval(600))
        XCTAssertEqual(history[2]?.count, 2)
    }

    func testHistoryIsCappedAtTwentyFourSamplesPerApp() {
        var history: [pid_t: [MemoryGrowth.Sample]] = [:]
        for index in 0..<50 {
            history = MemoryGrowth.recording(history, readings: [hog(1, gb), hog(2, 2 * gb)],
                running: [1, 2], now: start.addingTimeInterval(Double(index) * 300))
            XCTAssertLessThanOrEqual(history[1]?.count ?? 0, 24)
            XCTAssertLessThanOrEqual(history[2]?.count ?? 0, 24)
        }
        XCTAssertEqual(history[1]?.count, 24)
        XCTAssertEqual(history[1]?.first?.date, start.addingTimeInterval(26 * 300))
        XCTAssertEqual(history[1]?.last?.date, start.addingTimeInterval(49 * 300))
    }

    func testQuittingOrChangingPIDDiscardsHistory() {
        let history: [pid_t: [MemoryGrowth.Sample]] = [1: [sample(0, gb)], 2: [sample(0, gb)]]
        let changed = MemoryGrowth.recording(history, readings: [hog(3, 3 * gb)],
                                             running: [2, 3], now: start.addingTimeInterval(3600))
        XCTAssertNil(changed[1])
        XCTAssertEqual(changed[2], history[2])
        XCTAssertEqual(changed[3], [sample(60, 3 * gb)])
        XCTAssertNil(MemoryGrowth.detect(changed[3]!, latest: sample(60, 3 * gb)))
        XCTAssertTrue(MemoryGrowth.recording(changed, readings: [], running: [], now: start).isEmpty)
    }

    func testRetentionExpiresWithoutNewReadingsAndDropsFutureSamples() {
        let history: [pid_t: [MemoryGrowth.Sample]] = [1: [sample(0, gb), sample(5, 2 * gb), sample(130, 3 * gb)]]
        let retained = MemoryGrowth.recording(history, readings: [], running: [1],
                                              now: start.addingTimeInterval(121 * 60))
        XCTAssertEqual(retained[1], [sample(5, 2 * gb)])
        XCTAssertTrue(MemoryGrowth.recording(retained, readings: [], running: [1],
                                            now: start.addingTimeInterval(126 * 60)).isEmpty)
    }

    func testWarningsRespectTheExistingSwitchBrowserChoiceAndSnooze() {
        func allowed(enabled: Bool = true, browsers: Bool = false, browser: Bool = false,
                     snoozed: Bool = false) -> Bool {
            MemoryGrowth.warningAllowed(suggestsWhenLow: enabled, suggestsBrowsers: browsers,
                isBrowser: browser, isSnoozed: snoozed, lastWarning: nil, now: start)
        }
        XCTAssertTrue(allowed())
        XCTAssertFalse(allowed(enabled: false))
        XCTAssertFalse(allowed(browser: true))
        XCTAssertTrue(allowed(browsers: true, browser: true))
        XCTAssertFalse(allowed(snoozed: true))
        XCTAssertFalse(allowed(enabled: false, browsers: true, browser: true))
        XCTAssertFalse(allowed(browsers: true, browser: true, snoozed: true))
    }

    func testWarningCooldownLastsTwoFullHoursAndHandlesClockRollback() {
        func allowed(_ elapsed: TimeInterval) -> Bool {
            MemoryGrowth.warningAllowed(suggestsWhenLow: true, suggestsBrowsers: true,
                isBrowser: false, isSnoozed: false, lastWarning: start, now: start.addingTimeInterval(elapsed))
        }
        XCTAssertFalse(allowed(-1))
        XCTAssertFalse(allowed(0))
        XCTAssertFalse(allowed(7199))
        XCTAssertTrue(allowed(7200))
        XCTAssertTrue(allowed(7201))
    }

    func testDetailUsesMeasuredAmountsAndElapsedTime() {
        let first = sample(0, 800_000_000)
        let latest = sample(115, 3_000_000_000)
        XCTAssertEqual(MemoryGrowth.Change(first: first, latest: latest).detail,
                       "Grew from \(formatBytes(first.bytes)) to \(formatBytes(latest.bytes)) in 2 hours")
        XCTAssertTrue(MemoryGrowth.Change(first: first, latest: sample(60, 3_000_000_000)).detail.hasSuffix("in 1 hour"))
    }
}
