import Foundation
import Darwin

struct FileSnapshot: Codable, Hashable {
    var identity: FileIdentity
    var size: Int64
    var modifiedSeconds: Int64
    var modifiedNanos: Int64
    var changedSeconds: Int64
    var changedNanos: Int64
    var mode: UInt16

    init(_ info: stat) {
        identity = FileIdentity(device: info.st_dev, inode: info.st_ino)
        size = info.st_size
        modifiedSeconds = Int64(info.st_mtimespec.tv_sec)
        modifiedNanos = Int64(info.st_mtimespec.tv_nsec)
        changedSeconds = Int64(info.st_ctimespec.tv_sec)
        changedNanos = Int64(info.st_ctimespec.tv_nsec)
        mode = info.st_mode
    }

    static func read(_ url: URL) -> Self? {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return nil }
        return Self(info)
    }

    var isDirectory: Bool { mode & S_IFMT == S_IFDIR }
    var isSymlink: Bool { mode & S_IFMT == S_IFLNK }

    func matchesMoved(_ other: Self) -> Bool {
        identity == other.identity && size == other.size && mode == other.mode
            && modifiedSeconds == other.modifiedSeconds && modifiedNanos == other.modifiedNanos
    }
}

/// Directory descriptors keep later operations attached to the directories we inspected.
final class DirectoryHandle {
    let fd: Int32
    let url: URL

    init(_ url: URL, create: Bool = false) throws {
        guard url.isFileURL, !url.pathComponents.contains("..") else {
            throw RestoreFailure("The folder path is not safe.")
        }
        var current = open("/", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard current >= 0 else { throw Self.failure() }
        do {
            for component in url.pathComponents where component != "/" && component != "." {
                if create && mkdirat(current, component, 0o700) != 0 && errno != EEXIST { throw Self.failure() }
                let next = openat(current, component, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                guard next >= 0 else { throw Self.failure() }
                close(current)
                current = next
            }
        } catch {
            close(current)
            throw error
        }
        fd = current
        self.url = url
    }

    init(parent: DirectoryHandle, name: String) throws {
        fd = openat(parent.fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw Self.failure() }
        url = parent.url.appendingPathComponent(name)
    }

    deinit { close(fd) }

    var identity: FileIdentity? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return FileIdentity(device: info.st_dev, inode: info.st_ino)
    }

    static func failure() -> RestoreFailure { RestoreFailure(String(cString: strerror(errno))) }

    func snapshot(_ name: String) -> FileSnapshot? {
        var info = stat()
        guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { return nil }
        return FileSnapshot(info)
    }

    func names() throws -> [String] {
        let copy = dup(fd)
        guard copy >= 0 else { throw Self.failure() }
        guard let directory = fdopendir(copy) else { close(copy); throw Self.failure() }
        defer { closedir(directory) }
        rewinddir(directory)
        var result: [String] = []
        errno = 0
        while let entry = readdir(directory) {
            let name = withUnsafePointer(to: entry.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXNAMLEN) + 1) { String(cString: $0) }
            }
            if name != "." && name != ".." { result.append(name) }
            guard result.count <= 1_000_000 else { throw RestoreFailure("This folder has too many items to remove safely in one operation.") }
        }
        guard errno == 0 else { throw Self.failure() }
        return result
    }

    func move(_ name: String, to destination: DirectoryHandle, as newName: String) throws {
        guard renameatx_np(fd, name, destination.fd, newName, UInt32(RENAME_EXCL)) == 0 else { throw Self.failure() }
    }

    func makePrivateDirectory() throws -> DirectoryHandle {
        let name = ".sweep-" + UUID().uuidString
        guard mkdirat(fd, name, 0o700) == 0 else { throw Self.failure() }
        return try DirectoryHandle(parent: self, name: name)
    }
}

