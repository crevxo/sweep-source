import XCTest
@testable import Sweep

final class UpdateAndCoverageTests: XCTestCase {
    private var root: URL!
    override func setUpWithError() throws {
        root = FileUtils.home.resolvingSymlinksInPath().appending(path: "sweep-fixture-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDownWithError() throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    @discardableResult
    private func folder(_ name: String) throws -> URL {
        let url = root.appending(path: name)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCaskMatchesLinkedAppAndChecksItsActualVersion() throws {
        let app = try folder("Applications/Example.app")
        let contents = try folder("Applications/Example.app/Contents")
        let info = ["CFBundleIdentifier": "org.example.app", "CFBundleShortVersionString": "2.0"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: contents.appending(path: "Info.plist"))
        let entry = AppEntry(name: "Example", url: app, bundleID: "org.example.app",
                             version: "2.0", summary: nil, size: 0, lastUsed: nil)
        let record = try folder("demo/1.0")
        let link = record.appending(path: "Example.app")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: app)
        func matches(_ version: String, pinned: Bool = false) -> [AppUpdates.Offer] {
            let cask = AppUpdates.Report.Cask(name: "demo", installed_versions: ["1.0"], current_version: version, pinned: pinned)
            return AppUpdates.offers(.init(casks: [cask]), apps: [entry], room: root)
        }
        XCTAssertTrue(matches("2.1").isEmpty)
        let receipt = try folder("demo/.metadata").appending(path: "INSTALL_RECEIPT.json")
        try Data(#"{"source":{"tap":"someone/else"}}"#.utf8).write(to: receipt)
        XCTAssertTrue(matches("2.1").isEmpty)
        try Data(#"{"source":{"tap":"homebrew/cask"}}"#.utf8).write(to: receipt)
        XCTAssertEqual(matches("2.1,123").first?.installed, "2.0")
        XCTAssertTrue(matches("1.9").isEmpty)
        XCTAssertTrue(matches("2.0").isEmpty)
        XCTAssertTrue(matches("3.0", pinned: true).isEmpty)
        XCTAssertTrue(matches("latest").isEmpty)
        XCTAssertTrue(matches("3.0-beta").isEmpty)
        try FileManager.default.removeItem(at: link)
        XCTAssertTrue(matches("2.1").isEmpty)
    }

    func testRejectsOptionsAndInvalidTokens() {
        for bad in ["", "-f", "../chrome", "foo;bar", "--force", "demo\n", "x/y", "a b"] {
            XCTAssertFalse(AppUpdates.validToken(bad))
        }
    }

    func testProfilesKeepSensitiveDataAndSkipLinks() throws {
        let base = "Library/Application Support/net.imput.helium/"
        let cache = try folder(base + "Profile 2/GPUCache")
        for sensitive in ["Cookies", "Local Storage", "Service Worker/CacheStorage", "History", "IndexedDB"] {
            try folder(base + "Default/" + sensitive)
        }
        let link = root.appending(path: base + "Default/Code Cache")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: cache)
        let sources = ExtraCaches.rules(home: root)
        XCTAssertTrue(sources.allSatisfy { !$0.onByDefault })
        let urls = sources.flatMap(\.sources).compactMap { if case .single(let url) = $0 { return url }; return nil }
        XCTAssertEqual(urls.map(\.path), [cache.path])
        XCTAssertEqual(JunkScanner.openOwner(of: cache, running: ["net.imput.helium": "Helium"]), "Helium")
    }

    func testOnlyOlderKnownBuildCachesOffered() throws {
        let parent = try folder("CachedData")
        let now = Date()
        let old = try folder("CachedData/" + String(repeating: "a", count: 40))
        let newest = try folder("CachedData/" + String(repeating: "b", count: 40))
        let unknown = try folder("CachedData/unrelated")
        for dir in [old, unknown] {
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-150 * 86400)], ofItemAtPath: dir.path)
        }
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-100 * 86400)], ofItemAtPath: newest.path)
        XCTAssertEqual(ExtraCaches.obsolete(parent, now: now).map(\.path), [old.path])
    }

    func testOrphanScanDoesNotExpandUnknownParents() {
        XCTAssertFalse(CaskCatalog.hasFixedParent("~/Library/Application Support/*/*/NativeMessagingHosts/file.json"))
        XCTAssertFalse(CaskCatalog.hasFixedParent("~/Library/?/helper"))
        XCTAssertTrue(CaskCatalog.hasFixedParent("~/Library/Caches/com.example.*"))
    }

    func testProjectProofRequired() {
        for (name, proof) in [("deps", "mix.lock"), (".next", "next.config.ts"), (".dart_tool", "pubspec.yaml"),
                              (".pytest_cache", "pytest.ini"), (".nuxt", "nuxt.config.ts"), (".svelte-kit", "svelte.config.js")] {
            XCTAssertTrue(OldProjectFiles.isRebuildable(name, beside: [proof]))
            XCTAssertFalse(OldProjectFiles.isRebuildable(name, beside: ["notes.txt"]))
        }
    }

    func testLocalHomebrewCheck() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SWEEP_CHECK_BREW"] == "1")
        let apps = FileUtils.children(of: URL(fileURLWithPath: "/Applications")).compactMap { url -> AppEntry? in
            guard url.pathExtension == "app", let (id, version) = AppUpdates.metadata(url) else { return nil }
            return AppEntry(name: url.lastPathComponent, url: url, bundleID: id, version: version,
                            summary: nil, size: 0, lastUsed: nil)
        }
        let offers = try AppUpdates.check(apps)
        print("Homebrew updates detected:", offers.map { $0.name + " " + $0.installed + " → " + $0.target })
    }
}
