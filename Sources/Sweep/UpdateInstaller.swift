import Foundation
import AppKit
import Security
import Darwin

enum UpdateInstaller {
    struct Package: Sendable {
        var app: URL
        var scratch: URL
        var scratchIdentity: FileIdentity
    }

    struct Handoff: Codable {
        var app: URL
        var scratch: URL
        var scratchIdentity: FileIdentity
        var target: URL
        var targetSnapshot: FileSnapshot
        var version: String
        var parentPID: Int32
    }

    static func runningRequirement() throws -> SecRequirement {
        var me: SecCode?
        var code: SecStaticCode?
        var info: CFDictionary?
        var requirement: SecRequirement?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let certificates = (info as? [String: Any])?[kSecCodeInfoCertificates as String] as? [SecCertificate],
              !certificates.isEmpty,
              SecCodeCopyDesignatedRequirement(code, [], &requirement) == errSecSuccess, let requirement else {
            throw UpdateChecker.Failure(message: "This build has no stable signing identity. Download and install updates manually.")
        }
        return requirement
    }

    static func validate(_ app: URL, requirement: SecRequirement, version: String,
                         current: String, identifier: String) throws {
        let infoURL = app.appending(path: "Contents/Info.plist")
        guard FileSnapshot.read(app)?.isDirectory == true, FileSnapshot.read(app)?.isSymlink == false,
              let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == identifier,
              let actual = plist["CFBundleShortVersionString"] as? String,
              UpdateChecker.acceptsDownloadedVersion(actual, advertised: version, current: current),
              let executable = plist["CFBundleExecutable"] as? String,
              !executable.isEmpty, !executable.contains("/"), executable != ".", executable != "..",
              FileManager.default.isExecutableFile(atPath: app.appending(path: "Contents/MacOS/" + executable).path) else {
            throw UpdateChecker.Failure(message: "The downloaded app is incomplete or its version does not match the update.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate), requirement) == errSecSuccess else {
            throw UpdateChecker.Failure(message: "The download is not signed the way Sweep is, so it was not installed.")
        }
    }

    /// No path is overwritten, including during rollback after a concurrent installation.
    static func swap(newApp: URL, target: URL, expected: FileSnapshot,
                     validate: (URL) throws -> Void, launch: (URL) throws -> Void,
                     afterBackup: (() throws -> Void)? = nil) throws -> URL {
        let parent = try DirectoryHandle(target.deletingLastPathComponent())
        let lock = openat(parent.fd, ".sweep-update.lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw DirectoryHandle.failure() }
        defer { close(lock) }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw RestoreFailure("Another update is already running.") }
        guard parent.snapshot(target.lastPathComponent) == expected else { throw RestoreFailure("The installed app changed. The update was refused.") }
        let transaction = try parent.makePrivateDirectory()
        defer {
            if let identity = transaction.identity, (try? transaction.names().isEmpty) == true {
                try? SafeFileOperations.discardPrivateDirectory(transaction.url, identity: identity)
            }
        }
        let source = try DirectoryHandle(newApp.deletingLastPathComponent())
        try source.move(newApp.lastPathComponent, to: transaction, as: "replacement.app")
        let replacement = transaction.url.appending(path: "replacement.app")
        do { try validate(replacement) }
        catch {
            try? transaction.move("replacement.app", to: source, as: newApp.lastPathComponent)
            throw error
        }
        guard let replacementIdentity = transaction.snapshot("replacement.app")?.identity else { throw RestoreFailure("The staged update disappeared.") }
        do { try parent.move(target.lastPathComponent, to: transaction, as: "previous.app") }
        catch {
            try? transaction.move("replacement.app", to: source, as: newApp.lastPathComponent)
            throw error
        }
        guard let old = transaction.snapshot("previous.app"), expected.matchesMoved(old) else {
            try? transaction.move("previous.app", to: parent, as: target.lastPathComponent)
            throw RestoreFailure("The installed app changed. Files were preserved at \(transaction.url.path).")
        }
        var installed: FileIdentity?
        do {
            try afterBackup?()
            try transaction.move("replacement.app", to: parent, as: target.lastPathComponent)
            installed = replacementIdentity
            guard parent.snapshot(target.lastPathComponent)?.identity == replacementIdentity else { throw RestoreFailure("The installed update was replaced by another process.") }
            guard FileIdentity.read(parent.url) == parent.identity else { throw RestoreFailure("The application folder moved during installation.") }
            try validate(target)
            try launch(target)
            // Keep the old bundle recoverable after a successful launch, too.
            return transaction.url
        } catch {
            if let installed {
                do {
                    try parent.move(target.lastPathComponent, to: transaction, as: "failed.app")
                    guard transaction.snapshot("failed.app")?.identity == installed else {
                        try? transaction.move("failed.app", to: parent, as: target.lastPathComponent)
                        throw RestoreFailure("Another installation replaced Sweep. Its files were kept.")
                    }
                } catch {
                    throw RestoreFailure("Rollback stopped safely. The previous app is preserved at \(transaction.url.appending(path: "previous.app").path).")
                }
            }
            do { try transaction.move("previous.app", to: parent, as: target.lastPathComponent) }
            catch { throw RestoreFailure("Another item occupies the app location. The previous app is preserved at \(transaction.url.appending(path: "previous.app").path).") }
            throw error
        }
    }

    static func finish(_ request: Handoff) throws {
        guard request.target.standardizedFileURL == Bundle.main.bundleURL.standardizedFileURL else {
            throw RestoreFailure("The update target does not match this app.")
        }
        _ = try privateScratch(request.scratch)
        guard FileIdentity.read(request.scratch) == request.scratchIdentity,
              request.app.path.hasPrefix(request.scratch.path + "/") else { throw RestoreFailure("The update folder changed.") }
        defer { try? SafeFileOperations.discardPrivateDirectory(request.scratch, identity: request.scratchIdentity) }
        let requirement = try runningRequirement()
        let current = UpdateChecker.currentVersion
        let identifier = Bundle.main.bundleIdentifier ?? "com.santiago.sweep"
        let deadline = Date().addingTimeInterval(60)
        while kill(request.parentPID, 0) == 0 {
            guard Date() < deadline else { throw RestoreFailure("Sweep did not quit. The update was cancelled.") }
            Thread.sleep(forTimeInterval: 0.2)
        }
        var succeeded = false
        defer {
            if !succeeded, FileIdentity.read(request.target) == request.targetSnapshot.identity {
                let reopen = Process()
                reopen.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                reopen.arguments = ["-n", request.target.path]
                try? reopen.run()
            }
        }
        let backup = try swap(newApp: request.app, target: request.target, expected: request.targetSnapshot,
            validate: { try validate($0, requirement: requirement, version: request.version, current: current, identifier: identifier) },
            launch: { app in
                let ready = request.scratch.appending(path: "ready-" + UUID().uuidString)
                let token = UUID().uuidString
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                process.arguments = ["-n", app.path, "--args", "--sweep-update-ready", ready.path, token]
                try process.run()
                process.waitUntilExit()
                guard process.terminationStatus == 0 else { throw RestoreFailure("The updated app could not be opened.") }
                let limit = Date().addingTimeInterval(15)
                while Date() < limit {
                    if (try? String(contentsOf: ready, encoding: .utf8)) == token { return }
                    Thread.sleep(forTimeInterval: 0.2)
                }
                throw RestoreFailure("The updated app did not confirm startup.")
            })
        succeeded = true
        let old = backup.appending(path: "previous.app")
        if let snapshot = FileSnapshot.read(old) {
            _ = try? SafeFileOperations.remove(old, expected: snapshot, permanently: false, validate: { _ in })
        }
        if let directory = try? DirectoryHandle(backup), (try? directory.names().isEmpty) == true, let identity = directory.identity {
            try? SafeFileOperations.discardPrivateDirectory(backup, identity: identity)
        }
    }

    private static func privateScratch(_ url: URL) throws -> DirectoryHandle {
        let temporary = try SafeFileOperations.temporaryDirectory()
        guard url.deletingLastPathComponent().standardizedFileURL == temporary.standardizedFileURL,
              url.lastPathComponent.hasPrefix(".sweep-"), UUID(uuidString: String(url.lastPathComponent.dropFirst(7))) != nil else {
            throw RestoreFailure("The update folder is outside Sweep's temporary storage.")
        }
        let directory = try DirectoryHandle(url)
        var info = stat()
        guard fstat(directory.fd, &info) == 0, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw RestoreFailure("The update folder permissions are unsafe.")
        }
        return directory
    }

