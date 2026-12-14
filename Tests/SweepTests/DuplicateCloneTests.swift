import XCTest
@testable import Sweep

final class DuplicateCloneTests: XCTestCase {
    private var root: URL!
    private let size = 2 * 1024 * 1024

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "DuplicateCloneTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    private func makeOriginal() throws -> URL {
        let url = root.appending(path: "original.bin")
        var bytes = [UInt8](repeating: 0, count: size)
        for index in bytes.indices { bytes[index] = UInt8(truncatingIfNeeded: index &* 31 &+ 7) }
        try Data(bytes).write(to: url)
        try setDate(url, daysAgo: 30)
        return url
    }

    private func setDate(_ url: URL, daysAgo: Double) throws {
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-daysAgo * 86_400)],
                                              ofItemAtPath: url.path)
    }

    private func clone(_ source: URL, as name: String) throws -> URL {
        let url = root.appending(path: name)
        guard copyfile(source.path, url.path, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0 else {
            throw XCTSkip("This volume cannot clone files.")
        }
        return url
    }

    private func realCopy(_ source: URL, as name: String) throws -> URL {
        let url = root.appending(path: name)
        try Data(contentsOf: source).write(to: url)   // new blocks, not a clone
        return url
    }

    func testCloneStartsUntickedAndRealCopyTicked() throws {
        let original = try makeOriginal()
        let cloned = try clone(original, as: "cloned.bin")
        let copied = try realCopy(original, as: "copied.bin")
        try setDate(cloned, daysAgo: 10)
        try setDate(copied, daysAgo: 5)
        try XCTSkipIf(DuplicateScanner.contentIdentifier(original) == nil, "No content identifiers here.")

        let group = try XCTUnwrap(DuplicateScanner.exactGroup([copied, cloned, original], size: Int64(size)))
        let byName = Dictionary(uniqueKeysWithValues: group.items.map { ($0.name, $0) })
        XCTAssertEqual(byName["original.bin"]?.isKeeper, true)
        XCTAssertEqual(byName["cloned.bin"]?.selected, false)
        XCTAssertEqual(byName["copied.bin"]?.selected, true)
        XCTAssertEqual(group.selectedTotal, Int64(size))
    }

    func testSetOfOnlyClonesIsNotReported() throws {
        let original = try makeOriginal()
        let cloned = try clone(original, as: "cloned.bin")
        try XCTSkipIf(DuplicateScanner.contentIdentifier(original) == nil, "No content identifiers here.")
        XCTAssertNil(DuplicateScanner.exactGroup([original, cloned], size: Int64(size)))
    }

    func testRealCopiesAreAllOffered() throws {
        let original = try makeOriginal()
        let copied = try realCopy(original, as: "copied.bin")
        let group = try XCTUnwrap(DuplicateScanner.exactGroup([original, copied], size: Int64(size)))
        XCTAssertEqual(group.items.filter(\.selected).map(\.name), ["copied.bin"])
    }
    func testClonesUnrelatedToTheKeeperAreOffered() throws {
        let original = try makeOriginal()
        let second = try realCopy(original, as: "second.bin")
        try setDate(second, daysAgo: 10)
        let third = try clone(second, as: "third.bin")
        try setDate(third, daysAgo: 5)
        try XCTSkipIf(DuplicateScanner.contentIdentifier(original) == nil, "No content identifiers here.")
        let group = try XCTUnwrap(DuplicateScanner.exactGroup([original, second, third], size: Int64(size)))
        XCTAssertEqual(group.items.filter(\.selected).map(\.name), ["second.bin", "third.bin"])
    }

}
