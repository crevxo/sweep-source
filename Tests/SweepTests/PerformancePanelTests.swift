import XCTest
@testable import Sweep

final class PerformancePanelTests: XCTestCase {
    func testHelpersCountOnceAndVisibleChildrenStaySeparate() {
        let table = MemoryMonitor.ProcessTable(Data("""
        10 20 100 40.5
        20 10 50 70.0
        30 10 200 3.0
        31 30 10 1.0
        bogus
        """.utf8))
        let roots: Set<pid_t> = [10, 30]
        let parent = table.usage(10, excluding: roots)
        XCTAssertEqual(parent.0, 150 * 1024)
        XCTAssertEqual(parent.1, 110.5)
        XCTAssertEqual(parent.2, 1)
        let child = table.usage(30, excluding: roots)
        XCTAssertEqual(child.0, 210 * 1024)
        XCTAssertEqual(child.1, 4)
    }

    func testAgentStateFailsClosed() {
        XCTAssertNil(AgentSettings.parse(""))
        XCTAssertNil(AgentSettings.parse("disabled services = {\n  \"test\" => unknown\n}"))
        XCTAssertEqual(AgentSettings.parse("""
        disabled services = {
            "org.example.a" => enabled
            "org.example.b" => disabled
        }
        """), ["org.example.a": true, "org.example.b": false])
    }

    func testHelperOwnershipTriggerAndMissingTargets() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("org.example.sync.plist")
        func agent(_ path: String) throws -> LaunchAgentInfo {
            let plist: [String: Any] = ["Label": "org.example.sync", "StartInterval": 600,
                                        "ProgramArguments": [path, "run"]]
            try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: url)
            return try XCTUnwrap(LaunchAgentInfo.read(url))
        }
        let missing = try agent(dir.path + "/Example.app/Contents/MacOS/Sync")
        XCTAssertEqual(missing.owner, "Example")
        XCTAssertEqual(missing.trigger, "Runs on a schedule")
        XCTAssertTrue(missing.missing)
        XCTAssertFalse(try agent("/Volumes/Unplugged/Sync").missing)
        XCTAssertFalse(try agent("sync").missing)
        XCTAssertFalse(try agent("/bin/sh").canManage(url))
    }

    func testHealthyHelpersAreNotCleanupTargets() {
        let item = ScanItem(name: "Helper", url: URL(fileURLWithPath: "/fake/helper.plist"), size: 100, selected: false)
        let group = ScanGroup(name: "Helpers", icon: "gear", items: [item], isBackgroundHelpers: true)
        XCTAssertTrue(ScanResults.smartCare(junk: [], startup: [group], duplicates: []).isEmpty)
    }
}
