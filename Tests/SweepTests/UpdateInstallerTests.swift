import XCTest
import Security
import Darwin
@testable import Sweep

final class UpdateInstallerTests: XCTestCase {
    private var directory: URL!
    private let identifier = "org.sweep.fixture.update"
    private let signingIdentifier = "org.sweep.fixture.update-signer"

    override func setUpWithError() throws {
        directory = FileUtils.home.standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(".sweep-update-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let directory { try FileManager.default.removeItem(at: directory) }
    }

    private func bundle(_ folder: String, version: String, signer: String? = nil) throws -> URL {
        let app = directory.appendingPathComponent(folder).appendingPathComponent("Fixture.app")
        let executable = app.appendingPathComponent("Contents/MacOS/Fixture")
        let resources = app.appendingPathComponent("Contents/Resources")
        try FileManager.default.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Fixture",
            "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version, "CFBundleVersion": version]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        // Copy bytes only. The system executable is never changed or launched.
        try Data(contentsOf: URL(fileURLWithPath: "/usr/bin/true")).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        try Data(version.utf8).write(to: resources.appendingPathComponent("payload"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        process.arguments = ["--force", "--sign", "-", "--timestamp=none", "--identifier", signer ?? signingIdentifier, app.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RestoreFailure("Fixture codesign failed: " + String(decoding: data, as: UTF8.self))
        }
        return app
    }

    private func staticCode(_ app: URL) throws -> SecStaticCode {
        var code: SecStaticCode?
        XCTAssertEqual(SecStaticCodeCreateWithPath(app as CFURL, [], &code), errSecSuccess)
        return try XCTUnwrap(code)
    }

    private func requirement(_ app: URL) throws -> SecRequirement {
        var requirement: SecRequirement?
        XCTAssertEqual(SecCodeCopyDesignatedRequirement(try staticCode(app), [], &requirement), errSecSuccess)
        return try XCTUnwrap(requirement)
    }

    private func validate(_ app: URL, requirement: SecRequirement) throws {
        try UpdateInstaller.validate(app, requirement: requirement, version: "2.0", current: "1.0", identifier: identifier)
    }

    func testValidateAcceptsMatchingSignatureAndRefusesDifferentSignature() throws {
        let good = try bundle("good", version: "2.0")
        let bad = try bundle("bad", version: "2.0", signer: "org.sweep.fixture.other-signer")
        let requirement = try requirement(good)
        // The rejected bundle has a valid signature of its own and matching app metadata.
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        XCTAssertEqual(SecStaticCodeCheckValidity(try staticCode(bad), flags, nil), errSecSuccess)
        XCTAssertNoThrow(try validate(good, requirement: requirement))
        XCTAssertThrowsError(try validate(bad, requirement: requirement)) {
            XCTAssertEqual(($0 as? UpdateChecker.Failure)?.message, "The download is not signed the way Sweep is, so it was not installed.")
        }
    }

    func testValidateRefusesTamperedSignedResources() throws {
        let app = try bundle("tampered", version: "2.0")
        let requirement = try requirement(app)
        try Data("tampered".utf8).write(to: app.appendingPathComponent("Contents/Resources/payload"))
        XCTAssertThrowsError(try validate(app, requirement: requirement)) {
            XCTAssertEqual(($0 as? UpdateChecker.Failure)?.message, "The download is not signed the way Sweep is, so it was not installed.")
        }
    }

    func testWholeSwapValidatesInstallsAndRetainsPreviousBundle() throws {
        let target = try bundle("installed", version: "1.0")
        let replacement = try bundle("download", version: "2.0")
        let expected = try XCTUnwrap(FileSnapshot.read(target))
        let replacementIdentity = try XCTUnwrap(FileIdentity.read(replacement))
        let requirement = try requirement(replacement)
        var validations: [URL] = []
        var launches: [URL] = []
        let backup = try UpdateInstaller.swap(newApp: replacement, target: target, expected: expected,
            validate: { app in
                validations.append(app)
                try self.validate(app, requirement: requirement)
            }, launch: { app in
                launches.append(app)
                XCTAssertEqual(FileIdentity.read(app), replacementIdentity)
                XCTAssertEqual(try String(contentsOf: app.appendingPathComponent("Contents/Resources/payload")), "2.0")
            })
        XCTAssertEqual(validations.map(\.path), [backup.appendingPathComponent("replacement.app").path, target.path])
        XCTAssertEqual(launches.map(\.path), [target.path])
        XCTAssertEqual(FileIdentity.read(target), replacementIdentity)
        XCTAssertFalse(FileUtils.exists(replacement))
        let previous = backup.appendingPathComponent("previous.app")
        XCTAssertEqual(FileIdentity.read(previous), expected.identity)
        XCTAssertEqual(try String(contentsOf: previous.appendingPathComponent("Contents/Resources/payload")), "1.0")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: backup.path), ["previous.app"])
    }

    func testSwapRefusesWrongSignatureBeforeMovingInstalledApp() throws {
        let target = try bundle("installed", version: "1.0")
        let trusted = try bundle("trusted", version: "2.0")
        let replacement = try bundle("download", version: "2.0", signer: "org.sweep.fixture.other-signer")
        let expected = try XCTUnwrap(FileSnapshot.read(target))
        let replacementIdentity = FileIdentity.read(replacement)
        let requirement = try requirement(trusted)
        XCTAssertThrowsError(try UpdateInstaller.swap(newApp: replacement, target: target, expected: expected,
            validate: { try self.validate($0, requirement: requirement) },
            launch: { _ in XCTFail("An untrusted update must not launch") }))
        XCTAssertEqual(FileSnapshot.read(target), expected)
        XCTAssertEqual(FileIdentity.read(replacement), replacementIdentity)
        let names = try FileManager.default.contentsOfDirectory(atPath: target.deletingLastPathComponent().path)
        XCTAssertEqual(Set(names), ["Fixture.app", ".sweep-update.lock"])
    }

    func testWholeSwapRollsBackWhenInstalledSignatureFailsValidation() throws {
        let target = try bundle("installed", version: "1.0")
        let replacement = try bundle("download", version: "2.0")
        let expected = try XCTUnwrap(FileSnapshot.read(target))
        let replacementIdentity = FileIdentity.read(replacement)
        let requirement = try requirement(replacement)
        var staged: URL?
        var validations = 0
        XCTAssertThrowsError(try UpdateInstaller.swap(newApp: replacement, target: target, expected: expected,
            validate: { app in
                staged = staged ?? app
                validations += 1
                try self.validate(app, requirement: requirement)
            }, launch: { _ in XCTFail("A tampered update must not launch") }, afterBackup: {
                let app = try XCTUnwrap(staged)
                try Data("tampered".utf8).write(to: app.appendingPathComponent("Contents/Resources/payload"))
            }))
        XCTAssertEqual(validations, 2)
        XCTAssertEqual(FileIdentity.read(target), expected.identity)
        XCTAssertEqual(try String(contentsOf: target.appendingPathComponent("Contents/Resources/payload")), "1.0")
        let transaction = try XCTUnwrap(staged).deletingLastPathComponent()
        XCTAssertEqual(FileIdentity.read(transaction.appendingPathComponent("failed.app")), replacementIdentity)
        XCTAssertFalse(FileUtils.exists(transaction.appendingPathComponent("previous.app")))
    }
}