    static func readHandoff(_ url: URL) throws -> Handoff {
        _ = try privateScratch(url.deletingLastPathComponent())
        guard url.lastPathComponent == "handoff.json", let snapshot = FileSnapshot.read(url),
              !snapshot.isSymlink, snapshot.size > 0, snapshot.size < 65_536 else { throw RestoreFailure("The update handoff is invalid.") }
        let request = try JSONDecoder().decode(Handoff.self, from: Data(contentsOf: url))
        guard request.scratch == url.deletingLastPathComponent() else { throw RestoreFailure("The update handoff folder does not match.") }
        return request
    }

    static func confirmStartup(_ arguments: [String]) {
        guard let index = arguments.firstIndex(of: "--sweep-update-ready"), arguments.count > index + 2,
              UUID(uuidString: arguments[index + 2]) != nil else { return }
        let url = URL(fileURLWithPath: arguments[index + 1])
        guard url.lastPathComponent.hasPrefix("ready-"), UUID(uuidString: String(url.lastPathComponent.dropFirst(6))) != nil,
              let parent = try? privateScratch(url.deletingLastPathComponent()) else { return }
        let fd = openat(parent.fd, url.lastPathComponent, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try? handle.write(contentsOf: Data(arguments[index + 2].utf8))
    }
}
