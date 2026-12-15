import XCTest
import AppKit
@testable import Sweep

final class AuditRegressionTests: XCTestCase {
    private var directory: URL!
    private var exclusions: [String] = []

    override func setUpWithError() throws {
        // Inside the real home, because the safety rules refuse anything outside it: a test
        // elsewhere could pass for that reason and not the one it means to check.
        directory = FileUtils.home.standardizedFileURL.resolvingSymlinksInPath().appending(path: "sweep-audit-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        exclusions = SafetyList.userProtectedPaths
    }

    override func tearDownWithError() throws {
        SafetyList.userProtectedPaths = exclusions
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @discardableResult
    private func file(_ name: String, text: String = "original") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func testCancelledCacheRefreshDoesNotSelectFiles() async throws {
        let url = try file("cache")
        let item = ScanItem(name: "Cache", url: url, size: 8, selected: false)
        let owner = CacheOwner(id: "com.example", name: "Example", items: [item])
        XCTAssertEqual(owner.refreshed().count, 1)
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return await ScanWork.run { owner.refreshed() }
        }
        let updates = await task.value
        XCTAssertTrue(updates.isEmpty)
    }

    private func run(_ request: CleanupWorker.Request) -> CleanupWorker.Result {
        var request = request
        request.trashHome = directory
        return CleanupWorker.run(request)
    }

    func testRedirectedTrashRefusesEnumerationAndRemoval() throws {
        let important = try file("home/Documents/important")
        let home = important.deletingLastPathComponent().deletingLastPathComponent()
        let trash = home.appendingPathComponent(".Trash")
        try FileManager.default.createSymbolicLink(at: trash, withDestinationURL: important.deletingLastPathComponent())
        XCTAssertThrowsError(try SafeFileOperations.trashItems(home: home))
        let alias = trash.appendingPathComponent("important")
        let item = ScanItem(name: "important", url: alias, size: 8, selected: true, permanentDelete: true)
        var request = CleanupWorker.Request(groups: [ScanGroup(name: "Trash", icon: "trash", items: [item])], permanent: true)
        request.trashHome = home
        XCTAssertEqual(CleanupWorker.run(request).removed, 0)
        XCTAssertEqual(try String(contentsOf: important), "original")
    }

    func testLastCopyLeavesDuplicateResultsButStaysOnDisk() throws {
        let a = try file("a")
        let b = try file("b")
        let hash = try XCTUnwrap(DuplicateScanner.fingerprint(a))
        let items = [ScanItem(name: "a", url: a, size: 8, selected: false, isKeeper: true, duplicateFingerprint: hash),
                     ScanItem(name: "b", url: b, size: 8, selected: true, duplicateFingerprint: hash)]
        let group = ScanGroup(name: "Copies", icon: "doc", items: items, duplicateKind: .exact)
        let result = run(.init(groups: [group], permanent: true))
        XCTAssertEqual(result.removed, 1)
        XCTAssertTrue(result.groups.isEmpty)
        XCTAssertTrue(FileUtils.exists(a))
        XCTAssertFalse(FileUtils.exists(b))
    }

    func testChangedDuplicateAndReplacementAreKept() throws {
        let a = try file("a")
        let b = try file("b")
        let hash = try XCTUnwrap(DuplicateScanner.fingerprint(a))
        let items = [ScanItem(name: "a", url: a, size: 8, selected: false, isKeeper: true, duplicateFingerprint: hash),
                     ScanItem(name: "b", url: b, size: 8, selected: true, duplicateFingerprint: hash)]
        try Data("unique new work".utf8).write(to: b)
        let result = run(.init(groups: [ScanGroup(name: "Copies", icon: "doc", items: items, duplicateKind: .exact)], permanent: true))
        XCTAssertEqual(result.removed, 0)
        XCTAssertTrue(FileUtils.exists(a))
        XCTAssertEqual(try String(contentsOf: b), "unique new work")
        let item = ScanItem(name: "b", url: b, size: 8, selected: true)
        try FileManager.default.removeItem(at: b)
        try Data("replacement".utf8).write(to: b)
        XCTAssertEqual(run(.init(groups: [ScanGroup(name: "Files", icon: "doc", items: [item])], permanent: true)).removed, 0)
        XCTAssertEqual(try String(contentsOf: b), "replacement")
    }

    func testDeletionUsesHeldParentAfterAncestorReplacement() throws {
        let source = try file("source/item")
        let victim = try file("victim/item", text: "keep")
        let snapshot = try XCTUnwrap(FileSnapshot.read(source))
        let movedParent = directory.appendingPathComponent("moved-source")
        _ = try SafeFileOperations.remove(source, expected: snapshot, permanently: true, trashHome: directory, afterOpening: {
            try FileManager.default.moveItem(at: source.deletingLastPathComponent(), to: movedParent)
            try FileManager.default.createSymbolicLink(at: source.deletingLastPathComponent(), withDestinationURL: victim.deletingLastPathComponent())
        }, validate: { _ in })
        XCTAssertEqual(try String(contentsOf: victim), "keep")
        XCTAssertFalse(FileUtils.exists(movedParent.appendingPathComponent("item")))
    }

    func testStagedProtectionFailureRollsBackWithoutErasing() throws {
        let source = try file("source/item")
        let snapshot = try XCTUnwrap(FileSnapshot.read(source))
        XCTAssertThrowsError(try SafeFileOperations.remove(source, expected: snapshot, permanently: true, trashHome: directory) { _ in
            throw RestoreFailure("New protected content was found.")
        })
        XCTAssertEqual(try String(contentsOf: source), "original")
    }

    /// The record taken of the staged copy is what gets checked and erased. A file added after
    /// that was never inspected, so it survives, even a protected one.
    func testContentAddedAfterInspectionIsNotErased() throws {
        let original = try file("source/folder/original")
        let folder = original.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        var inspected: [String] = []
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory,
            inspect: { inspected.append($0); return nil }) { staged in
            try FileManager.default.createDirectory(at: staged.appendingPathComponent("Bitwarden"), withIntermediateDirectories: true)
            try Data("secret".utf8).write(to: staged.appendingPathComponent("Bitwarden/vault"))
        })
        XCTAssertEqual(inspected, ["original"])
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("Bitwarden/vault")), "secret")
    }

    func testProtectedContentRefusesTheWholeFolderBeforeAnythingIsErased() throws {
        let kept = try file("source/folder/ordinary")
        let vault = try file("source/folder/Bitwarden/vault")
        let folder = kept.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory,
            inspect: SafetyList.contentCheck(for: folder)) { _ in }) {
            XCTAssertEqual($0.localizedDescription, "password manager data")
        }
        XCTAssertTrue(FileUtils.exists(kept))
        XCTAssertTrue(FileUtils.exists(vault))
    }

    /// Chrome has no last-used date in macOS's records, and it showed as never opened.
    func testLastUsedFallsBackToTheAppsOwnData() {
        let now = Date(), week = now.addingTimeInterval(-7 * 86_400), year = now.addingTimeInterval(-365 * 86_400)
        XCTAssertEqual(AppScanner.lastUsed(recorded: nil, running: false, dataChanged: [year, week], now: now), week)
        XCTAssertEqual(AppScanner.lastUsed(recorded: week, running: false, dataChanged: [year], now: now), week)
        XCTAssertEqual(AppScanner.lastUsed(recorded: year, running: true, dataChanged: [], now: now), now)
        XCTAssertNil(AppScanner.lastUsed(recorded: nil, running: false, dataChanged: [], now: now))
    }

    func testVendorFolderFindsOnlyTheExactProduct() throws {
        let chrome = try file("support/Google/Chrome/data").deletingLastPathComponent()
        _ = try file("support/Google/Other/data")
        let root = directory.appendingPathComponent("support")
        XCTAssertEqual(AppScanner.vendorFolder(in: root, bundleID: "com.google.Chrome")?.standardizedFileURL.path, chrome.standardizedFileURL.path)
        XCTAssertNil(AppScanner.vendorFolder(in: root, bundleID: "com.google.Earth"))
        XCTAssertNil(AppScanner.vendorFolder(in: root, bundleID: "google.Chrome"))
        XCTAssertNil(AppScanner.vendorFolder(in: root, bundleID: nil))
    }

    /// Removing one hard link changes the shared change time, which is not an edit.
    func testFolderWithHardLinksIsStillErased() throws {
        let first = try file("source/linked/a")
        try FileManager.default.linkItem(at: first, to: first.deletingLastPathComponent().appendingPathComponent("b"))
        let folder = first.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        _ = try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory) { _ in }
        XCTAssertFalse(FileUtils.exists(folder))
    }

    func testErasingAFolderRemovesEverythingAndCountsIt() throws {
        let inner = try file("source/folder/a/b/data")
        let folder = inner.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        let removal = try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory) { _ in }
        XCTAssertFalse(FileUtils.exists(folder))
        XCTAssertGreaterThan(removal.bytes, 0)
    }

    func testEditedRecordedFileIsKeptEvenIfModificationTimeIsRestored() throws {
        let source = try file("source/folder/child", text: "original")
        let folder = source.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory) { staged in
            let child = staged.appendingPathComponent("child")
            var info = stat()
            XCTAssertEqual(lstat(child.path, &info), 0)
            // Edit in place, keeping the inode, size and modification timestamp unchanged.
            let handle = try FileHandle(forWritingTo: child)
            try handle.write(contentsOf: Data("new work".utf8))
            try handle.close()
            let times = [info.st_atimespec, info.st_mtimespec]
            XCTAssertEqual(times.withUnsafeBufferPointer { utimensat(AT_FDCWD, child.path, $0.baseAddress, 0) }, 0)
        })
        XCTAssertEqual(try String(contentsOf: source), "new work")
    }

    func testReplacementAfterLastSnapshotCheckIsNotErased() throws {
        let source = try file("source/folder/child")
        let folder = source.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        let preserved = directory.appendingPathComponent("recorded-child")
        let identity = FileIdentity.read(source)
        var replaced = false
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: true,
            trashHome: directory, beforeErasing: { staged in
                guard staged.lastPathComponent == "child" else { return }
                replaced = true
                try FileManager.default.moveItem(at: staged, to: preserved)
                try Data("new work".utf8).write(to: staged)
            }, validate: { _ in }))
        XCTAssertTrue(replaced)
        XCTAssertEqual(FileIdentity.read(preserved), identity)
        XCTAssertEqual(try String(contentsOf: preserved), "original")
        XCTAssertEqual(try String(contentsOf: source), "new work")
    }

    func testTrashingAlsoRefusesContentAddedAfterInspection() throws {
        let source = try file("source/folder/child")
        let folder = source.deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: false, trashHome: directory) { staged in
            try Data("keep".utf8).write(to: staged.appendingPathComponent("new work"))
        })
        XCTAssertEqual(try String(contentsOf: source), "original")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("new work")), "keep")
    }

    func testNestedAdditionAfterInspectionDoesNotEraseUnrecordedContent() throws {
        let source = try file("source/folder/nested/child")
        let folder = source.deletingLastPathComponent().deletingLastPathComponent()
        let snapshot = try XCTUnwrap(FileSnapshot.read(folder))
        XCTAssertThrowsError(try SafeFileOperations.remove(folder, expected: snapshot, permanently: true, trashHome: directory) { staged in
            try Data("keep".utf8).write(to: staged.appendingPathComponent("nested/new work"))
        })
        XCTAssertEqual(try String(contentsOf: source), "original")
        XCTAssertEqual(try String(contentsOf: folder.appendingPathComponent("nested/new work")), "keep")
    }

    /// A protected path that starts pointing somewhere else must be seen before removing files.
    func testProtectedPathIsResolvedAgainAfterAReload() throws {
        let target = try file("moved/data").deletingLastPathComponent()
        let alias = directory.appendingPathComponent("alias")
        try FileManager.default.createDirectory(at: alias, withIntermediateDirectories: true)
        SafetyList.addUserProtectedPath(alias)
        XCTAssertFalse(SafetyList.explicitlyProtects(target))
        try FileManager.default.removeItem(at: alias)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: target)
        XCTAssertFalse(SafetyList.explicitlyProtects(target), "still the cached answer")
        SafetyList.reloadProtectedPaths()
        XCTAssertTrue(SafetyList.explicitlyProtects(target))
    }

    func testFinderOnlyFinishesPlainPermissionFailures() {
        func result(_ messages: [String], stopped: Bool = false) -> CleanupWorker.Result {
            var result = CleanupWorker.Result()
            result.entries = messages.map { CleanupEntry(originalPath: directory.appendingPathComponent(".Trash/x").path, status: .failed, message: $0) }
            result.stopped = stopped
            return result
        }
        let denied = String(cString: strerror(EACCES))
        XCTAssertTrue(AppModel.shouldFinishInFinder(result([denied]), trashHome: directory))
        XCTAssertFalse(AppModel.shouldFinishInFinder(result([denied], stopped: true), trashHome: directory))
        XCTAssertFalse(AppModel.shouldFinishInFinder(result([denied]), stopRequested: true, trashHome: directory))
        XCTAssertFalse(AppModel.shouldFinishInFinder(result([denied, "password manager data"]), trashHome: directory))
        XCTAssertFalse(AppModel.shouldFinishInFinder(result(["The Trash is redirected or its ownership or permissions are unsafe. Nothing was removed."]), trashHome: directory))
        XCTAssertFalse(AppModel.shouldFinishInFinder(result([]), trashHome: directory))
        var unreadable = result([denied])
        unreadable.entries[0].originalPath = directory.appendingPathComponent(".Trash").path
        XCTAssertFalse(AppModel.shouldFinishInFinder(unreadable, trashHome: directory))
    }

    /// The default inventory has to finish, or every uninstall quietly keeps all leftovers.
    func testDefaultAppInventoryFinishesAndListsOnlyInstalledApps() {
        let inventory = AppScanner.installedApps(budget: 15)
        XCTAssertTrue(inventory.complete)
        XCTAssertTrue(inventory.urls.contains { $0.path.hasPrefix("/System/Applications/") })
        XCTAssertFalse(inventory.urls.contains { $0.path.contains(".app/") })
        XCTAssertFalse(AppScanner.isListed(URL(fileURLWithPath: "/System/Applications/Mail.app")))
        XCTAssertFalse(AppScanner.isListed(FileUtils.home.appending(path: "Developer/x/dist/X.app")))
        XCTAssertTrue(AppScanner.isListed(URL(fileURLWithPath: "/Applications/Tools/X.app")))
    }

    func testSpaceLensStopsAtTheDeadlineInAFlatFolder() async throws {
        for index in 0..<50 { _ = try file("flat/\(index)") }
        let cancelled = Task { await SpaceLensScanner.scan(directory.appendingPathComponent("flat")) { _, _ in } }
        cancelled.cancel()
        let tree = await cancelled.value
        XCTAssertFalse(tree.complete)
        XCTAssertLessThanOrEqual(tree.nodes.count, 50)
        XCTAssertTrue(tree.index.isEmpty)
    }

    func testOversizedUpdatesAreRefusedBeforeUnpacking() {
        XCTAssertTrue(UpdateChecker.archiveFits("Archive: x\n  Length Date Time Name\n---\n  6000000  1 file\n  6000000                     300 files\n"))
        XCTAssertFalse(UpdateChecker.archiveFits("  999999999999                     3 files\n"))
        XCTAssertFalse(UpdateChecker.archiveFits("  6000000                     900000 files\n"))
        XCTAssertFalse(UpdateChecker.archiveFits("garbage"))
    }

    func testHistoryPagesOfExpiredRecordsAreRemoved() throws {
        let kept = UUID(), gone = UUID()
        let root = directory.appendingPathComponent("history")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for name in [kept.uuidString + "-0.json", gone.uuidString + "-0.json", gone.uuidString + "-1.json", "unrelated.json"] {
            try Data().write(to: root.appendingPathComponent(name))
        }
        ActivityStore.removePages(notIn: [kept], root: root)
        let left = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        XCTAssertEqual(left, [kept.uuidString + "-0.json", "unrelated.json"].sorted())
    }

    func testCacheReviewCanOnlyNarrowRemovalAndCountsSkippedPaths() throws {
        let a = try file("Caches/com.open")
        let b = try file("Caches/com.relaunch")
        let items = [a, b].map { ScanItem(name: $0.lastPathComponent, url: $0, size: 8, selected: true) }
        var groups = [ScanGroup(name: "Cache", icon: "x", items: items, isAppCache: true)]
        ScanResults.excludeOpenCaches(&groups, running: ["com.open": "Open"])
        ScanResults.excludeOpenCaches(&groups, running: [:])
        let finished = expectation(description: "Skipped paths count toward total")
        let result = run(.init(groups: groups, permanent: true, progress: { tick in
            if tick.completed == 1 && tick.total == 1 { finished.fulfill() }
        }, runningApps: { ["com.relaunch": "Reopened"] }))
        wait(for: [finished], timeout: 1)
        XCTAssertEqual(result.removed, 0)
        XCTAssertEqual(result.entries.map(\.status), [.skipped])
        XCTAssertTrue(FileUtils.exists(a) && FileUtils.exists(b))
    }

    func testQuitRefreshOnlySelectsOriginalCacheFiles() throws {
        let url = try file("Caches/com.test")
        let item = ScanItem(name: "Test", url: url, size: 8, selected: false)
        let owner = CacheOwner(id: "com.test", name: "Test", items: [item])
        try Data("after quit".utf8).write(to: url)
        let updated = try XCTUnwrap(owner.refreshed()[item.id])
        XCTAssertTrue(updated.selected)
        XCTAssertEqual(updated.snapshots[url], FileSnapshot.read(url))
        try FileManager.default.moveItem(at: url, to: directory.appending(path: "old"))
        try file("Caches/com.test", text: "replacement")
        XCTAssertTrue(owner.refreshed().isEmpty)
    }

    func testUndoRestoresAvailableItemsAndLeavesNewFilesAlone() throws {
        let a = try file("source/a")
        let b = try file("source/b")
        let items = [a, b].map { ScanItem(name: $0.lastPathComponent, url: $0, size: 8, selected: true) }
        let result = run(.init(groups: [ScanGroup(name: "Files", icon: "doc", items: items)]))
        let available = try XCTUnwrap(result.entries.first { $0.originalPath == a.path })
        try file("source/b", text: "new")
        let restored = CleanupEntry.restoreBatch(result.entries + [CleanupEntry(originalPath: "/gone", status: .erased)])
        XCTAssertEqual(restored.restored, [available.id])
        let conflict = try XCTUnwrap(result.entries.first { $0.originalPath == b.path })
        XCTAssertTrue(try XCTUnwrap(restored.failures[conflict.id]).contains("already exists"))
        XCTAssertTrue(restored.unavailable.isEmpty)
        let missing = CleanupEntry.restoreBatch([available])
        XCTAssertTrue(missing.unavailable.contains(available.id))
        XCTAssertTrue(try XCTUnwrap(missing.failures[available.id]).contains("backup"))
        XCTAssertEqual(try String(contentsOf: a), "original")
        XCTAssertEqual(try String(contentsOf: b), "new")
    }

    func testTrashAndRestorePreserveRecordedIdentity() throws {
        let source = try file("source/item")
        let item = ScanItem(name: "item", url: source, size: 8, selected: true)
        let result = run(.init(groups: [ScanGroup(name: "Files", icon: "doc", items: [item])]))
        let entry = try XCTUnwrap(result.entries.first)
        XCTAssertEqual(entry.status, .trashed)
        XCTAssertFalse(FileUtils.exists(source))
        XCTAssertEqual(FileIdentity.read(URL(fileURLWithPath: try XCTUnwrap(entry.trashPath))), entry.identity)
        try entry.restore()
        XCTAssertEqual(try String(contentsOf: source), "original")
    }

    func testRestoreRefusesNewDestinationAndChangedParents() throws {
        let source = try file("trash/item")
        let identity = try XCTUnwrap(FileIdentity.read(source))
        let destination = directory.appendingPathComponent("restore/item")
        XCTAssertThrowsError(try SafeFileOperations.restore(source: source, destination: destination, identity: identity, afterOpening: {
            try Data("newer work".utf8).write(to: destination)
        }))
        XCTAssertEqual(try String(contentsOf: destination), "newer work")
        XCTAssertTrue(FileUtils.exists(source))
        try FileManager.default.removeItem(at: destination)
        let victim = try file("victim/keep")
        XCTAssertThrowsError(try SafeFileOperations.restore(source: source, destination: destination, identity: identity, afterOpening: {
            try FileManager.default.moveItem(at: destination.deletingLastPathComponent(), to: self.directory.appendingPathComponent("old-restore"))
            try FileManager.default.createSymbolicLink(at: destination.deletingLastPathComponent(), withDestinationURL: victim.deletingLastPathComponent())
        }))
        XCTAssertTrue(FileUtils.exists(source))
        XCTAssertFalse(FileUtils.exists(victim.deletingLastPathComponent().appendingPathComponent("item")))
    }

    func testRestoreRefusesReplacementAfterIdentityCheck() throws {
        let source = try file("trash/item")
        let identity = try XCTUnwrap(FileIdentity.read(source))
        let destination = directory.appendingPathComponent("restore/item")
        XCTAssertThrowsError(try SafeFileOperations.restore(source: source, destination: destination, identity: identity, afterOpening: {
            try FileManager.default.moveItem(at: source, to: self.directory.appendingPathComponent("original"))
            try Data("another file".utf8).write(to: source)
        }))
        XCTAssertEqual(try String(contentsOf: source), "another file")
        XCTAssertFalse(FileUtils.exists(destination))
    }

    func testOfflineMediaCannotEnterGeneralCacheRule() throws {
        for name in ["com.apple.podcasts", "com.apple.TV"] {
            XCTAssertFalse(JunkScanner.isGeneralCache(directory.appendingPathComponent(name)))
        }
        XCTAssertTrue(JunkScanner.isGeneralCache(directory.appendingPathComponent("org.example.cache")))
        XCTAssertFalse(try XCTUnwrap(JunkScanner.rules.first { $0.name == "Offline Media" }).onByDefault)
    }

    func testSharedAppClaimsIncludeNestedAppsAndFailClosed() throws {
        let root = directory.appendingPathComponent("Applications")
        let app = try file("Applications/Tools/Other.app/Contents/Info.plist")
        let inventory = AppScanner.installedApps(roots: [root])
        XCTAssertTrue(inventory.complete)
        XCTAssertTrue(inventory.urls.contains(app.deletingLastPathComponent().deletingLastPathComponent()))
        let shared = try file("support/shared/data").deletingLastPathComponent()
        let claims = AppScanner.sharedPaths([shared], otherClaims: PathIndex([shared.appendingPathComponent("data")]), inventoryComplete: true)
        XCTAssertEqual(claims, [shared])
        XCTAssertEqual(AppScanner.sharedPaths([shared], otherClaims: PathIndex([]), inventoryComplete: false), [shared])
        let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "org.sweep.other"], format: .xml, options: 0)
        try plist.write(to: app)
        XCTAssertEqual(AppScanner.unclaimedIdentifiers(["org.sweep.other", "org.sweep.absent"], inventory: inventory), ["org.sweep.absent"])
        XCTAssertTrue(AppScanner.unclaimedIdentifiers(["org.sweep.absent"], inventory: .init(urls: [], complete: false)).isEmpty)
    }

    func testNonemptySpotlightStillFindsUnindexedAppsOutsideApplications() throws {
        let indexed = try file("known/Indexed.app/Contents/Info.plist").deletingLastPathComponent().deletingLastPathComponent()
        let missed = try file("Downloads/Library/Unindexed.app/Contents/Info.plist").deletingLastPathComponent().deletingLastPathComponent()
        let inventory = AppScanner.installedApps(budget: 15, spotlight: { _, _ in
            [URL(fileURLWithPath: indexed.path, isDirectory: false), URL(fileURLWithPath: indexed.path, isDirectory: true)]
        })
        XCTAssertTrue(inventory.complete)
        XCTAssertTrue(inventory.urls.contains(indexed))
        XCTAssertTrue(inventory.urls.contains(missed))
        XCTAssertEqual(inventory.urls.filter { $0.path == indexed.path }.count, 1)
        let shared = try file("support/shared/data").deletingLastPathComponent()
        let owners = inventory.urls.filter { $0 == missed }.map { _ in shared }
        XCTAssertEqual(AppScanner.sharedPaths([shared], otherClaims: PathIndex(owners), inventoryComplete: inventory.complete), [shared])
        XCTAssertFalse(AppScanner.installedApps(roots: [directory], budget: -1).complete)
    }

    func testUnreadableAppInventoryKeepsOwnershipUnverified() throws {
        let root = try file("unreadable/Other.app/Contents/Info.plist")
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path) }
        let inventory = AppScanner.installedApps(roots: [root])
        XCTAssertFalse(inventory.complete)
        XCTAssertEqual(AppScanner.sharedPaths([root], otherClaims: PathIndex([]), inventoryComplete: inventory.complete), [root])
    }

    func testMixedPermanentWordingNeverPromisesRecovery() {
        let message = CleanupWording.message(kind: .mixed, permanent: true, permanentBytes: 4096, everyCopy: true, applications: false)
        XCTAssertTrue(message.contains("All selected files"))
        XCTAssertTrue(message.contains("cannot be recovered"))
        XCTAssertTrue(message.contains("Every copy"))
        XCTAssertFalse(message.contains("stays recoverable"))
        XCTAssertTrue(CleanupWording.message(kind: .disable, permanent: true, permanentBytes: 0, everyCopy: false, applications: false).contains("permanently erased"))
    }

    func testCommaLoginItemsRoundTripWithoutInventedNames() throws {
        let names = ["Backup, Daily", "Backup", "Quotes \" and \\ and\nnewlines"]
        XCTAssertEqual(PerformanceScanner.parseLoginItemNames(try JSONEncoder().encode(names)), names)
        XCTAssertTrue(PerformanceScanner.parseLoginItemNames(Data("not JSON".utf8)).isEmpty)
        let plist = try PropertyListSerialization.data(fromPropertyList: ["Label": "org.sweep.actual-job"], format: .xml, options: 0)
        XCTAssertEqual(PerformanceScanner.agentLabel(plist), "org.sweep.actual-job")
        XCTAssertNil(PerformanceScanner.agentLabel(Data("not a plist".utf8)))
    }

    func testMailDownloadsAreDistinctFromProtectedMail() {
        XCTAssertTrue(SafetyList.isProtected(FileUtils.home.appending(path: "Library/Mail/account/file")))
        XCTAssertFalse(SafetyList.isProtected(FileUtils.home.appending(path: "Library/Mail Downloads/attachment.pdf")))
        XCTAssertFalse(SafetyList.isProtected(FileUtils.home.appending(path: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads/attachment.pdf")))
    }

    func testCaseOnlyPolicyAndUnicodeEquivalentExclusions() throws {
        let mail = directory.appendingPathComponent("library/mail/data")
        XCTAssertTrue(SafetyList.isProtected(mail))
        let composed = try file("caf\u{00e9}/data")
        SafetyList.userProtectedPaths = [composed.path.precomposedStringWithCanonicalMapping]
        XCTAssertTrue(SafetyList.isProtected(URL(fileURLWithPath: composed.path.decomposedStringWithCanonicalMapping)))
    }

    func testOverlappingGroupsCountEachPathOnce() throws {
        let installer = try file("Installer.dmg")
        let groups = (0..<3).map { index in ScanGroup(name: "Rule \(index)", icon: "doc", items: [ScanItem(name: "Installer", url: installer, size: 4096, selected: true)]) }
        let unique = ScanResults.unique(groups)
        XCTAssertEqual(unique.flatMap(\.items).count, 1)
        XCTAssertEqual(unique.reduce(0) { $0 + $1.selectedTotal }, 4096)
        let repeated = ScanItem(name: "Installer", url: installer, size: 8192, selected: true, extraURLs: [installer])
        let row = ScanResults.unique([ScanGroup(name: "Rule", icon: "doc", items: [repeated])])
        XCTAssertEqual(row[0].items[0].extraURLs, [])
        XCTAssertEqual(row[0].items[0].size, FileUtils.size(of: installer))
    }

    func testUpdaterRejectsDowngradeAndMislabeledAsset() {
        XCTAssertTrue(UpdateChecker.acceptsDownloadedVersion("1.10", advertised: "v1.10", current: "1.9"))
        XCTAssertFalse(UpdateChecker.acceptsDownloadedVersion("1.8", advertised: "v2.0", current: "1.9"))
        XCTAssertFalse(UpdateChecker.acceptsDownloadedVersion("2.1", advertised: "v2.0", current: "1.9"))
        XCTAssertFalse(UpdateChecker.acceptsDownloadedVersion("1.9", advertised: "v1.9", current: "1.9"))
    }

    func testUpdaterRollbackPreservesConcurrentInstallation() throws {
        let old = try file("installed/Sweep.app/original")
        let target = old.deletingLastPathComponent()
        let new = try file("download/Sweep.app/new").deletingLastPathComponent()
        let expected = try XCTUnwrap(FileSnapshot.read(target))
        XCTAssertThrowsError(try UpdateInstaller.swap(newApp: new, target: target, expected: expected,
            validate: { _ in }, launch: { _ in XCTFail("A conflicting installation must not launch") }, afterBackup: {
                try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
                try Data("another installation".utf8).write(to: target.appendingPathComponent("foreign"))
            }))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("foreign")), "another installation")
        let parent = target.deletingLastPathComponent()
        let transactions = try FileManager.default.contentsOfDirectory(at: parent, includingPropertiesForKeys: nil).filter { $0.lastPathComponent.hasPrefix(".sweep-") && $0.lastPathComponent != ".sweep-update.lock" }
        XCTAssertEqual(transactions.count, 1)
        XCTAssertEqual(try String(contentsOf: transactions[0].appending(path: "previous.app/original")), "original")
    }

    func testUpdaterRollsBackItsOwnFailedLaunch() throws {
        let old = try file("installed/Sweep.app/original")
        let target = old.deletingLastPathComponent()
        let new = try file("download/Sweep.app/new").deletingLastPathComponent()
        XCTAssertThrowsError(try UpdateInstaller.swap(newApp: new, target: target, expected: XCTUnwrap(FileSnapshot.read(target)),
            validate: { _ in }, launch: { _ in throw RestoreFailure("Launch failed") }))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("original")), "original")
    }

    func testUpdaterRollbackKeepsForeignReplacementAfterSwap() throws {
        let target = try file("installed/Sweep.app/original").deletingLastPathComponent()
        let new = try file("download/Sweep.app/new").deletingLastPathComponent()
        let displaced = directory.appendingPathComponent("displaced.app")
        var validations = 0
        XCTAssertThrowsError(try UpdateInstaller.swap(newApp: new, target: target, expected: XCTUnwrap(FileSnapshot.read(target)), validate: { url in
            validations += 1
            if validations == 2 {
                try FileManager.default.moveItem(at: url, to: displaced)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                try Data("foreign installation".utf8).write(to: url.appendingPathComponent("foreign"))
                throw RestoreFailure("Another installation arrived.")
            }
        }, launch: { _ in XCTFail("The foreign app must not be launched") }))
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("foreign")), "foreign installation")
        XCTAssertEqual(try String(contentsOf: displaced.appendingPathComponent("new")), "original")
        let parent = try DirectoryHandle(target.deletingLastPathComponent())
        let backups = try parent.names().filter { $0.hasPrefix(".sweep-") && $0 != ".sweep-update.lock" }
        XCTAssertEqual(backups.count, 1)
        XCTAssertEqual(try String(contentsOf: parent.url.appending(path: backups[0] + "/previous.app/original")), "original")
    }

    @MainActor
    func testUpdaterRefusesWhileAnotherOperationIsActive() {
        let updater = UpdateChecker()
        updater.available = .init(version: "2.0", downloadURL: URL(string: "https://example.invalid/update.zip")!)
        updater.canInstall = { false }
        updater.install()
        XCTAssertEqual(updater.stage, .idle)
    }

    func testPrivateScratchCleanupIncludesNestedArchives() throws {
        let archive = try file("scratch/update.zip")
        _ = try file("scratch/wrapper/Sweep.app/data")
        let scratch = archive.deletingLastPathComponent()
        try SafeFileOperations.discardPrivateDirectory(scratch, identity: XCTUnwrap(FileIdentity.read(scratch)))
        XCTAssertFalse(FileUtils.exists(scratch))
    }

    private func isolatedHelper() throws -> URL {
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/sweep-privileged.sh")
        let text = try String(contentsOf: source)
            .replacingOccurrences(of: "/Library/", with: directory.path + "/Library/")
            .replacingOccurrences(of: "/private/var/", with: directory.path + "/private/var/")
            .replacingOccurrences(of: "/.DocumentRevisions-V100", with: directory.path + "/versions")
        return try file("helper.sh", text: text)
    }

    private func helper(_ script: URL, _ arguments: [String]) throws -> (Int32, String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/bash")
        process.arguments = [script.path] + arguments
        var environment = ProcessInfo.processInfo.environment
        let temporary = directory.appendingPathComponent("temporary")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        environment["TMPDIR"] = temporary.path
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    func testArchivedLogNewlinesCannotInjectActiveLog() throws {
        let script = try isolatedHelper()
        let active = try file("private/var/log/install.log", text: "active log")
        let crafted = try file("private/var/log/vendor/bait\n/private/var/log/install.log\npayload.gz")
        let outside = try file("outside/important.gz")
        try FileManager.default.createSymbolicLink(at: directory.appending(path: "private/var/log/link"), withDestinationURL: outside.deletingLastPathComponent())
        let result = try helper(script, ["clean", "rotated"])
        XCTAssertEqual(result.0, 0, result.1)
        XCTAssertEqual(try String(contentsOf: active), "active log")
        XCTAssertTrue(FileUtils.exists(outside))
        XCTAssertFalse(FileUtils.exists(crafted))
    }

    func testPrivilegedExclusionsIncludeTrailingNewlineNames() throws {
        let script = try isolatedHelper()
        let protected = try file("Library/Caches/keep\n")
        let removable = try file("Library/Caches/remove")
        let exclusion = "--exclude=" + Data(protected.path.utf8).base64EncodedString()
        let result = try helper(script, ["clean", "caches", exclusion])
        XCTAssertEqual(result.0, 0, result.1)
        XCTAssertTrue(FileUtils.exists(protected))
        XCTAssertFalse(FileUtils.exists(removable))
        XCTAssertTrue(PrivilegedHelper.parseRemovalLog(result.1).contains { $0.status == .skipped })
    }

    @MainActor
    func testHistoryLoadsBoundedPagesAndPersistsRecovery() async throws {
        let suite = "org.sweep.audit." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = ActivityStore(defaults: defaults, historyDirectory: directory.appendingPathComponent("history"))
        var result = CleanupWorker.Result()
        result.entries = (0..<2005).map { CleanupEntry(originalPath: "/file/\($0)", trashPath: "/trash/\($0)",
            identity: FileIdentity(device: 1, inode: UInt64($0)), bytes: 1, status: .trashed) }
        result.bytes = 2005
        result.trashed = 2005
        await store.add(result, kind: "Personal Files")
        XCTAssertNil(store.persistenceError)
        let id = try XCTUnwrap(store.records.first?.id)
        XCTAssertNil(store.records[0].entries)
        await store.loadDetails(id)
        XCTAssertEqual(store.records[0].entries?.count, 1000)
        await store.loadDetails(id, page: 2)
        XCTAssertEqual(store.records[0].entries?.count, 5)
        await store.markRestored(result.entries[2004].id)
        XCTAssertEqual(store.pendingTrashBytes, 2004)
        await store.markRestored([result.entries[0].id, result.entries[1000].id, result.entries[2004].id])
        XCTAssertEqual(store.pendingTrashBytes, 2002)
        await store.loadDetails(id, page: 1)
        XCTAssertEqual(store.records.first?.entries?.first?.status, .restored)
        let conflict = result.entries[1001].id
        let missing = result.entries[1002].id
        await store.recordRestore(.init(failures: [conflict: "Name conflict", missing: "Gone"], unavailable: [missing]))
        await store.loadDetails(id, page: 0)
        await store.loadDetails(id, page: 1)
        let page = try XCTUnwrap(store.records.first?.entries)
        XCTAssertEqual(page[1].message, "Name conflict")
        XCTAssertTrue(page[1].canRestore)
        XCTAssertEqual(page[2].status, .unavailable)
        XCTAssertFalse(page[2].canRestore)
        XCTAssertEqual(store.pendingTrashBytes, 2001)
        await store.markRestored(conflict)
        XCTAssertNil(store.records.first?.entries?[1].message)
        XCTAssertEqual(store.pendingTrashBytes, 2000)
    }

    @MainActor
    func testLegacyHistoryMigratesWithoutKeepingAllDetailsLoaded() async throws {
        let suite = "org.sweep.audit." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let entries = (0..<1001).map { CleanupEntry(originalPath: "/file/\($0)", trashPath: "/trash/\($0)",
            identity: FileIdentity(device: 1, inode: UInt64($0)), bytes: 1, status: .trashed) }
        let record = CleanRecord(date: Date(), bytes: 1001, items: 1001, kind: "Personal Files", entries: entries)
        defaults.set(try JSONEncoder().encode([record]), forKey: "sweep.activity.records")
        let store = ActivityStore(defaults: defaults, historyDirectory: directory.appendingPathComponent("history"))
        await store.ready()
        XCTAssertNil(store.persistenceError)
        XCTAssertNil(store.records[0].entries)
        XCTAssertEqual(store.records[0].detailPages, 2)
        XCTAssertEqual(store.pendingTrashBytes, 1001)
        await store.loadDetails(record.id, page: 1)
        XCTAssertEqual(store.records[0].entries, Array(entries.suffix(1)))
        let summaries = try JSONDecoder().decode([CleanRecord].self, from: XCTUnwrap(defaults.data(forKey: "sweep.activity.records")))
        XCTAssertNil(summaries[0].entries)
    }

    /// Installer names are matched on whole words, so a different app with a longer name
    /// is never reported as "already installed".
    func testInstallerNamesMatchOnlyTheirOwnApp() {
        XCTAssertEqual(OrphanScanner.installerStem("Discord 0.0.309"), "discord")
        XCTAssertEqual(OrphanScanner.installerStem("Install_ChatGPT_Atlas"), "chatgptatlas")
        XCTAssertEqual(OrphanScanner.installerStem("Spotify-Installer-arm64"), "spotify")
        XCTAssertNotEqual(OrphanScanner.installerStem("Install_ChatGPT_Atlas"), "chatgpt")
    }

    /// One pass measures everything: sizes add up through the levels, a symlink is not followed,
    /// and a nested folder can be opened from the index without measuring again.
    func testSpaceLensIndexesNestedFoldersInOnePass() async throws {
        let inner = try file("tree/a/b/data")
        try Data(count: 64 * 1024).write(to: inner)
        let tree = directory.appending(path: "tree")
        try FileManager.default.createSymbolicLink(at: tree.appending(path: "link"), withDestinationURL: FileManager.default.temporaryDirectory)

        let result = await SpaceLensScanner.scan(tree, smallestIndexedFolder: 1) { _, _ in }

        XCTAssertTrue(result.complete)
        XCTAssertEqual(result.nodes.map(\.name), ["a"])
        let a = try XCTUnwrap(result.nodes.first)
        let listing = try XCTUnwrap(result.index[a.url])
        XCTAssertEqual(listing.map(\.name), ["b"])
        XCTAssertEqual(listing[0].size, a.size)
        XCTAssertEqual(try XCTUnwrap(result.index[listing[0].url]).map(\.name), ["data"])
        XCTAssertEqual(result.folders[a.url.path], a.size)
        XCTAssertEqual(result.folders[listing[0].url.path], a.size)
    }

    /// The menu bar glyph is scaled from the blades' own extent, so it fills its space and sits
    /// in the middle however the shape numbers change.
    func testMenuBarGlyphFillsAndCentresItsSpace() throws {
        let side = 72
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
            samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        SweepMark.menuBarImage.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        var minX = side, maxX = 0, minY = side, maxY = 0
        for y in 0..<side { for x in 0..<side where (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.05 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        XCTAssertLessThanOrEqual(minX, 1); XCTAssertGreaterThanOrEqual(maxX, side - 2)
        XCTAssertLessThanOrEqual(minY, 1); XCTAssertGreaterThanOrEqual(maxY, side - 2)
        XCTAssertLessThanOrEqual(abs(minX + maxX - (side - 1)), 2)
        XCTAssertLessThanOrEqual(abs(minY + maxY - (side - 1)), 2)
    }
}
