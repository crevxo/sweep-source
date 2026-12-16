import XCTest
import CryptoKit
import AppKit
@testable import Sweep

final class SafetyRegressionTests: XCTestCase {
    private var directory: URL!
    private var exclusions: [String] = []

    override func setUpWithError() throws {
        // Inside the real home, because the safety rules refuse anything outside it: a test
        // elsewhere could pass for that reason and not the one it means to check.
        directory = FileUtils.home.standardizedFileURL.resolvingSymlinksInPath().appending(path: ".sweep-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        exclusions = SafetyList.userProtectedPaths
    }

    override func tearDownWithError() throws {
        SafetyList.userProtectedPaths = exclusions
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    func testWorkingBackgroundJobIsNeverALeftover() throws {
        func job(_ name: String, _ arguments: [String]) throws -> URL {
            let url = directory.appendingPathComponent(name + ".plist")
            try PropertyListSerialization.data(fromPropertyList: ["Label": name, "ProgramArguments": arguments], format: .xml, options: 0).write(to: url)
            return url
        }
        let working = try job("com.santi.psdigest", ["/usr/bin/caffeinate", "-i", "/nowhere/python"])
        let broken = try job("com.gone.helper", ["/nowhere/helper"])
        let unreadable = directory.appendingPathComponent("com.odd.job.plist")
        try Data("not a plist".utf8).write(to: unreadable)

        XCTAssertTrue(OrphanScanner.isWorkingJob(working, in: "Library/LaunchAgents"))
        XCTAssertTrue(OrphanScanner.isWorkingJob(unreadable, in: "Library/LaunchAgents"), "unsure means keep")
        XCTAssertFalse(OrphanScanner.isWorkingJob(broken, in: "Library/LaunchAgents"))
        XCTAssertFalse(OrphanScanner.isWorkingJob(working, in: "Library/Preferences"))
    }

    func testUninstallWarnsAboutJobsThatUseTheApp() throws {
        let agents = directory.appendingPathComponent("LaunchAgents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        let app = directory.appendingPathComponent("Helium.app", isDirectory: true)
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        let script = directory.appendingPathComponent("ps_digest.py")
        try Data("subprocess.run(['open', '-a', '\(app.path)'])".utf8).write(to: script)
        let chromeScript = directory.appendingPathComponent("old.py")
        try Data("p.chromium.launch(channel=\"chrome\")".utf8).write(to: chromeScript)
        for (label, arguments) in [("com.santi.psdigest", ["/usr/bin/caffeinate", "-i", "/usr/bin/python3", script.path]),
                                   ("com.santi.old", ["/usr/bin/python3", chromeScript.path]),
                                   ("com.other.job", ["/usr/bin/true"])] {
            try PropertyListSerialization.data(fromPropertyList: ["Label": label, "ProgramArguments": arguments], format: .xml, options: 0)
                .write(to: agents.appendingPathComponent(label + ".plist"))
        }

        let jobs = OrphanScanner.scheduledJobs(folders: [agents], crontab: nil)
        XCTAssertEqual(OrphanScanner.jobsDepending(on: app, bundleID: "net.imput.helium", jobs: jobs), ["com.santi.psdigest"])
        XCTAssertEqual(OrphanScanner.jobsDepending(on: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                                                   bundleID: "com.google.Chrome", jobs: jobs), ["com.santi.old"])
        XCTAssertEqual(OrphanScanner.jobsDepending(on: URL(fileURLWithPath: "/Applications/Notes.app"), bundleID: nil, jobs: jobs), [])
    }

    func testJobWarningSkipsOwnJobsAndFollowsShellCommandsNamesAndCron() throws {
        let agents = directory.appendingPathComponent("LaunchAgents")
        let work = directory.appendingPathComponent("work dir")
        let support = directory.appendingPathComponent("Support/Curfew")
        for folder in [agents, work, support] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let discord = URL(fileURLWithPath: "/Applications/Discord.app"), curfew = URL(fileURLWithPath: "/Applications/Curfew.app")
        try Data("tell application \"Discord\" to quit\nconfig = {\"chrome\": 1}".utf8).write(to: work.appendingPathComponent("run.sh"))
        try Data("#!/bin/bash".utf8).write(to: support.appendingPathComponent("wrapper.sh"))
        let plists: [(String, [String: Any])] = [
            ("com.curfew.login", ["ProgramArguments": [curfew.path + "/Contents/MacOS/Curfew"]]),
            ("com.curfew.close", ["ProgramArguments": ["/bin/bash", support.path + "/wrapper.sh", "--app", discord.path]]),
            ("com.me.shell", ["ProgramArguments": ["/bin/sh", "-c", "cd '\(work.path)' && ./run.sh"]]),
            ("com.me.relative", ["ProgramArguments": ["/bin/sh", "run.sh"], "WorkingDirectory": work.path]),
        ]
        for (label, body) in plists {
            try PropertyListSerialization.data(fromPropertyList: body.merging(["Label": label]) { a, _ in a }, format: .binary, options: 0)
                .write(to: agents.appendingPathComponent(label + ".plist"))
        }
        let jobs = OrphanScanner.scheduledJobs(folders: [agents], crontab: "# note\n0 6 * * * open -a \"Discord\"\n")

        // Curfew's own login item and the job that runs from its support files are not warnings about Curfew.
        XCTAssertEqual(OrphanScanner.jobsDepending(on: curfew, bundleID: "com.curfew", name: "Curfew", own: [support], jobs: jobs), [])
        // The same close job does depend on Discord, as do scripts reached through a shell and by name.
        XCTAssertEqual(OrphanScanner.jobsDepending(on: discord, bundleID: "com.hnc.Discord", name: "Discord", jobs: jobs),
                       ["com.curfew.close", "com.me.relative", "com.me.shell", "cron: 0 6 * * * open -a \"Discord\""])
        // A quoted "chrome" that is not a browser channel is not a dependency on Chrome.
        XCTAssertEqual(OrphanScanner.jobsDepending(on: URL(fileURLWithPath: "/Applications/Google Chrome.app"),
                                                   bundleID: "com.google.Chrome", name: "Google Chrome", jobs: jobs), [])
    }

    private func run(_ request: CleanupWorker.Request) -> CleanupWorker.Result {
        var request = request
        request.trashHome = directory
        return CleanupWorker.run(request)
    }

    private func file(_ name: String, bytes: Data = Data(repeating: 42, count: 4096)) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try bytes.write(to: url)
        return url
    }

    func testFullDiskAccessProbeDoesNotDependOnOneDatabasePath() throws {
        let missing = directory.appendingPathComponent("absent/TCC.db")
        let available = try file("protected-fixture.db")
        XCTAssertFalse(FileUtils.canOpenAny([missing]))
        XCTAssertTrue(FileUtils.canOpenAny([missing, available]))
        XCTAssertFalse(FileUtils.fullDiskAccessProbes(osMajor: 27).contains { $0.lastPathComponent == "TCC.db" })
        XCTAssertTrue(FileUtils.fullDiskAccessProbes(osMajor: 26).contains { $0.lastPathComponent == "TCC.db" })
    }

    func testDifferentUnsampledBytesAreNotDuplicates() throws {
        let original = Data(repeating: 0, count: 1_048_576)
        var changed = original
        changed[262_144] = 1
        let a = try file("a", bytes: original)
        let b = try file("b", bytes: changed)
        let c = try file("c", bytes: original)
        XCTAssertNotNil(DuplicateScanner.fingerprint(a))
        XCTAssertNotEqual(DuplicateScanner.fingerprint(a), DuplicateScanner.fingerprint(b))
        XCTAssertEqual(DuplicateScanner.fingerprint(a), DuplicateScanner.fingerprint(c))
        let confirmed = DuplicateScanner.confirmedDuplicates([a, b, c])
        XCTAssertEqual(confirmed.count, 1)
        XCTAssertEqual(Set(try XCTUnwrap(confirmed.first)), Set([a, c]))
        XCTAssertNil(DuplicateScanner.fingerprint(directory.appendingPathComponent("missing")))
    }

    func testProtectedParentAndSymlinkCannotBypassExclusions() throws {
        let protected = try file("folder/important")
        SafetyList.userProtectedPaths = [protected.path]
        XCTAssertTrue(SafetyList.isProtected(protected.deletingLastPathComponent()))
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: protected)
        XCTAssertTrue(SafetyList.isProtected(alias))
        XCTAssertTrue(SafetyList.isProtected(FileUtils.home.appending(path: "Library/Group Containers")))
        XCTAssertTrue(SafetyList.isProtected(URL(fileURLWithPath: FileUtils.home.path + "-other/file")))
    }

    func testParentContainingVaultIsNotRemoved() throws {
        let vault = try file("data/Bitwarden/vault")
        let parent = directory.appendingPathComponent("data")
        let result = run(.init(nodes: [SpaceNode(name: "data", url: parent,
            size: 4096, isDirectory: true, selected: true)], permanent: true))
        XCTAssertEqual(result.removed, 0)
        XCTAssertEqual(result.bytes, 0)
        XCTAssertEqual(result.nodes.count, 1)
        XCTAssertEqual(result.entries.first?.message, "password manager data")
        // The message names the thing inside that stopped it, and points Finder at it.
        let failure = try XCTUnwrap(result.failures.first)
        XCTAssertEqual(failure.name, "data")
        XCTAssertEqual(failure.blockedBy?.lastPathComponent, "Bitwarden")
        XCTAssertTrue(failure.explanation.contains("“Bitwarden”"))
        XCTAssertNotNil(failure.nextStep)
        XCTAssertTrue(FileUtils.exists(vault))
    }

    func testPartialGroupKeepsFailedPathsAndCountsOnlySuccess() throws {
        let good = try file("good")
        let protected = try file("protected")
        SafetyList.userProtectedPaths = [protected.path]
        let expected = FileUtils.size(of: good)
        let group = ScanGroup(name: "Mixed", icon: "folder", items: [ScanItem(name: "Mixed",
            url: good, size: expected * 2, selected: true, extraURLs: [protected])])
        let result = run(.init(groups: [group], permanent: true))
        XCTAssertFalse(FileUtils.exists(good), result.failures.map(\.reason).joined(separator: "; "))
        XCTAssertTrue(FileUtils.exists(protected))
        XCTAssertEqual(result.bytes, expected)
        XCTAssertEqual(result.groups.first?.items.first?.url, protected)
        XCTAssertEqual(result.failures.count, 1)
    }

    private func app(identifier: String = "org.sweep.fixture") throws -> URL {
        let url = directory.appendingPathComponent("Example.app")
        let plist: [String: Any] = ["CFBundleIdentifier": identifier,
            "CFBundleExecutable": "Example", "CFBundlePackageType": "APPL"]
        _ = try file("Example.app/Contents/Info.plist", bytes:
            PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
        _ = try file("Example.app/Contents/MacOS/Example")
        return url
    }

    func testPagesUninstallTrashesPrivateFilesButKeepsDocuments() throws {
        let id = "com.apple.Pages"
        let url = try app(identifier: id)
        let cache = try file("Library/Caches/" + id)
        let document = try file("Library/Containers/" + id + "/Data/Documents/Draft.pages")
        let container = directory.appending(path: "Library/Containers/" + id)
        var entry = AppEntry(name: "Pages", url: url, bundleID: id, version: nil,
                             summary: nil, size: FileUtils.size(of: url), lastUsed: nil)
        entry.leftovers = [cache, container]
        let result = run(.init(apps: [entry], selectedApps: [entry.id]))
        XCTAssertEqual(result.uninstalledIDs, [id])
        XCTAssertFalse(FileUtils.exists(url))
        XCTAssertFalse(FileUtils.exists(cache))
        XCTAssertTrue(FileUtils.exists(document))
        XCTAssertEqual(result.entries.filter { $0.status == .trashed }.count, 2)
    }

    func testLegacyPagesRespectsExclusions() throws {
        let url = try app(identifier: "com.apple.iWork.Pages")
        XCTAssertTrue(SafetyList.canUninstall(url))
        SafetyList.userProtectedPaths = [url.path]
        XCTAssertFalse(SafetyList.canUninstall(url))
        XCTAssertFalse(SafetyList.isIWorkApp("com.apple.Pages.helper"))
    }

    func testFailedAppUninstallLeavesDataAndRowIntact() throws {
        let url = try app(identifier: "com.apple.fixture")
        let support = try file("support/data")
        var entry = AppEntry(name: "Example", url: url, bundleID: "com.apple.fixture",
            version: nil, summary: nil, size: FileUtils.size(of: url), lastUsed: nil)
        entry.leftovers = [support]
        let result = run(.init(apps: [entry], selectedApps: [entry.id], permanent: true))
        XCTAssertEqual(result.apps.count, 1)
        XCTAssertEqual(result.bytes, 0)
        XCTAssertEqual(result.removed, 0)
        XCTAssertTrue(FileUtils.exists(support))
        XCTAssertTrue(FileUtils.exists(url))
    }

    func testSuccessfulAppUninstallRetainsFailedTraceDetails() throws {
        let url = try app()
        XCTAssertTrue(SafetyList.canUninstall(url), SafetyList.protectionReason(for: url) ?? "Bundle validation failed")
        let support = try file("support/data")
        SafetyList.userProtectedPaths = [support.path]
        let size = FileUtils.size(of: url)
        var entry = AppEntry(name: "Example", url: url, bundleID: "org.sweep.fixture",
            version: nil, summary: nil, size: size, lastUsed: nil)
        entry.leftovers = [support]
        let result = run(.init(apps: [entry], selectedApps: [entry.id], permanent: true))
        XCTAssertFalse(FileUtils.exists(url))
        XCTAssertTrue(FileUtils.exists(support))
        XCTAssertEqual(result.bytes, size)
        XCTAssertEqual(result.groups.first?.items.first?.url, support)
        XCTAssertEqual(result.uninstalledIDs, ["org.sweep.fixture"])
    }

    func testCompleteUninstallRemovesExclusiveLeftoversAndKeepsOtherAppsClaims() throws {
        try completeUninstall(permanent: true)
        try completeUninstall(permanent: false)
    }

    private func completeUninstall(permanent: Bool) throws {
        let token = UUID().uuidString
        let name = "SweepFixture-" + token
        let identifier = "org.sweep.fixture." + token
        let apps = FileUtils.home.appendingPathComponent("Applications/.sweep-fixture-" + token)
        let support = FileUtils.home.appendingPathComponent("Library/Application Support/" + name)
        let cache = FileUtils.home.appendingPathComponent("Library/Caches/" + identifier)
        let preferences = FileUtils.home.appendingPathComponent("Library/Preferences/" + identifier + ".plist")
        let fixtures = [apps, support, cache, preferences]
        defer { for fixture in fixtures where FileUtils.exists(fixture) { try? FileManager.default.removeItem(at: fixture) } }

        func write(_ url: URL, data: Data = Data("fixture data".utf8)) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url)
        }
        func makeApp(_ folder: String, id: String) throws -> URL {
            let app = apps.appendingPathComponent(folder).appendingPathComponent(name + ".app")
            let plist = ["CFBundleIdentifier": id, "CFBundleExecutable": "Fixture", "CFBundlePackageType": "APPL"]
            try write(app.appendingPathComponent("Contents/Info.plist"), data:
                PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0))
            try write(app.appendingPathComponent("Contents/MacOS/Fixture"))
            return app
        }
        let primary = try makeApp("primary", id: identifier)
        let other = try makeApp("other", id: identifier + ".other")
        try write(support.appendingPathComponent("shared data"))
        try write(cache.appendingPathComponent("cache data"))
        try write(preferences)
        let inventory = AppScanner.installedApps(roots: [apps])
        XCTAssertTrue(inventory.complete)
        XCTAssertEqual(Set(inventory.urls.map(\.path)), Set([primary.path, other.path]))
        let entries = AppScanner.collect(progress: { _, _ in }, inventory: inventory)
        let entry = try XCTUnwrap(entries.first { $0.url.path == primary.path })
        XCTAssertEqual(Set(entry.leftovers.map(\.path)), Set([cache.path, preferences.path]))
        XCTAssertEqual(entry.sharedFiles.map(\.path), [support.path])
        XCTAssertTrue(entry.ownershipVerified)
        let expectedBytes = FileUtils.size(of: primary) + FileUtils.size(of: cache) + FileUtils.size(of: preferences)
        let otherIdentity = FileIdentity.read(other)
        let result = run(.init(apps: entries, selectedApps: [entry.id], permanent: permanent))
        XCTAssertTrue(result.failures.isEmpty, result.failures.map(\.reason).joined(separator: "; "))
        XCTAssertFalse(FileUtils.exists(primary))
        XCTAssertFalse(FileUtils.exists(cache))
        XCTAssertFalse(FileUtils.exists(preferences))
        XCTAssertEqual(try Data(contentsOf: support.appendingPathComponent("shared data")), Data("fixture data".utf8))
        XCTAssertEqual(FileIdentity.read(other), otherIdentity)
        XCTAssertEqual(result.apps.map { $0.url.path }, [other.path])
        XCTAssertEqual(result.uninstalledIDs, [identifier])
        XCTAssertEqual(result.bytes, expectedBytes)
        XCTAssertEqual(result.entries.filter { $0.status == (permanent ? .erased : .trashed) }.count, 3)
        XCTAssertEqual(result.trashed, permanent ? 0 : expectedBytes)
        XCTAssertTrue(result.entries.contains { $0.originalPath == support.path && $0.status == .skipped })
        XCTAssertTrue(result.groups.isEmpty)
    }

    func testSensitiveCategoriesAreNotPreselected() throws {
        let names = ["Xcode Archives", "Broken Downloads"]
        for name in names {
            let rule = try XCTUnwrap(JunkScanner.rules.first { $0.name == name })
            XCTAssertFalse(rule.onByDefault)
        }
    }

    func testSharedFolderOverlapIncludesParentsButNotSimilarNames() {
        let parent = directory.appendingPathComponent("vendor")
        XCTAssertTrue(CaskCatalog.overlaps(parent, parent.appendingPathComponent("OtherApp")))
        XCTAssertFalse(CaskCatalog.overlaps(parent, directory.appendingPathComponent("vendor-other")))
    }

    func testIndexedPathChecksMatchOriginalAndBenchmark() throws {
        let directory = try XCTUnwrap(self.directory)
        let protected = try file("actual/data")
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: protected.deletingLastPathComponent())
        let claims = (0..<180).map { directory.appendingPathComponent("vendor\($0)/data") } + [protected]
        let queries = (0..<80).map { directory.appendingPathComponent("vendor\($0 * 3)") }
            + [alias, directory, directory.appendingPathComponent("vendor0-other"), protected]
        let start = ProcessInfo.processInfo.systemUptime
        let expected = queries.map { query in claims.contains { CaskCatalog.overlaps(query, $0) } }
        let oldTime = ProcessInfo.processInfo.systemUptime - start
        let indexedStart = ProcessInfo.processInfo.systemUptime
        let index = PathIndex(claims)
        let actual = queries.map { index.overlaps($0) }
        let newTime = ProcessInfo.processInfo.systemUptime - indexedStart
        XCTAssertEqual(actual, expected)
        print(String(format: "Path overlap benchmark (including index setup): before %.4fs, after %.4fs", oldTime, newTime))
    }

    func testCancellationReachesDetachedWorker() async throws {
        let task = Task {
            await ScanWork.run {
                for _ in 0..<500 {
                    if ScanWork.isCancelled { return true }
                    Thread.sleep(forTimeInterval: 0.01)
                }
                return false
            }
        }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        let stopped = await task.value
        XCTAssertTrue(stopped)
    }

    func testStopAfterItemLeavesNextFileUntouched() throws {
        let first = try file("first")
        let second = try file("second")
        let stop = ScanWork.Cancellation()
        let items = [first, second].map { ScanItem(name: $0.lastPathComponent, url: $0, size: 4096, selected: true) }
        let result = run(.init(groups: [ScanGroup(name: "Files", icon: "doc", items: items)],
            permanent: true, stop: stop, progress: { if $0.completed == 1 { stop.cancel() } }))
        XCTAssertFalse(FileUtils.exists(first))
        XCTAssertTrue(FileUtils.exists(second))
        XCTAssertTrue(result.stopped)
        XCTAssertEqual(result.entries.map(\.status), [.erased, .skipped])
    }

    func testKeepSettingsPreservesAppDataButRemovesCaches() throws {
        let bundle = try app()
        let settings = try file("Library/Preferences/org.sweep.fixture.plist")
        let cache = try file("Library/Caches/org.sweep.fixture/data")
        var entry = AppEntry(name: "Example", url: bundle, bundleID: "org.sweep.fixture",
            version: nil, summary: nil, size: FileUtils.size(of: bundle), lastUsed: nil)
        entry.leftovers = [settings, cache]
        let result = run(.init(apps: [entry], selectedApps: [entry.id], permanent: true, keepSettings: true))
        XCTAssertFalse(FileUtils.exists(bundle))
        XCTAssertFalse(FileUtils.exists(cache))
        XCTAssertTrue(FileUtils.exists(settings))
        XCTAssertTrue(result.entries.contains { $0.originalPath == settings.path && $0.status == .skipped })
    }

    func testRestoreRefusesOverwriteAndPreservesIdentity() throws {
        let trashed = try file("mock-trash/original")
        let destination = try file("restored/original", bytes: Data("newer work".utf8))
        let entry = CleanupEntry(originalPath: destination.path, trashPath: trashed.path,
            identity: FileIdentity.read(trashed), bytes: 4096, status: .trashed)
        XCTAssertThrowsError(try entry.restore())
        XCTAssertEqual(try Data(contentsOf: destination), Data("newer work".utf8))
        try FileManager.default.removeItem(at: destination)
        try entry.restore()
        XCTAssertTrue(FileUtils.exists(destination))
        XCTAssertFalse(FileUtils.exists(trashed))
        XCTAssertEqual(FileIdentity.read(destination), entry.identity)
    }

    func testRestoreRejectsDifferentTrashItem() throws {
        let original = try file("original")
        let replacement = try file("replacement")
        let entry = CleanupEntry(originalPath: directory.appendingPathComponent("restored").path,
            trashPath: replacement.path, identity: FileIdentity.read(original), status: .trashed)
        XCTAssertThrowsError(try entry.restore())
        XCTAssertTrue(FileUtils.exists(replacement))
    }

    func testSupportPathsDoNotCountDuplicatesOrChildrenTwice() throws {
        let child = try file("support/cache/file")
        let parent = child.deletingLastPathComponent().deletingLastPathComponent()
        let alternate = URL(fileURLWithPath: parent.path + "//")
        let paths = AppScanner.uniqueSupportPaths([child, parent, alternate])
        XCTAssertEqual(paths.count, 1)
        XCTAssertEqual(PathIndex.canonical(paths[0]), PathIndex.canonical(parent))
        XCTAssertFalse(FileUtils.displayPath(alternate).contains("//"))
    }

    @MainActor
    func testHistoryDoesNotCountTrashTwice() async throws {
        let suite = "org.sweep.history-test." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActivityStore(defaults: defaults, historyDirectory: directory.appendingPathComponent("history"))
        let identity = FileIdentity(device: 1, inode: 42)
        let entry = CleanupEntry(originalPath: "/example/file", trashPath: "/example/.Trash/file",
            identity: identity, bytes: 4096, status: .trashed)
        var moved = CleanupWorker.Result()
        moved.bytes = 4096
        moved.trashed = 4096
        moved.removed = 1
        moved.entries = [entry]
        await store.add(moved, kind: "Personal Files")
        XCTAssertEqual(store.lifetimeBytes, 0)
        XCTAssertEqual(store.pendingTrashBytes, 4096)
        var erased = CleanupWorker.Result()
        erased.bytes = 4096
        erased.removed = 1
        erased.entries = [CleanupEntry(originalPath: "/example/.Trash/file", identity: identity, bytes: 4096, status: .erased)]
        await store.add(erased, kind: "Trash")
        XCTAssertEqual(store.lifetimeBytes, 4096)
        XCTAssertEqual(store.pendingTrashBytes, 0)
        await store.loadDetails(store.records[1].id)
        XCTAssertFalse(store.records[1].entries![0].canRestore)
        XCTAssertEqual(store.byKind().first?.kind, "Trash")
        let reloaded = ActivityStore(defaults: defaults, historyDirectory: directory.appendingPathComponent("history"))
        await reloaded.ready()
        XCTAssertEqual(reloaded.lifetimeBytes, 4096)
    }

    func testRemovalLogRejectsMalformedValuesAndPreservesPaths() {
        let path = "/Library/Caches/a|b\nc"
        let encoded = Data(path.utf8).base64EncodedString()
        let entries = PrivilegedHelper.parseRemovalLog("removed=4|\(encoded)\rfailed=0|\(encoded)\rremoved=9223372036854775807|\(encoded)\nremoved=-1|\(encoded)\nremoved=4|bad")
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].originalPath, path)
        XCTAssertEqual(entries[0].bytes, 4096)
        XCTAssertEqual(entries[0].status, .erased)
        XCTAssertEqual(entries[1].status, .failed)
        XCTAssertEqual(entries[1].bytes, 0)
    }

    func testLegacyHistoryDecodesWithoutInventedRecoveryPaths() throws {
        let raw = Data("{\"id\":\"E9CA7029-04E5-4F68-AB52-213631CB2F7B\",\"date\":0,\"bytes\":100,\"items\":1,\"kind\":\"Applications\"}".utf8)
        let record = try JSONDecoder().decode(CleanRecord.self, from: raw)
        XCTAssertNil(record.entries)
        XCTAssertNil(record.reclaimedBytes)
    }

    func testHealthRequiresSustainedLoadAndGrowingSwap() {
        var normal = HealthTrend()
        for time in stride(from: 0.0, through: 60.0, by: 2) {
            let assessment = normal.record(cpu: time == 60 ? 1 : 0.1, memory: 0.95, pressure: 0,
                swap: 16 * 1024 * 1024 * 1024, at: time)
            XCTAssertFalse(assessment.sustainedCPU)
            XCTAssertFalse(assessment.memoryStrained)
        }
        var busy = HealthTrend()
        var assessment = HealthAssessment()
        for time in stride(from: 0.0, through: 60.0, by: 2) {
            assessment = busy.record(cpu: 0.95, memory: 0.95, pressure: 0, swap: Int64(time) * 2 * 1024 * 1024, at: time)
        }
        XCTAssertTrue(assessment.sustainedCPU)
        XCTAssertTrue(assessment.memoryStrained)
        XCTAssertTrue(busy.record(cpu: 0.1, memory: 0.5, pressure: 0, swap: 0, at: 120).warmingUp)
    }

    func testSimilarPhotosRequireSelection() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32,
            pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        memset(bitmap.bitmapData, 100, bitmap.bytesPerRow * bitmap.pixelsHigh)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
        let first = try file("first.png", bytes: png)
        let second = try file("second.png", bytes: png)
        let groups = DuplicateScanner.similarImageGroups([(first, 100_000), (second, 90_000)], alreadyMatched: [])
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups.flatMap(\.items).allSatisfy { !$0.selected })
    }

    func testHelperMissingReceiptsAndRemovalFailure() throws {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/sweep-privileged.sh")
        let isolated = try String(contentsOf: source, encoding: .utf8)
            .replacingOccurrences(of: "/Library/", with: directory.path + "/Library/")
            .replacingOccurrences(of: "/private/var/", with: directory.path + "/private/var/")
        let script = try file("helper.sh", bytes: Data(isolated.utf8))
        let trace = try file("Library/Application Support/org.sweep.fixture/data")
        func run(_ operation: String, environment: [String: String]? = nil) throws -> (Int32, String) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [script.path, operation, "org.sweep.fixture"]
            var environment = environment ?? ProcessInfo.processInfo.environment
            environment["TMPDIR"] = directory.path
            process.environment = environment
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }
        let listing = try run("app-traces")
        XCTAssertEqual(listing.0, 0)
        XCTAssertTrue(listing.1.contains("org.sweep.fixture"))
        let retained = try run("app-traces-keep-settings")
        XCTAssertEqual(retained.0, 0)
        XCTAssertFalse(retained.1.contains("Application Support"))
        XCTAssertEqual(try run("app-clean-keep-settings").0, 0)
        XCTAssertTrue(FileUtils.exists(trace))
        let mock = try file("bin/rm", bytes: Data("#!/bin/sh\nexit 73\n".utf8))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mock.path)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = directory.appendingPathComponent("bin").path + ":/usr/bin:/bin"
        let failed = try run("app-clean", environment: environment)
        XCTAssertNotEqual(failed.0, 0)
        XCTAssertEqual(PrivilegedHelper.parseRemovalLog(failed.1).first?.status, .failed)
        let failureLine = try XCTUnwrap(failed.1.split(separator: "\n").first { $0.hasPrefix("failed=") })
        let recoveryField = try XCTUnwrap(failureLine.split(separator: "|").last)
        let recoveryData = try XCTUnwrap(Data(base64Encoded: String(recoveryField)))
        let recoveryPath = try XCTUnwrap(String(data: recoveryData, encoding: .utf8))
        let recovery = URL(fileURLWithPath: recoveryPath)
        XCTAssertEqual(try Data(contentsOf: recovery.appendingPathComponent("data")), Data(repeating: 42, count: 4096))
        try FileManager.default.moveItem(at: recovery, to: trace.deletingLastPathComponent())
        let removed = try run("app-clean")
        XCTAssertEqual(removed.0, 0, removed.1)
        XCTAssertEqual(PrivilegedHelper.parseRemovalLog(removed.1).first?.status, .erased)
        XCTAssertFalse(FileUtils.exists(trace))
    }

    /// The app refuses to run the root script unless it matches the compiled-in fingerprint.
    /// Editing the script without rebuilding the fingerprint would quietly disable System Junk.
    func testPrivilegedScriptMatchesItsFingerprint() throws {
        let script = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Resources/sweep-privileged.sh")
        let digest = SHA256.hash(data: try Data(contentsOf: script)).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(digest, privilegedScriptSHA256, "Run ./build.sh to refresh the fingerprint.")
    }

    func testTimeSavedCountsHiddenJunkMostAndTrashLeast() {
        let time = { ActivityStore.timeByHand(kind: $0, items: 100) }
        XCTAssertGreaterThan(time("System Junk"), time("Personal Files"))
        XCTAssertGreaterThan(time("Personal Files"), time("Trash"))
        XCTAssertEqual(time("Trash"), ActivityStore.timeByHand(kind: "Trash", items: 1))
        XCTAssertEqual(ActivityStore.timeByHand(kind: "System Junk", items: 0), 0)
    }
}
