import XCTest
@testable import Sweep

final class CleanupWorkflowTests: XCTestCase {
    private func item(_ path: String, selected: Bool = true) -> ScanItem {
        ScanItem(name: "Row", url: URL(fileURLWithPath: path), size: 42, selected: selected)
    }

    @MainActor
    func testProgressBurstKeepsTheLastPhase() async {
        let feed = ScanWork.ProgressFeed<String>()
        var seen: [String] = []
        let task = feed.observe { phase in
            seen.append(phase)
            if phase == "Scanning" {
                for _ in 0..<1000 { feed.send("Reading") }
                feed.send("Comparing")
                feed.finish()
            }
        }
        feed.send("Scanning")
        await task.value
        XCTAssertEqual(seen, ["Scanning", "Comparing"])
    }

    func testSingleScanIncludesAppCachesAndOptionalDeveloperFiles() throws {
        let rules = JunkScanner.rules
        XCTAssertEqual(rules.filter(\.isAppCache).map(\.name), ["User Cache Files", "Browser Caches",
            "Additional Browser Profiles", "Desktop App Caches", "Older App Build Caches"])
        for name in ["Xcode Archives", "Old Project Files", "Simulator Devices",
                     "Mail Attachments", "Saved Application State", "Other Caches", "Additional Browser Profiles",
                     "Desktop App Caches", "Older App Build Caches", "Developer Downloads"] {
            XCTAssertFalse(try XCTUnwrap(rules.first { $0.name == name }).onByDefault)
        }
    }

    func testCacheOwnersGroupByBundleNotNameAndIgnoreOtherFiles() {
        let apps = ["com.one": "Browser", "com.two": "Browser"]
        let cache = ScanGroup(name: "Cache", icon: "x", items: [item("/Caches/com.one"), item("/Caches/com.two"),
            item("/Caches/com.closed")], isAppCache: true)
        let other = ScanGroup(name: "Logs", icon: "x", items: [item("/Logs/com.one")])
        let matches = CacheOwner.matches([cache, other], running: apps)
        XCTAssertEqual(Set(matches.map(\.id)), Set(apps.keys))
        XCTAssertEqual(matches.map(\.bytes), [42, 42])
        XCTAssertTrue(CacheOwner.matches([cache], running: [:]).isEmpty)
    }

    func testPreviewSeparatesOpenCachesLoginItemsAndGroupedPaths() {
        var plan = CleanupPlan()
        var groups = [ScanGroup(name: "Cache", icon: "x", items: [item("/Caches/com.one")], isAppCache: true)]
        XCTAssertTrue(ScanResults.excludeOpenCaches(&groups, running: ["com.one": "Open"]))
        XCTAssertFalse(ScanResults.excludeOpenCaches(&groups, running: [:]))
        XCTAssertFalse(groups[0].items[0].selected)
        plan.add(groups[0].items[0], permanent: true)
        plan.add(item("/loginitem/Test"), permanent: true)
        var grouped = item("/a")
        grouped.extraURLs = [URL(fileURLWithPath: "/b")]
        plan.add(grouped, permanent: false)
        grouped.permanentDelete = true
        plan.add(grouped, permanent: false)
        XCTAssertEqual(plan.matching(.trash, search: "B"), ["/b"])
        XCTAssertEqual(plan.matching(.trash, search: ""), ["/a", "/b"])
        XCTAssertEqual(plan.rows[.keep], ["/Caches/com.one"])
        XCTAssertEqual(plan.rows[.disable], ["Row"])
        XCTAssertEqual(plan.rows[.trash], ["/a", "/b"])
        XCTAssertEqual(plan.rows[.erase], ["/a", "/b"])
    }

    func testSystemConfirmationCannotPromiseTrash() {
        for permanent in [false, true] {
            for kind in [AppModel.RemovalKind.trash, .permanent, .mixed] {
                let system = CleanupWording.systemConfirmation(count: 0, permanent: permanent, kind: kind)
                XCTAssertEqual(system.button, "Erase System Junk")
                let mixed = CleanupWording.systemConfirmation(count: 2, permanent: permanent, kind: kind)
                XCTAssertTrue(mixed.button.contains("Erase"))
                XCTAssertFalse(mixed.title.contains("Trash"))
            }
        }
    }

    func testSystemSelectionSurvivesRetriesAndAnEmptyChoice() {
        var selection = SystemJunkSelection()
        selection.refresh(available: ["system-caches", "rotated-logs", "document-versions"])
        selection.toggle("system-caches")
        selection.toggle("document-versions")
        selection.refresh(available: ["system-caches", "rotated-logs", "document-versions"])
        XCTAssertEqual(selection.keys, ["rotated-logs", "document-versions"])
        selection.toggle("rotated-logs")
        selection.toggle("document-versions")
        selection.refresh(available: ["snapshots"])
        XCTAssertTrue(selection.keys.isEmpty)
        selection.toggle("snapshots")
        selection.refresh(available: ["snapshots"])
        XCTAssertEqual(selection.keys, ["snapshots"])
        selection.refresh(available: SystemJunkSelection.defaults)
        XCTAssertTrue(selection.keys.isEmpty)
    }

    func testExplicitExclusionsAreIndependentOfRecommendationLimit() throws {
        let suite = "org.sweep.memory-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(Dictionary(uniqueKeysWithValues: (0..<500).map { ("/auto/\($0)", 2) }), forKey: "sweep.unchecked.v1")
        var memory = SelectionMemory(defaults: defaults)
        for i in 0...500 { memory.record(item("/manual/\(i)", selected: false), always: true) }
        var reload = SelectionMemory(defaults: defaults)
        XCTAssertTrue(reload.remembers(item("/auto/499")))
        for i in 0...500 { XCTAssertTrue(reload.remembers(item("/manual/\(i)"))) }
        reload.record(item("/manual/500"))
        XCTAssertFalse(SelectionMemory(defaults: defaults).remembers(item("/manual/500")))
    }

    func testRepeatedOptOutPersistsAndCanBeReversed() throws {
        let suite = "org.sweep.memory-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var memory = SelectionMemory(defaults: defaults)
        let first = item("/cache", selected: false)
        memory.record(first)
        memory.record(first)
        XCTAssertFalse(memory.remembers(first))
        memory.record(item("/cache", selected: false))
        var reload = SelectionMemory(defaults: defaults)
        let group = ScanGroup(name: "Caches", icon: "x", items: [item("/cache"), item("/other")])
        XCTAssertEqual(reload.applying(to: [group])[0].items.map(\.selected), [false, true])
        reload.record(item("/cache"))
        XCTAssertFalse(reload.remembers(first))
    }
}
