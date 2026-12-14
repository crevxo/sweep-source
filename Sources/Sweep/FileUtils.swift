import Foundation
import AppKit

enum FileUtils {
    static let home = FileManager.default.homeDirectoryForCurrentUser

    /// Size of a file, or the recursive size of a directory, in bytes on disk.
    ///
    /// `deadline` exists because some folders — notably caches full of cloud placeholder
    /// files — take effectively forever to walk. Rather than letting one such folder hang the
    /// whole scan, sizing gives up and reports what it has counted so far.
    static func size(of url: URL, deadline: Date? = nil) -> Int64 {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileSizeKey])
            return Int64(values?.totalFileAllocatedSize ?? values?.fileSize ?? 0)
        }
        return BulkSize.directory(at: url.path, deadline: deadline)
            ?? sizeByEnumeration(of: url, deadline: deadline)
    }

    /// The original directory walk, one resource lookup per file. Kept as the fallback when
    /// the bulk reader cannot open a folder, and as the reference the tests compare against.
    static func sizeByEnumeration(of url: URL, deadline: Date? = nil) -> Int64 {
        var total: Int64 = 0
        guard let e = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: sizeKeys,
            options: [],   // must descend into .app bundles, or every app measures far too small
            errorHandler: { _, _ in true }
        ) else { return 0 }

        var checked = 0
        for case let child as URL in e {
            if ScanWork.isCancelled { break }
            checked += 1
            if let deadline, checked % 256 == 0, Date() > deadline { break }
            guard let v = try? child.resourceValues(forKeys: sizeKeySet), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? v.fileSize ?? 0)
        }
        return total
    }

    private static let sizeKeys: [URLResourceKey] = [
        .totalFileAllocatedSizeKey, .fileSizeKey, .isRegularFileKey
    ]
    private static let sizeKeySet = Set(sizeKeys)

    /// Sizes many paths at once. Directory sizing is IO-bound, so measuring them in parallel
    /// is several times faster than walking each one after the other.
    static func sizes(of urls: [URL], deadline: Date? = nil) -> [Int64] {
        guard !urls.isEmpty else { return [] }
        let cancellation = ScanWork.cancellation
        var results = [Int64](repeating: 0, count: urls.count)
        results.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: urls.count) { index in
                buffer[index] = ScanWork.$cancellation.withValue(cancellation) {
                    size(of: urls[index], deadline: deadline)
                }
            }
        }
        return results
    }

    /// Folders that are never interesting when walking a home directory looking for user files:
    /// Library is covered by Cleanup, and the rest are package-manager caches.
    static let uninterestingFolders: Set<String> = [
        "Library", ".Trash", "Applications", ".git", "node_modules", ".npm", ".cache",
        ".gradle", ".cargo", ".rustup", ".bun", ".pyenv", ".nvm", ".venv"
    ]

    /// Walks the home directory once, handing every regular file to `onFile`. Both the large-file
    /// and duplicate scanners need exactly this, and they used to carry their own copies.
    static func walkHome(
        extraSkips: Set<String> = [],
        onProgress: (String) -> Void,
        onFile: (URL, URLResourceValues) -> Void
    ) {
        let keys: [URLResourceKey] = [
            .isRegularFileKey, .isDirectoryKey, .fileSizeKey,
            .totalFileAllocatedSizeKey, .contentModificationDateKey
        ]
        let keySet = Set(keys)
        let skips = uninterestingFolders.union(extraSkips)

        guard let enumerator = FileManager.default.enumerator(
            at: home,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else { return }

        var counter = 0
        for case let url as URL in enumerator {
            if ScanWork.isCancelled { break }
            guard let values = try? url.resourceValues(forKeys: keySet) else { continue }

            if values.isDirectory == true {
                if skips.contains(url.lastPathComponent)
                    || url.pathExtension == "app"
                    || SafetyList.blocksTraversal(url) {
                    enumerator.skipDescendants()
                }
                counter += 1
                if counter % 400 == 0 { onProgress(url.lastPathComponent) }
                continue
            }

            guard values.isRegularFile == true, !SafetyList.isProtected(url) else { continue }
            onFile(url, values)
        }
    }

    /// Immediate children of a directory, skipping the ones macOS hides for good reason.
    /// Every .dmg, .pkg and .iso in the user's files. Spotlight finds them wherever they were
    /// saved; Downloads, Desktop and Documents are also walked directly in case it comes back
    /// empty. Library, the Trash, Developer, and anything inside a git repository (your own
    /// build output) are left out.
    static func installerFiles(deadline: Date = Date().addingTimeInterval(8)) -> [URL] {
        let wanted: Set<String> = ["dmg", "pkg", "iso"]
        var found = Set<URL>()

        found.formUnion(spotlight(["-onlyin", home.path,
            "kMDItemFSName == '*.dmg'c || kMDItemFSName == '*.pkg'c || kMDItemFSName == '*.iso'c"], deadline: deadline)
            .map(\.standardizedFileURL))
        for folder in ["Downloads", "Desktop", "Documents"] {
            guard let walker = FileManager.default.enumerator(
                at: home.appending(path: folder), includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { continue }
            for case let url as URL in walker {
                if ScanWork.isCancelled || Date() > deadline { break }
                if walker.level > 3 { walker.skipDescendants(); continue }
                if wanted.contains(url.pathExtension.lowercased()) { found.insert(url.standardizedFileURL) }
            }
        }

        let homePath = home.standardizedFileURL.path
        let skipped = ["Library", ".Trash", "Developer"].map { homePath + "/" + $0 + "/" }
        return SafetyList.filtered(found.filter { url in
            let path = url.path
            return wanted.contains(url.pathExtension.lowercased())
                && path.hasPrefix(homePath + "/")
                && !skipped.contains(where: { path.hasPrefix($0) })
                && !path.contains(".app/")
                && !insideGitRepository(url)
                && (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
        }).sorted { $0.path < $1.path }
    }

    /// Runs a Spotlight query, giving up on cancellation or at the deadline. An empty result
    /// says nothing about the disk: Spotlight can be off, rebuilding, or filtered.
    static func spotlight(_ arguments: [String], deadline: Date) -> [URL] {
        let query = Process()
        query.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        query.arguments = arguments
        let pipe = Pipe()
        query.standardOutput = pipe
        query.standardError = FileHandle.nullDevice
        guard (try? query.run()) != nil else { return [] }

        // Read on the side: a full pipe would otherwise stall the query this loop is watching.
        let reader = DispatchSemaphore(value: 0)
        nonisolated(unsafe) var data = Data()
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            reader.signal()
        }
        while query.isRunning {
            if ScanWork.isCancelled || Date() > deadline { query.terminate(); break }
            Thread.sleep(forTimeInterval: 0.05)
        }
        reader.wait()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }

    private static func insideGitRepository(_ url: URL) -> Bool {
        var folder = url.deletingLastPathComponent().standardizedFileURL
        let homePath = home.standardizedFileURL.path
        while folder.path.count > homePath.count {
            if exists(folder.appending(path: ".git")) { return true }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }

    static func children(of url: URL, includeHidden: Bool = true) -> [URL] {
        let opts: FileManager.DirectoryEnumerationOptions = includeHidden ? [] : [.skipsHiddenFiles]
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .totalFileAllocatedSizeKey],
            options: opts
        )) ?? []
        return items.filter { $0.lastPathComponent != ".DS_Store" }
    }

    /// A path as a person would write it: "~/Library/Caches/x".
    ///
    /// Done in one place because the home path has no trailing slash, so naively replacing it
    /// with "~/" leaves a doubled separator.
    static func displayPath(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        var home = self.home.path(percentEncoded: false)
        if home.hasSuffix("/") { home.removeLast() }
        guard path == home || path.hasPrefix(home + "/") else { return path }
        return "~" + path.dropFirst(home.count)
    }

    static func exists(_ url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    static func lastModified(_ url: URL) -> Date? {
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// macOS does not expose a direct Full Disk Access status API. Probe protected files
    /// without reading their contents. macOS 27 no longer allows apps to access the local
    /// TCC database directly, so only older systems use it as a fallback.
    static func hasFullDiskAccess() -> Bool {
        canOpenAny(fullDiskAccessProbes(osMajor: ProcessInfo.processInfo.operatingSystemVersion.majorVersion))
    }

    static func fullDiskAccessProbes(osMajor: Int) -> [URL] {
        var probes = [
            home.appending(path: "Library/Safari/History.db"),
            home.appending(path: "Library/Messages/chat.db")
        ]
        if osMajor < 27 {
            probes += [
                home.appending(path: "Library/Application Support/com.apple.TCC/TCC.db"),
                URL(fileURLWithPath: "/Library/Application Support/com.apple.TCC/TCC.db")
            ]
        }
        return probes
    }

    static func canOpenAny(_ probes: [URL]) -> Bool {
        for probe in probes {
            guard let handle = try? FileHandle(forReadingFrom: probe) else { continue }
            try? handle.close()
            return true
        }
        return false
    }

    static func openFullDiskAccessSettings() {
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    /// Free space on the boot volume.
    static func freeSpace() -> Int64 {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }

    static func totalSpace() -> Int64 {
        let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeTotalCapacityKey])
        return Int64(values?.volumeTotalCapacity ?? 0)
    }

}
