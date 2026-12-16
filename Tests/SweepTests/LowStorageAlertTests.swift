import XCTest
@testable import Sweep

final class LowStorageAlertTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let gb: Int64 = 1_000_000_000

    private func decision(_ free: Int64?, limit: Int = 20, recovered: Bool = false,
                          lastAlert: Date? = nil, elapsed: TimeInterval = 0, busy: Bool = false)
        -> (recovered: Bool, show: Bool) {
        LowStorageAlert.decision(freeSpace: free, selection: limit, totalSpace: 0, recovered: recovered,
            lastAlert: lastAlert, now: start.addingTimeInterval(elapsed), isBusy: busy)
    }

    func testDefaultAndStoredLimits() {
        XCTAssertEqual(LowStorageAlert.selection(nil), LowStorageAlert.automatic)
        for limit in [0, 10, 20, 40] { XCTAssertEqual(LowStorageAlert.selection(limit), limit) }
        for limit in [-1, 1, 30, Int.max] { XCTAssertEqual(LowStorageAlert.selection(limit), LowStorageAlert.automatic) }
    }

    func testAutomaticThresholdScalesAndFixedSelectionsStayFixed() {
        for (capacity, expected) in [(128, 5), (256, 10), (512, 20), (1000, 40), (2000, 80)] {
            let total = Int64(capacity) * gb
            XCTAssertEqual(LowStorageAlert.automaticLimitGB(totalSpace: total), expected)
            func shows(_ free: Int64, _ choice: Int) -> Bool {
                LowStorageAlert.decision(freeSpace: free, selection: choice, totalSpace: total,
                    recovered: false, lastAlert: nil, now: start, isBusy: false).show
            }
            XCTAssertTrue(shows(Int64(expected) * gb - 1, LowStorageAlert.automatic))
            XCTAssertFalse(shows(Int64(expected) * gb, LowStorageAlert.automatic))
            XCTAssertTrue(shows(19 * gb, 20))
            XCTAssertFalse(shows(21 * gb, 20))
            XCTAssertFalse(shows(0, 0))
        }
    }

    func testOnlyAlertsStrictlyBelowEachEnabledLimit() {
        for limit in [10, 20, 40] {
            let bytes = Int64(limit) * gb
            XCTAssertTrue(decision(bytes - 1, limit: limit).show)
            XCTAssertFalse(decision(bytes, limit: limit).show)
            XCTAssertFalse(decision(bytes + 1, limit: limit).show)
        }
        XCTAssertTrue(decision(0).show)
        XCTAssertFalse(decision(12 * gb).recovered)
    }

    func testOffInvalidLimitsAndFailedReadingsCannotAlertOrRearm() {
        for limit in [0, -1, 30, Int.max] {
            XCTAssertFalse(decision(0, limit: limit).show)
            XCTAssertFalse(decision(Int64.max, limit: limit).recovered)
        }
        for reading: Int64? in [nil, -1] {
            XCTAssertFalse(decision(reading).show)
            XCTAssertFalse(decision(reading).recovered)
            XCTAssertTrue(decision(reading, recovered: true).recovered)
        }
    }

    func testDailyCooldownIncludesClockRollbackAndExactBoundary() {
        for elapsed: TimeInterval in [-1, 0, 86_399] {
            XCTAssertFalse(decision(12 * gb, recovered: true, lastAlert: start, elapsed: elapsed).show)
        }
        XCTAssertTrue(decision(12 * gb, recovered: true, lastAlert: start, elapsed: 86_400).show)
        XCTAssertTrue(decision(12 * gb, recovered: true, lastAlert: start, elapsed: 86_401).show)
    }

    func testTimeAloneAndHoveringAroundTheLimitNeverRearm() {
        for free in [12 * gb, 20 * gb, 24 * gb, 25 * gb - 1] {
            let next = decision(free, lastAlert: start, elapsed: 3 * 86_400)
            XCTAssertFalse(next.recovered)
            XCTAssertFalse(next.show)
        }
    }

    func testRecoveryNeedsFiveGigabytesAndSurvivesUntilNextAlert() {
        for limit in [10, 20, 40] {
            let recovered = decision(Int64(limit + 5) * gb, limit: limit, lastAlert: start, elapsed: 600)
            XCTAssertTrue(recovered.recovered)
            XCTAssertFalse(recovered.show)
            let early = decision(gb, limit: limit, recovered: recovered.recovered,
                                 lastAlert: start, elapsed: 86_399)
            XCTAssertTrue(early.recovered)
            XCTAssertFalse(early.show)
            let next = decision(gb, limit: limit, recovered: early.recovered,
                                lastAlert: start, elapsed: 86_400)
            XCTAssertTrue(next.show)
            XCTAssertFalse(next.recovered)
            XCTAssertFalse(decision(gb, limit: limit, recovered: next.recovered,
                                    lastAlert: start.addingTimeInterval(86_400), elapsed: 3 * 86_400).show)
        }
    }

    func testScanOrCleanDefersWithoutConsumingEligibilityOrRecovery() {
        XCTAssertFalse(decision(12 * gb, busy: true).show)
        XCTAssertTrue(decision(12 * gb).show)
        let recovered = decision(25 * gb, lastAlert: start, elapsed: 600, busy: true)
        XCTAssertTrue(recovered.recovered)
        let deferred = decision(12 * gb, recovered: recovered.recovered, lastAlert: start,
                                elapsed: 86_400, busy: true)
        XCTAssertFalse(deferred.show)
        XCTAssertTrue(deferred.recovered)
        XCTAssertTrue(decision(12 * gb, recovered: deferred.recovered, lastAlert: start, elapsed: 86_400).show)
    }

    func testRestartWithOnlyTheSavedDateRequiresObservedRecovery() {
        XCTAssertFalse(decision(12 * gb, lastAlert: start, elapsed: 7 * 86_400).show)
        let recovered = decision(25 * gb, lastAlert: start, elapsed: 7 * 86_400)
        XCTAssertTrue(decision(12 * gb, recovered: recovered.recovered, lastAlert: start,
                               elapsed: 7 * 86_400 + 600).show)
    }

    func testHiddenReadsWaitTenMinutesAndForegroundKeepsTenSeconds() {
        func due(_ elapsed: TimeInterval, foreground: Bool = false, enabled: Bool = true,
                 reading: Bool = false, last: TimeInterval? = 100) -> Bool {
            LowStorageAlert.shouldRead(isForeground: foreground, enabled: enabled, isReading: reading,
                                      lastRead: last, now: 100 + elapsed)
        }
        XCTAssertTrue(due(0, last: nil))
        for elapsed: TimeInterval in [-1, 0, 10, 599] { XCTAssertFalse(due(elapsed)) }
        XCTAssertTrue(due(600))
        XCTAssertFalse(due(9, foreground: true))
        XCTAssertTrue(due(10, foreground: true))
        XCTAssertFalse(due(600, enabled: false))
        XCTAssertFalse(due(600, enabled: false, last: nil))
        XCTAssertTrue(due(10, foreground: true, enabled: false))
        XCTAssertFalse(due(600, reading: true))
        XCTAssertFalse(due(600, foreground: true, reading: true, last: nil))
        // Closing a foreground window keeps the previous read as the hidden-mode baseline.
        XCTAssertFalse(due(10, foreground: false))
    }
}
