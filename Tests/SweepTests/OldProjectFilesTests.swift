import XCTest
@testable import Sweep

final class OldProjectFilesTests: XCTestCase {
    private var directory: URL!
    private let now = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded(.down))
    private var old: Date { now.addingTimeInterval(-150 * 86_400) }

    override func setUpWithError() throws {
        directory = FileUtils.home.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent("sweep-projects-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    @discardableResult
    private func file(_ path: String, in project: URL) throws -> URL {
        let url = project.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: url)
        return url
    }

    private func age(_ project: URL) throws {
        let walker = try XCTUnwrap(FileManager.default.enumerator(at: project, includingPropertiesForKeys: nil))
        for case let url as URL in walker {
            if FileSnapshot.read(url)?.isSymlink == true { walker.skipDescendants(); continue }
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: url.path)
        }
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: project.path)
    }

    @discardableResult
    private func project(_ path: String = "Developer/Redwood", folder: String = "node_modules",
                         proof: String? = "package.json") throws -> URL {
        let url = directory.appendingPathComponent(path)
        if let proof { try file(proof, in: url) }
        try file("Sources/main.txt", in: url)
        try file(folder + "/dependency.txt", in: url)
        try age(url)
        return url
    }

    private func scan(deadline: Date = Date().addingTimeInterval(8)) -> [ScanItem] {
        OldProjectFiles.scan(home: directory, deadline: deadline, now: now)
    }

    func testProofRulesAndAgeBoundary() {
        let pairs = [("node_modules", "package.json"), (".build", "Package.swift"),
                     ("target", "Cargo.toml"), ("Pods", "Podfile"),
                     (".venv", "pyproject.toml"), ("venv", "requirements.txt"),
                     (".venv", "requirements.txt"), ("venv", "pyproject.toml")]
        for (folder, proof) in pairs {
            XCTAssertTrue(OldProjectFiles.isRebuildable(folder, beside: [proof]))
            XCTAssertFalse(OldProjectFiles.isRebuildable(folder, beside: []))
            XCTAssertFalse(OldProjectFiles.isRebuildable(folder, beside: ["unrelated.txt"]))
        }
        XCTAssertFalse(OldProjectFiles.isRebuildable("dist", beside: ["package.json"]))
        XCTAssertFalse(OldProjectFiles.isRebuildable("node_modules", beside: ["Cargo.toml"]))
        let cutoff = now.addingTimeInterval(-90 * 86_400)
        XCTAssertTrue(OldProjectFiles.isOld(cutoff, now: now))
        XCTAssertFalse(OldProjectFiles.isOld(cutoff.addingTimeInterval(1), now: now))
        XCTAssertFalse(OldProjectFiles.isOld(nil, now: now))
        XCTAssertEqual(OldProjectFiles.detail(old, folder: "node_modules", now: now), "Untouched for 5 months · npm install brings it back")
        XCTAssertEqual(OldProjectFiles.detail(old, folder: ".build", now: now), "Untouched for 5 months · swift build brings it back")
    }

    func testOldProjectIsFoundAndUnticked() throws {
        let project = try project()
        let item = try XCTUnwrap(scan().first)
        XCTAssertEqual(item.url, project.appendingPathComponent("node_modules"))
        XCTAssertEqual(item.name, "Redwood · node_modules")
        XCTAssertEqual(item.detail, "Untouched for 5 months · npm install brings it back")
        XCTAssertGreaterThan(item.size, 0)
        XCTAssertFalse(item.selected)
        XCTAssertFalse(item.permanentDelete)
        XCTAssertNotNil(item.snapshots[item.url])
        XCTAssertFalse(try XCTUnwrap(JunkScanner.rules.first { $0.name == "Old Project Files" }).onByDefault)
    }

    func testRecentSourceChangeKeepsProject() throws {
        let project = try project()
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: project.appendingPathComponent("Sources/main.txt").path)
        XCTAssertTrue(scan().isEmpty)
    }

    func testFolderWithoutSiblingProofIsKept() throws {
        let project = try project(proof: nil)
        try file("Sources/package.json", in: project)
        try age(project)
        XCTAssertTrue(scan().isEmpty)
    }

    func testDirectoryAndSymlinkDoNotCountAsProofFiles() throws {
        let project = try project(proof: nil)
        let proof = project.appendingPathComponent("package.json")
        try FileManager.default.createDirectory(at: proof, withIntermediateDirectories: true)
        try age(project)
        XCTAssertTrue(scan().isEmpty)
        try FileManager.default.removeItem(at: proof)
        let actual = try file("manifest.json", in: directory)
        try FileManager.default.createSymbolicLink(at: proof, withDestinationURL: actual)
        try age(project)
        XCTAssertTrue(scan().isEmpty)
    }

    func testSymlinkedProjectFolderAndSearchRootAreNotFollowed() throws {
        let outside = try project("outside/Redwood")
        let developer = directory.appendingPathComponent("Developer")
        try FileManager.default.createDirectory(at: developer, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: developer.appendingPathComponent("alias"), withDestinationURL: outside)
        let local = try project("Developer/Local", folder: "output")
        try FileManager.default.createSymbolicLink(at: local.appendingPathComponent("node_modules"),
            withDestinationURL: outside.appendingPathComponent("node_modules"))
        try age(local)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("Projects"), withDestinationURL: outside)
        XCTAssertTrue(scan().isEmpty)
    }

    func testRecentChangesOnlyInsideRebuildableFoldersStillCountAsOld() throws {
        let project = try project()
        let nested = try file("node_modules/nested/package.json", in: project)
        try file("node_modules/nested/node_modules/dependency.txt", in: project)
        try age(project)
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: nested.path)
        XCTAssertEqual(scan().map(\.name), ["Redwood · node_modules"])
    }

    func testAllSupportedFolderTypesAreFound() throws {
        let project = try project()
        for proof in ["Package.swift", "Cargo.toml", "Podfile", "requirements.txt"] {
            try file(proof, in: project)
        }
        for folder in [".build", "target", "Pods", ".venv", "venv"] {
            try file(folder + "/dependency.txt", in: project)
        }
        try age(project)
        XCTAssertEqual(Set(scan().map { $0.url.lastPathComponent }), Set(OldProjectFiles.proofFiles.keys))
    }

    func testGitIgnoresObjectsButCountsHeadAndIndex() throws {
        let project = try project()
        for path in [".git/HEAD", ".git/index", ".git/objects/data"] { try file(path, in: project) }
        try age(project)
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: project.appendingPathComponent(".git/objects/data").path)
        XCTAssertEqual(scan().count, 1)
        for reference in ["HEAD", "index"] {
            try age(project)
            try FileManager.default.setAttributes([.modificationDate: now],
                ofItemAtPath: project.appendingPathComponent(".git/" + reference).path)
            XCTAssertTrue(scan().isEmpty)
        }
    }

    func testRecentHiddenSourceAndUnprovenBuildFolderKeepProject() throws {
        let project = try project()
        for path in [".config/settings.txt", "target/source.txt"] {
            let changed = try file(path, in: project)
            try age(project)
            try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: changed.path)
            XCTAssertTrue(scan().isEmpty)
        }
    }

    func testUnreadableProjectIsKept() throws {
        let project = try project()
        let source = project.appendingPathComponent("Sources")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: source.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: source.path) }
        XCTAssertTrue(scan().isEmpty)
    }

    func testSearchRootsDepthAndHiddenFolders() throws {
        try project("Developer/a/b/c/Edge")
        try project("Developer/a/b/c/d/TooDeep")
        try project("Documents/DocumentProject")
        try project("Desktop/DesktopProject")
        try project("Projects/PersonalProject")
        try project("Library/LibraryProject")
        try project("Developer/.hidden/HiddenProject")
        XCTAssertEqual(Set(scan().map(\.name)), Set(["Edge", "DocumentProject", "DesktopProject", "PersonalProject"]
            .map { $0 + " · node_modules" }))
    }

    func testSafetyListFiltersCandidates() throws {
        let project = try project("Developer/BitwardenProject")
        XCTAssertTrue(SafetyList.isProtected(project.appendingPathComponent("node_modules")))
        XCTAssertTrue(scan().isEmpty)
    }

    func testUntouchedFolderInsideAnActiveRepositoryIsKept() throws {
        let repo = directory.appendingPathComponent("Developer/mono")
        try file(".git/HEAD", in: repo)
        try file("backend/app.py", in: repo)
        try project("Developer/mono/frontend")
        try age(repo)
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: repo.appendingPathComponent("backend/app.py").path)
        XCTAssertTrue(scan().isEmpty)
    }

    func testRecentBuildCountsAsUse() throws {
        let project = try project()
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: project.appendingPathComponent("node_modules/dependency.txt").path)
        XCTAssertTrue(scan().isEmpty)
    }

    func testCommitFromAnotherWorktreeCountsAsUse() throws {
        let project = try project()
        for path in [".git/HEAD", ".git/index", ".git/refs/heads/feature", ".git/objects/pack"] { try file(path, in: project) }
        try age(project)
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: project.appendingPathComponent(".git/objects/pack").path)
        XCTAssertEqual(scan().count, 1)
        try FileManager.default.setAttributes([.modificationDate: now],
            ofItemAtPath: project.appendingPathComponent(".git/refs/heads/feature").path)
        XCTAssertTrue(scan().isEmpty)
    }

    func testExpiredBudgetAndCancellationReturnPromptly() throws {
        try project()
        XCTAssertTrue(scan(deadline: .distantPast).isEmpty)
        let stop = ScanWork.Cancellation()
        stop.cancel()
        let items = ScanWork.$cancellation.withValue(stop) { scan() }
        XCTAssertTrue(items.isEmpty)
    }
}
