import Foundation
import Darwin

struct FileIdentity: Codable, Equatable {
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

    /// Moves only the recorded item, and never replaces anything at the original location.
    func restore() throws {
        guard canRestore, let trashPath, let identity else { throw RestoreFailure("This item cannot be restored.") }
        let source = URL(fileURLWithPath: trashPath)
        guard FileIdentity.read(source) == identity else {
            throw RestoreFailure("The original Trash item is no longer there.")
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
            throw RestoreFailure("A file already exists at the original location. Nothing was replaced.")
        }
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: destination)
    }
}

struct RestoreFailure: LocalizedError {
    var errorDescription: String? { message }
    let message: String
    init(_ message: String) { self.message = message }
}

struct CleanupProgress {
    var name = "Preparing cleanup"
    var completed = 0
    var total = 0
}