enum SafeFileOperations {
    static func temporaryDirectory() throws -> URL {
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, nil, 0)
        guard length > 0 else { throw DirectoryHandle.failure() }
        var buffer = [CChar](repeating: 0, count: length)
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, length) > 0 else { throw DirectoryHandle.failure() }
        return try physicalURL(URL(fileURLWithPath: String(cString: buffer)))
    }
    static func physicalURL(_ url: URL) throws -> URL {
        guard let path = realpath(url.path, nil) else { throw DirectoryHandle.failure() }
        defer { free(path) }
        return URL(fileURLWithPath: String(cString: path))
    }
    struct Removal {
        var bytes: Int64
        var trashURL: URL?
        var identity: FileIdentity
    }

    struct Failure: LocalizedError {
        var message: String
        var recoveryURL: URL?
        var errorDescription: String? { message }
    }

    static func trashDirectory(home: URL = FileUtils.home, create: Bool = false) throws -> DirectoryHandle {
        let parent = try DirectoryHandle(home.resolvingSymlinksInPath())
        if create && mkdirat(parent.fd, ".Trash", 0o700) != 0 && errno != EEXIST { throw DirectoryHandle.failure() }
        var info = stat()
        guard fstatat(parent.fd, ".Trash", &info, AT_SYMLINK_NOFOLLOW) == 0,
              info.st_mode & S_IFMT == S_IFDIR, info.st_uid == geteuid(), info.st_mode & 0o077 == 0 else {
            throw RestoreFailure("The Trash is redirected or its ownership or permissions are unsafe. Nothing was removed.")
        }
        let directory = try DirectoryHandle(parent: parent, name: ".Trash")
        var opened = stat()
        guard fstat(directory.fd, &opened) == 0, opened.st_dev == info.st_dev, opened.st_ino == info.st_ino else {
            throw RestoreFailure("The Trash changed while it was being opened.")
        }
        return directory
    }

    static func trashItems(home: URL = FileUtils.home) throws -> [ScanItem] {
        let trash = try trashDirectory(home: home)
        return try trash.names().map { name in
            let url = trash.url.appendingPathComponent(name)
            guard let snapshot = trash.snapshot(name) else { throw RestoreFailure("The Trash changed while it was being read.") }
            return ScanItem(name: name, url: url, size: 0, selected: true, permanentDelete: true, snapshot: snapshot)
        }
    }

    static func isTrashChild(_ url: URL, home: URL = FileUtils.home) -> Bool {
        guard let trash = try? trashDirectory(home: home) else { return false }
        return url.deletingLastPathComponent().standardizedFileURL == trash.url.standardizedFileURL
    }

    /// Moves the item into a private folder, records exactly what is in it through held
    /// directory handles, and works only from that record. `inspect` sees each path inside,
    /// relative to the item, and returns a reason to refuse. Anything that appears afterwards
    /// was never inspected, so it is never erased.
    static func remove(_ url: URL, expected: FileSnapshot, permanently: Bool, trashHome: URL = FileUtils.home,
                       afterOpening: (() throws -> Void)? = nil,
                       inspect: ((String) -> String?)? = nil,
                       beforeErasing: ((URL) throws -> Void)? = nil,
                       validate: (URL) throws -> Void) throws -> Removal {
        let parent = try DirectoryHandle(url.deletingLastPathComponent())
        try afterOpening?()
        guard parent.snapshot(url.lastPathComponent) == expected else {
            throw RestoreFailure("This item changed since the scan. Scan again before removing it.")
        }
        let trash = try trashDirectory(home: trashHome, create: true)
        let holding = try trash.makePrivateDirectory()
        let name = url.lastPathComponent
        defer { _ = unlinkat(trash.fd, holding.url.lastPathComponent, AT_REMOVEDIR) }
        try parent.move(name, to: holding, as: name)
        let staged = holding.url.appendingPathComponent(name)
        do {
            guard let moved = holding.snapshot(name), expected.matchesMoved(moved) else {
                throw RestoreFailure("This item changed while it was being moved. Nothing was erased.")
            }
            let tree = try Tree(parent: holding, name: name)
            guard tree.snapshot.matchesMoved(expected) else {
                throw RestoreFailure("This item changed while it was being inspected. Nothing was erased.")
            }
            if let inspect {
                try tree.forEachDescendant { relative in
                    if let reason = inspect(relative) { throw RestoreFailure(reason, blockedBy: relative) }
                }
            }
            try validate(staged)
            // `validate` reads by path, so make sure that path was still the folder we hold.
            guard FileIdentity.read(holding.url) == holding.identity else {
                throw RestoreFailure("The holding folder changed. Nothing was erased.")
            }
            if permanently {
                try tree.erase(parent: holding, name: name, quarantine: holding, beforeErasing: beforeErasing)
                return Removal(bytes: tree.bytes, identity: expected.identity)
            }
            try tree.verify(parent: holding, name: name)
            let trashName = UUID().uuidString + "-" + name
            try holding.move(name, to: trash, as: trashName)
            return Removal(bytes: tree.bytes, trashURL: trash.url.appendingPathComponent(trashName), identity: expected.identity)
        } catch {
            // An exclusive rollback never replaces newer work at the original location.
            if holding.snapshot(name) != nil {
                do { try holding.move(name, to: parent, as: name) }
                catch { throw Failure(message: "The operation stopped. Remaining files are preserved at \(staged.path).", recoveryURL: staged) }
            }
            throw error
        }
    }

    /// Only the captured names are erased. Concurrent additions leave a nonempty folder.
    private struct Tree {
        var snapshot: FileSnapshot
        var children: [(String, Tree)] = []
        var bytes: Int64 = 0
        var hardLinked = false

        /// Change time catches an edit that restored its modification time, but touching one
        /// hard link changes it on the others, so those are compared without it.
        func unchanged(_ now: FileSnapshot) -> Bool {
            hardLinked ? now.matchesMoved(snapshot) : now == snapshot
        }

        init(parent: DirectoryHandle, name: String, count: inout Int, depth: Int) throws {
            count += 1
            var info = stat()
            guard count <= 1_000_000, depth <= 128, fstatat(parent.fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                throw RestoreFailure("Could not inspect the whole item safely. Nothing was erased.")
            }
            snapshot = FileSnapshot(info)
            if snapshot.isDirectory {
                let directory = try DirectoryHandle(parent: parent, name: name)
                guard directory.identity == snapshot.identity else { throw RestoreFailure("The folder changed while being inspected.") }
                for child in try directory.names() {
                    let tree = try Tree(parent: directory, name: child, count: &count, depth: depth + 1)
                    bytes += tree.bytes
                    children.append((child, tree))
                }
                guard parent.snapshot(name) == snapshot else {
                    throw RestoreFailure("The folder changed while being inspected.")
                }
            } else if !snapshot.isSymlink {
                bytes = Int64(info.st_blocks) * 512
                hardLinked = info.st_nlink > 1
            }
        }

        init(parent: DirectoryHandle, name: String) throws {
            var count = 0
            try self.init(parent: parent, name: name, count: &count, depth: 0)
        }

        /// Symlinks are skipped: removing one never touches what it points at.
        func forEachDescendant(under prefix: String = "", _ body: (String) throws -> Void) rethrows {
            for (name, tree) in children where !tree.snapshot.isSymlink {
                let relative = prefix.isEmpty ? name : prefix + "/" + name
                try body(relative)
                try tree.forEachDescendant(under: relative, body)
            }
        }

        func verify(parent: DirectoryHandle, name: String) throws {
            guard let now = parent.snapshot(name), unchanged(now) else {
                throw RestoreFailure("An item changed during cleanup. Remaining files were kept.")
            }
            if snapshot.isDirectory {
                let directory = try DirectoryHandle(parent: parent, name: name)
                guard directory.identity == snapshot.identity else { throw RestoreFailure("The folder changed during cleanup.") }
                for (child, tree) in children { try tree.verify(parent: directory, name: child) }
            }
        }

        func erase(parent: DirectoryHandle, name: String, quarantine: DirectoryHandle,
                   beforeErasing: ((URL) throws -> Void)? = nil) throws {
            guard let now = parent.snapshot(name), unchanged(now) else {
                throw RestoreFailure("An item changed during cleanup. Remaining files were kept.")
            }
            try beforeErasing?(parent.url.appendingPathComponent(name))
            // A writer can still hold a descriptor into a staged folder. Move each recorded
            // name away from that writer before checking its identity and unlinking it.
            let stagedName = UUID().uuidString
            try parent.move(name, to: quarantine, as: stagedName)
            do {
                guard let moved = quarantine.snapshot(stagedName), snapshot.matchesMoved(moved) else {
                    throw RestoreFailure("An item changed during cleanup. Remaining files were kept.")
                }
                if snapshot.isDirectory {
                    let directory = try DirectoryHandle(parent: quarantine, name: stagedName)
                    guard directory.identity == snapshot.identity else { throw RestoreFailure("The folder changed during cleanup.") }
                    for (child, tree) in children {
                        try tree.erase(parent: directory, name: child, quarantine: quarantine, beforeErasing: beforeErasing)
                    }
                }
                guard unlinkat(quarantine.fd, stagedName, snapshot.isDirectory ? AT_REMOVEDIR : 0) == 0 else {
                    if errno == ENOTEMPTY { throw RestoreFailure("The folder changed during cleanup. Remaining files were kept.") }
                    throw DirectoryHandle.failure()
                }
            } catch {
                do { try quarantine.move(stagedName, to: parent, as: name) }
                catch { throw Failure(message: "Cleanup stopped. Remaining files are preserved at \(quarantine.url.appendingPathComponent(stagedName).path).",
                    recoveryURL: quarantine.url.appendingPathComponent(stagedName)) }
                throw error
            }
        }
    }

    static func discardPrivateDirectory(_ url: URL, identity: FileIdentity) throws {
        let parent = try DirectoryHandle(url.deletingLastPathComponent())
        guard parent.snapshot(url.lastPathComponent)?.identity == identity else { throw RestoreFailure("The temporary folder changed and was kept.") }
        let holding = try parent.makePrivateDirectory()
        defer { _ = unlinkat(parent.fd, holding.url.lastPathComponent, AT_REMOVEDIR) }
        try parent.move(url.lastPathComponent, to: holding, as: "contents")
        guard holding.snapshot("contents")?.identity == identity else {
            try? holding.move("contents", to: parent, as: url.lastPathComponent)
            throw RestoreFailure("The temporary folder changed and was kept.")
        }
        try Tree(parent: holding, name: "contents").erase(parent: holding, name: "contents", quarantine: holding)
    }

    static func restore(source: URL, destination: URL, identity: FileIdentity,
                        afterOpening: (() throws -> Void)? = nil) throws {
        let sourceParent = try DirectoryHandle(source.deletingLastPathComponent())
        let targetParent = try DirectoryHandle(destination.deletingLastPathComponent(), create: true)
        guard sourceParent.snapshot(source.lastPathComponent)?.identity == identity else {
            throw RestoreFailure("The original Trash item is no longer there.")
        }
        try afterOpening?()
        guard (try? DirectoryHandle(targetParent.url).identity) == targetParent.identity else {
            throw RestoreFailure("The original folder changed while restoring. Nothing was moved.")
        }
        let holding = try sourceParent.makePrivateDirectory()
        defer { _ = unlinkat(sourceParent.fd, holding.url.lastPathComponent, AT_REMOVEDIR) }
        let name = source.lastPathComponent
        try sourceParent.move(name, to: holding, as: name)
        do {
            guard holding.snapshot(name)?.identity == identity else { throw RestoreFailure("The Trash item changed. Nothing was restored.") }
            try holding.move(name, to: targetParent, as: destination.lastPathComponent)
        } catch {
            do { try holding.move(name, to: sourceParent, as: name) }
            catch { throw Failure(message: "Restore stopped. The item is preserved at \(holding.url.appendingPathComponent(name).path).", recoveryURL: holding.url.appendingPathComponent(name)) }
            throw error
        }
    }
}
