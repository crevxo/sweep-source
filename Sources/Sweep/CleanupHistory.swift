import Foundation
import Darwin

struct FileIdentity: Codable, Hashable {
    var device: Int32
    var inode: UInt64

    static func read(_ url: URL) -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Self(device: info.st_dev, inode: info.st_ino)
    }
}

struct CleanupEntry: Codable, Identifiable, Equatable {
    enum Status: String, Codable { case trashed, erased, failed, skipped, restored, unavailable, disabled }
    var id = UUID()
    var originalPath: String
    var trashPath: String? = nil
    var identity: FileIdentity? = nil
    var bytes: Int64 = 0
    var status: Status
    var message: String? = nil

    var name: String { URL(fileURLWithPath: originalPath).lastPathComponent }
    var canRestore: Bool { status == .trashed && trashPath != nil && identity != nil }

    /// Replay only reversible operations. A conflict must not block unrelated files.
    struct RestoreReport: Sendable {
        var restored = Set<UUID>()
        var failures: [UUID: String] = [:]
        var unavailable = Set<UUID>()
    }

    static func restoreBatch(_ entries: [Self]) -> RestoreReport {
        var report = RestoreReport()
        for entry in entries.reversed() where entry.canRestore {
            do {
                try entry.restore()
                report.restored.insert(entry.id)
            } catch {
                report.failures[entry.id] = error.localizedDescription
                // A conflict can be retried. A missing or replaced Trash item cannot.
                if let path = entry.trashPath {
                    var info = stat()
                    if lstat(path, &info) == 0 {
                        if FileIdentity(device: info.st_dev, inode: info.st_ino) != entry.identity {
                            report.unavailable.insert(entry.id)
                        }
                    } else if errno == ENOENT {
                        report.unavailable.insert(entry.id)
                    }
                }
            }
        }
        return report
    }

    /// Moves only the recorded item, and never replaces anything at the original location.
    func restore() throws {
        guard canRestore, let trashPath, let identity else { throw RestoreFailure("This item cannot be restored.") }
        let source = URL(fileURLWithPath: trashPath)
        guard FileIdentity.read(source) == identity else {
            throw RestoreFailure("The original Trash item is unavailable. Check Finder or restore from a backup.")
        }
        let destination = URL(fileURLWithPath: originalPath).standardizedFileURL
        let parent = destination.deletingLastPathComponent()
        guard parent.resolvingSymlinksInPath().path == parent.path else {
            throw RestoreFailure("The original folder now points somewhere else. Restore this item in Finder.")
        }
        let home = FileUtils.home.standardizedFileURL.resolvingSymlinksInPath().path
        guard destination.path.hasPrefix(home + "/")
            || ((parent.path == "/Applications" || parent.path == "/Applications/Utilities") && destination.pathExtension == "app") else {
            throw RestoreFailure("Restore this location in Finder.")
        }
        guard FileIdentity.read(destination) == nil else {
            throw RestoreFailure("A file already exists here. Move or rename it in Finder before retrying.")
        }
        try SafeFileOperations.restore(source: source, destination: destination, identity: identity)
    }
}

struct RestoreFailure: LocalizedError {
    var errorDescription: String? { message }
    let message: String
    /// The path inside a folder, relative to it, that made the whole folder off limits.
    let blockedBy: String?
    init(_ message: String, blockedBy: String? = nil) {
        self.message = message
        self.blockedBy = blockedBy
    }
}

struct CleanupProgress {
    var name = "Preparing cleanup"
    var completed = 0
    var total = 0
}
