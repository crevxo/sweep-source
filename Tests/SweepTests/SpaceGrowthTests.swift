import XCTest
@testable import Sweep

final class SpaceGrowthTests: XCTestCase {
    private let home = "/Users/test"
    private let mb: Int64 = 1_000_000
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ day: Int, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour))!
    }

    private func compare(_ amounts: [String: Int64]) -> [SpaceGrowth.Folder] {
        let current = Dictionary(uniqueKeysWithValues: amounts.map { (home + "/" + $0.key, $0.value * mb) })
        let old = SpaceGrowth.Snapshot(date: date(1), folders: current.mapValues { _ in 0 })
        return SpaceGrowth.compare(current, to: old, home: home)
    }

    func testGrowthThresholdOrderingAndLimit() {
        let folders = compare(["small": 499, "edge": 500, "one": 1000, "two": 2000, "three": 3000, "four": 4000])
        XCTAssertEqual(folders.map(\.path), ["four", "three", "two", "one"].map { home + "/" + $0 })
        XCTAssertEqual(compare(["edge": 500]).first?.growth, 500 * mb)
    }

    func testMissingUnmeasuredAndShrinkingFoldersAreOmitted() {
        let old = SpaceGrowth.Snapshot(date: date(1), folders: [
            home: 0, home + "/gone": 0, home + "/shrinking": 2000 * mb,
            home + "/same": 1000 * mb, home + "/growing": 1000 * mb, "/Users/test-other/outside": 0
        ])
        let current: [String: Int64] = [
            home: 5000 * mb, home + "/unmeasured": 1000 * mb, home + "/shrinking": 1000 * mb,
            home + "/same": 1000 * mb, home + "/growing": 1500 * mb, "/Users/test-other/outside": 1000 * mb
        ]
        XCTAssertEqual(SpaceGrowth.compare(current, to: old, home: home), [
            SpaceGrowth.Folder(path: home + "/growing", growth: 500 * mb)
        ])
    }

    func testDeepestFolderThatAccountsForHalfReplacesItsAncestors() {
        let folders = compare(["Library": 4000, "Library/Developer": 3000, "Library/Developer/builds": 1500,
                               "Downloads": 1000])
        XCTAssertEqual(folders.map(\.path), [home + "/Library/Developer/builds", home + "/Downloads"])
    }

    func testDiffuseGrowthKeepsTheParentAndSuppressesItsDescendants() {
        let folders = compare(["Library": 4000, "Library/a": 1500, "Library/a/deep": 1000, "Library/b": 1500])
        XCTAssertEqual(folders.map(\.path), [home + "/Library"])
    }

    func testTwoChildrenAtHalfCanBothAppearWithoutTheParent() {
        let folders = compare(["Library": 2000, "Library/a": 1000, "Library/b": 1000, "Library-old": 500])
        XCTAssertEqual(folders.map(\.path), [home + "/Library/a", home + "/Library/b", home + "/Library-old"])
    }

    func testHalfRequiresRoundingUpAndUsesGrowthRatherThanTotalSize() {
        let old = SpaceGrowth.Snapshot(date: date(1), folders: [home + "/Library": 9000 * mb, home + "/Library/a": 8900 * mb])
        let current = [home + "/Library": 10_000 * mb + 1, home + "/Library/a": 9400 * mb]
        XCTAssertEqual(SpaceGrowth.compare(current, to: old, home: home).map(\.path), [home + "/Library"])
    }

    func testBaselineIsClosestToSevenCalendarDaysAndExcludesTodayAndFuture() {
        let snapshots = [1, 6, 10, 11].map { SpaceGrowth.Snapshot(date: date($0), folders: [:]) }
        XCTAssertEqual(SpaceGrowth.baseline(snapshots, now: date(10), calendar: calendar)?.date, date(1))
        XCTAssertEqual(SpaceGrowth.baseline([.init(date: date(3), folders: [:])] + snapshots,
                                          now: date(10), calendar: calendar)?.date, date(3))
        XCTAssertNil(SpaceGrowth.baseline(Array(snapshots.suffix(2)), now: date(10), calendar: calendar))
        XCTAssertNil(SpaceGrowth.baseline([], now: date(10), calendar: calendar))
        XCTAssertEqual(SpaceGrowth.baseline([.init(date: date(9, hour: 23), folders: [:])],
                                          now: date(10), calendar: calendar)?.date, date(9, hour: 23))
        let nearby = [SpaceGrowth.Snapshot(date: date(2, hour: 23), folders: [:]),
                      SpaceGrowth.Snapshot(date: date(4, hour: 0), folders: [:])]
        XCTAssertEqual(SpaceGrowth.baseline(nearby, now: date(10), calendar: calendar)?.date, date(4, hour: 0))
    }

    func testRetentionKeepsLatestOfEachCalendarDayAndOnlyEightDays() {
        let snapshots = (1...10).map { SpaceGrowth.Snapshot(date: date($0), folders: [:]) }
        let kept = SpaceGrowth.retained(snapshots + [.init(date: date(10, hour: 23), folders: [:])], calendar: calendar)
        XCTAssertEqual(kept.count, 8)
        XCTAssertEqual(kept.first?.date, date(10, hour: 23))
        XCTAssertEqual(kept.last?.date, date(3))
        XCTAssertEqual(Set(kept.map { calendar.startOfDay(for: $0.date) }).count, 8)
    }

    func testBiggestFoldersAreBoundedAndTiesAreStable() {
        let sizes = Dictionary(uniqueKeysWithValues: (0..<2500).map { (String(format: "/folder/%04d", $0), Int64($0)) })
        let kept = SpaceGrowth.biggest(sizes)
        XCTAssertEqual(kept.count, 2000)
        XCTAssertEqual(kept.values.min(), 500)
        XCTAssertEqual(kept.values.max(), 2499)
        let ties = sizes.mapValues { _ in Int64(1) }
        XCTAssertNotNil(SpaceGrowth.biggest(ties)["/folder/0000"])
        XCTAssertNil(SpaceGrowth.biggest(ties)["/folder/2499"])
    }

    func testNavigationWalksEveryFolderAndRefusesOtherRoots() {
        let root = URL(fileURLWithPath: home, isDirectory: true)
        let folder = root.appending(path: "Library/Developer/builds", directoryHint: .isDirectory)
        XCTAssertEqual(SpaceGrowth.path(to: folder, home: root).map(\.path),
                       [home, home + "/Library", home + "/Library/Developer", home + "/Library/Developer/builds"])
        XCTAssertTrue(SpaceGrowth.path(to: URL(fileURLWithPath: "/Users/test-other/folder", isDirectory: true), home: root).isEmpty)
        XCTAssertTrue(SpaceGrowth.path(to: root, home: root).isEmpty)
    }

    func testRecordingPersistsBoundedSnapshotsAndOmitsDeletedFolders() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sweep-growth-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Library", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let gone = root.appending(path: "gone", directoryHint: .isDirectory)
        let initial = SpaceLensScanner.Tree(nodes: [], index: [:], complete: true, folders: [folder.path: 1000 * mb, gone.path: 0])
        let first = await SpaceGrowth.record(initial, home: root, now: date(1), calendar: calendar)
        XCTAssertNil(first)
        let tree = SpaceLensScanner.Tree(nodes: [], index: [:], complete: true, folders: [folder.path: 2000 * mb, gone.path: 3000 * mb])
        let sameDay = await SpaceGrowth.timeline(tree, home: root, now: date(1, hour: 23), calendar: calendar)
        XCTAssertNil(sameDay?.weekly)
        XCTAssertEqual(sameDay?.changes.first?.folders.first?.growth, 1000 * mb)
        var later = tree
        later.folders[folder.path] = 3000 * mb
        let result = await SpaceGrowth.record(later, home: root, now: date(8), calendar: calendar)
        XCTAssertEqual(result?.since, date(1, hour: 23))
        XCTAssertEqual(result?.folders, [.init(path: folder.path, growth: 1000 * mb)])

        for day in 9...17 {
            _ = await SpaceGrowth.record(later, home: root, now: date(day), calendar: calendar)
        }
        let file = root.appending(path: "Library/Application Support/Sweep/space-growth.json")
        let snapshots = try JSONDecoder().decode([SpaceGrowth.Snapshot].self, from: Data(contentsOf: file))
        XCTAssertEqual(snapshots.count, 8)
        XCTAssertEqual(snapshots.map(\.date), (10...17).reversed().map { date($0) })
        XCTAssertTrue(snapshots.allSatisfy { $0.folders.count <= SpaceGrowth.folderLimit })
    }

    func testIncompleteAndCancelledScansNeverWriteASnapshot() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "sweep-growth-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let tree = SpaceLensScanner.Tree(nodes: [], index: [:], complete: false, folders: [root.path + "/Library": mb])
        let result = await SpaceGrowth.record(tree, home: root, now: date(1), calendar: calendar)
        XCTAssertNil(result)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
        var complete = tree
        complete.complete = true
        let task = Task { () -> SpaceGrowth.Comparison? in
            withUnsafeCurrentTask { $0?.cancel() }
            return await SpaceGrowth.record(complete, home: root, now: date(1), calendar: calendar)
        }
        let cancelled = await task.value
        XCTAssertNil(cancelled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.path))
    }
}
