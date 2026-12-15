import XCTest
@testable import Sweep

final class PruneAfterCleanTests: XCTestCase {
    private func item(_ path: String, extra: [String] = []) -> ScanItem {
        ScanItem(name: (path as NSString).lastPathComponent, url: URL(fileURLWithPath: path), size: 10,
                 selected: true, extraURLs: extra.map { URL(fileURLWithPath: $0) })
    }

    func testSmartCareOnlyPreselectsJunk() {
        let junk = ScanGroup(name: "Caches", icon: "x", items: [item("/cache")])
        let startup = ScanGroup(name: "Broken", icon: "x", items: [item("/agent")])
        let copies = ScanGroup(name: "Copies", icon: "x", items: [item("/a"), item("/b")],
                               expanded: true, duplicateKind: .exact)
        let groups = ScanResults.smartCare(junk: [junk], startup: [startup], duplicates: [copies])
        XCTAssertEqual(groups.map(\.noneSelected), [false, true, true])
        XCTAssertEqual(groups.last?.expanded, false)
        XCTAssertTrue(startup.allSelected && copies.allSelected)
    }

    func testOverlappingDuplicateSetDoesNotLeaveSingletonOrClaimOtherPaths() {
        let junk = ScanGroup(name: "Caches", icon: "x", items: [item("/cache")])
        let copies = ScanGroup(name: "Copies", icon: "x", items: [item("/other"), item("/cache/file")],
                               duplicateKind: .exact)
        let later = ScanGroup(name: "More", icon: "x", items: [item("/other")])
        XCTAssertEqual(ScanResults.unique([junk, copies, later]).map(\.name), ["Caches", "More"])
    }

    func testTouchesSamePathChildAndParent() {
        let removed = ScanResults.Removed(["/Users/t/Library/Caches/com.a"])
        XCTAssertTrue(removed.touches(URL(fileURLWithPath: "/Users/t/Library/Caches/com.a")))
        XCTAssertTrue(removed.touches(URL(fileURLWithPath: "/Users/t/Library/Caches/com.a/data/x")))
        XCTAssertTrue(removed.touches(URL(fileURLWithPath: "/Users/t/Library/Caches")))
        XCTAssertFalse(removed.touches(URL(fileURLWithPath: "/Users/t/Library/Caches/com.ab")))
        XCTAssertFalse(removed.touches(URL(fileURLWithPath: "/Users/t/Downloads/big.zip")))
    }

    func testUntouchedRowsStayAndEmptyGroupsGo() {
        let groups = [
            ScanGroup(name: "Caches", icon: "x", items: [item("/Users/t/Library/Caches/com.a"),
                                                         item("/Users/t/Library/Caches/com.b")]),
            ScanGroup(name: "Logs", icon: "x", items: [item("/Users/t/Library/Logs/com.a")])
        ]
        let removed = ScanResults.Removed(["/Users/t/Library/Caches/com.a", "/Users/t/Library/Logs/com.a"])
        let pruned = ScanResults.pruning(groups, removed: removed)
        XCTAssertEqual(pruned.map(\.name), ["Caches"])
        XCTAssertEqual(pruned.first?.items.map(\.name), ["com.b"])
    }

    func testExtraURLCountsAsTouched() {
        let groups = [ScanGroup(name: "Leftovers", icon: "x",
                                items: [item("/Users/t/Library/A", extra: ["/Users/t/Library/B"])])]
        XCTAssertTrue(ScanResults.pruning(groups, removed: ScanResults.Removed(["/Users/t/Library/B"])).isEmpty)
    }

    func testDuplicateSetThatLostACopyIsDroppedWhole() {
        let set = ScanGroup(name: "a.mov", icon: "x",
                            items: [item("/Users/t/Movies/a.mov"), item("/Users/t/Desktop/a.mov"), item("/Users/t/Downloads/a.mov")],
                            duplicateKind: .exact)
        let other = ScanGroup(name: "b.mov", icon: "x",
                              items: [item("/Users/t/Movies/b.mov"), item("/Users/t/Desktop/b.mov")],
                              duplicateKind: .exact)
        let pruned = ScanResults.pruning([set, other], removed: ScanResults.Removed(["/Users/t/Desktop/a.mov"]))
        XCTAssertEqual(pruned.map(\.name), ["b.mov"])
    }

    func testNothingRemovedKeepsEverything() {
        let groups = [ScanGroup(name: "Caches", icon: "x", items: [item("/Users/t/Library/Caches/com.a")])]
        XCTAssertEqual(ScanResults.pruning(groups, removed: ScanResults.Removed([])).count, 1)
    }
}

final class SplitProgressTests: XCTestCase {
    final class Box: @unchecked Sendable { var values: [Double] = [] }

    func testStreamsShareTheBarAndUnknownHoldsPosition() {
        let box = Box()
        let split = SplitProgress({ _, fraction in box.values.append(fraction) }, streams: 2)
        let library = split.stream(0)
        let home = split.stream(1)
        library("a", 0.5)
        home("walking", -1)
        home("comparing", 1)
        SplitProgress.slice(library, 0.5, 0.5)("b", 1)
        XCTAssertEqual(box.values, [0.25, 0.25, 0.75, 1.0])
    }

    func testSliceMapsIntoItsStretch() {
        let box = Box()
        let slice = SplitProgress.slice({ _, f in box.values.append(f) }, 0.4, 0.2)
        slice("x", 0.5)
        slice("y", -1)
        XCTAssertEqual(box.values, [0.5, -1])
    }
}
