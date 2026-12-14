import XCTest
@testable import Sweep

final class BulkSizeTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "BulkSizeTests-\(UUID().uuidString)")
        let fm = FileManager.default
        try fm.createDirectory(at: root.appending(path: "a/b/c"), withIntermediateDirectories: true)
        try fm.createDirectory(at: root.appending(path: "Thing.app/Contents/MacOS"), withIntermediateDirectories: true)
        try Data(count: 5_000).write(to: root.appending(path: "one.bin"))
        try Data(count: 70_000).write(to: root.appending(path: "a/two.bin"))
        try Data(count: 1).write(to: root.appending(path: "a/b/c/three.bin"))
        try Data(count: 300_000).write(to: root.appending(path: "Thing.app/Contents/MacOS/Thing"))
        try Data(count: 9_000).write(to: root.appending(path: "a/.hidden"))
        try Data().write(to: root.appending(path: "empty"))
        // Links must not be followed, or the target would be counted twice.
        try fm.createSymbolicLink(at: root.appending(path: "link-to-file"), withDestinationURL: root.appending(path: "a/two.bin"))
        try fm.createSymbolicLink(at: root.appending(path: "link-to-dir"), withDestinationURL: root.appending(path: "a"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testMatchesEnumerationOnBuiltTree() {
        let bulk = BulkSize.directory(at: root.path)
        XCTAssertNotNil(bulk)
        XCTAssertEqual(bulk, FileUtils.sizeByEnumeration(of: root))
        XCTAssertGreaterThan(bulk ?? 0, 380_000)
    }

    func testMatchesEnumerationOnSystemFramework() throws {
        let framework = URL(fileURLWithPath: "/System/Library/Frameworks/AppKit.framework")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: framework.path))
        XCTAssertEqual(BulkSize.directory(at: framework.path), FileUtils.sizeByEnumeration(of: framework))
    }

    func testMissingFolderFallsBack() {
        XCTAssertNil(BulkSize.directory(at: root.appending(path: "nope").path))
        XCTAssertEqual(FileUtils.size(of: root.appending(path: "nope")), 0)
    }

    func testSizeOfUsesBulkResult() {
        XCTAssertEqual(FileUtils.size(of: root), FileUtils.sizeByEnumeration(of: root))
    }
    /// An app may have 256 files open. Deep folders measured side by side must stay far below that.
    func testDeepFoldersKeepFewFilesOpen() throws {
        let fm = FileManager.default
        let deep = root.appending(path: (0..<60).map { "d\($0)" }.joined(separator: "/"))
        try fm.createDirectory(at: deep, withIntermediateDirectories: true)
        try Data(count: 40_000).write(to: deep.appending(path: "bottom.bin"))
        let expected = FileUtils.sizeByEnumeration(of: root)

        var old = rlimit()
        getrlimit(RLIMIT_NOFILE, &old)
        let used = (try? fm.contentsOfDirectory(atPath: "/dev/fd").count) ?? 20
        var tight = old
        tight.rlim_cur = rlim_t(used + 20)
        setrlimit(RLIMIT_NOFILE, &tight)
        defer { setrlimit(RLIMIT_NOFILE, &old) }
        XCTAssertEqual(BulkSize.directory(at: root.path), expected)
    }

    func testNoPermissionInsideIsSkippedButNotAtTheTop() throws {
        let locked = root.appending(path: "a/b")
        XCTAssertEqual(chmod(locked.path, 0), 0)
        defer { chmod(locked.path, 0o755) }
        XCTAssertEqual(BulkSize.directory(at: root.path), FileUtils.sizeByEnumeration(of: root))
        XCTAssertNil(BulkSize.directory(at: locked.path))
    }

}

extension BulkSizeTests {
    /// Prints both timings on a large read-only folder; the numbers are for reading, the
    /// assertion only checks the totals agree.
    func testBenchmarkAgainstEnumeration() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SWEEP_BENCHMARK"] != nil,
                          "Set SWEEP_BENCHMARK=1 to run.")
        let folder = URL(fileURLWithPath: "/System/Library/PrivateFrameworks")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: folder.path))
        var start = Date()
        let slow = FileUtils.sizeByEnumeration(of: folder)
        let slowTime = Date().timeIntervalSince(start)
        start = Date()
        let fast = BulkSize.directory(at: folder.path)
        let fastTime = Date().timeIntervalSince(start)
        print(String(format: "Folder sizing benchmark: enumeration %.3fs, bulk %.3fs", slowTime, fastTime))
        XCTAssertEqual(fast, slow)
    }
}
