import Foundation

/// The list of things Sweep will not remove, whatever a scan rule says.
///
/// Every scanner routes its candidates through here, and the delete path checks again just
/// before acting. Two checks rather than one, because a rule added later must not be able to
/// reach around the guard by accident.
enum SafetyList {
    private static let userListKey = "sweep.safety.userPaths"
    private static let caseSensitive = (try? FileUtils.home.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true

    static func pathKey(_ path: String) -> String {
        // Plain ASCII paths, nearly all of them, need no Unicode normalisation; this runs per
        // file during a clean.
        if path.utf8.allSatisfy({ $0 < 0x80 }) { return caseSensitive ? path : path.lowercased() }
        let normalized = path.precomposedStringWithCanonicalMapping
        return caseSensitive ? normalized : normalized.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }

    // Scans run these checks on every file in the home folder, so everything that does not
    // depend on the path being checked is worked out once rather than per file.
    private static let homeKey = pathKey(FileUtils.home.standardizedFileURL.resolvingSymlinksInPath().path)

    private static func containsFragment(_ path: String, _ fragmentKey: String) -> Bool {
        path.hasSuffix(fragmentKey) || contains(path, fragmentKey + "/")
    }

    private static func contains(_ text: String, _ part: String) -> Bool {
        text.contains(part)
    }

    private static let libraryKey = pathKey("/Library/")

    static func explicitlyProtects(_ url: URL) -> Bool {
        explicitlyProtects(key: pathKey(url.standardizedFileURL.resolvingSymlinksInPath().path))
    }

    private static func explicitlyProtects(key path: String) -> Bool {
        userProtectedKeys.contains { protected in
            protected == "/" || path == protected || path.hasPrefix(protected + "/") || protected.hasPrefix(path + "/")
        }
    }

    /// Folders that must never be removed as a whole, even though junk may live beneath them.
    private static let structuralRoots: Set<String> = {
        let names = ["", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
                     "Pictures", "Public", "Applications", "Developer"]
        return Set(names.map { name in
            pathKey(FileUtils.home.standardizedFileURL.resolvingSymlinksInPath()
                .appendingPathComponent(name).path)
        })
    }()

    /// Paths under ~/Library that hold real user data despite looking like caches,
    /// or whose loss costs far more than the space it frees.
    private static let protectedFragments: [(fragment: String, reason: String)] = [
        ("/Library/Keychains",                 "passwords and certificates"),
        ("/Library/Mobile Documents",          "your iCloud Drive files"),
        ("/Library/CloudStorage",              "files synced from iCloud, Dropbox or OneDrive"),
        ("/Library/Application Support/com.apple.TCC", "privacy permissions"),
        ("/Library/Application Support/AddressBook",   "your contacts"),
        ("/Library/Application Support/Knowledge",     "system activity database"),
        ("/Library/Messages",                  "your message history"),
        ("/Library/Mail",                      "your mail — attachments are handled separately"),
        ("/Library/Caches/CloudKit",           "iCloud sync state; clearing forces a full resync"),
        ("/Library/Caches/com.apple.containermanagerd", "app container bookkeeping"),
        ("/Library/Caches/Adobe",              "Adobe licence state"),
        ("/Library/Group Containers/group.com.apple.notes", "your notes"),
    ]

    private static let fragmentKeys: [(key: String, homeKey: String, reason: String)] =
        protectedFragments.map { (pathKey($0.fragment), homeKey + pathKey($0.fragment), $0.reason) }

    /// Anything belonging to a password manager, wherever it lives. Losing a vault is
    /// not a recoverable mistake, and the space is never worth it.
    private static let protectedVendors: [String] = [
        "1password", "agilebits", "bitwarden", "keepassxc", "dashlane",
        "lastpass", "enpass", "strongbox", "nordpass", "proton"
    ]

    /// Extra paths the user has chosen to protect.
    static var userProtectedPaths: [String] {
        get { protectedCache().paths }
        set {
            UserDefaults.standard.set(newValue, forKey: userListKey)
            cacheLock.withLock { cache = nil }
        }
    }

    private static var userProtectedKeys: [String] { protectedCache().keys }

    /// Resolved once and reused until the list changes; resolving every entry's symlinks for
    /// every file scanned was most of the cost of a duplicate scan.
    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: (source: [String], paths: [String], keys: [String])?

    private static func protectedCache() -> (paths: [String], keys: [String]) {
        let source = UserDefaults.standard.stringArray(forKey: userListKey) ?? []
        if let cached = cacheLock.withLock({ cache }), cached.source == source {
            return (cached.paths, cached.keys)
        }
        let paths = source.map { URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }
        let keys = paths.map(pathKey)
        cacheLock.withLock { cache = (source, paths, keys) }
        return (paths, keys)
    }

    static func addUserProtectedPath(_ url: URL) {
        var list = userProtectedPaths
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard !list.contains(path) else { return }
        list.append(path)
        userProtectedPaths = list
    }

    static func removeUserProtectedPath(_ path: String) {
        userProtectedPaths = userProtectedPaths.filter { $0 != path }
    }

    /// Why this path is off limits, or nil when it is fine to remove.
    static func protectionReason(for url: URL) -> String? {
        protectionReason(key: pathKey(url.standardizedFileURL.resolvingSymlinksInPath().path))
    }

    /// The same check for a path that is already resolved, so a folder's contents can be
    /// checked without resolving every file's symlinks again.
    private static func protectionReason(key path: String) -> String? {
        let home = homeKey

        // Nothing outside the user's own home is ever Sweep's business.
        guard path == home || path.hasPrefix(home + "/") else {
            return "outside your home folder"
        }

        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if structuralRoots.contains(trimmed) {
            return "a folder macOS depends on"
        }

        let lowered = caseSensitive ? trimmed.lowercased() : trimmed
        for vendor in protectedVendors where contains(lowered, vendor) {
            return "password manager data"
        }

        // Every fragment sits under a Library folder, and an ancestor of one is shorter than it.
        let asParent = trimmed + "/"
        if contains(trimmed + "/", libraryKey) || trimmed.utf8.count < homeKey.utf8.count + 64 {
            for entry in fragmentKeys where containsFragment(trimmed, entry.key)
                || entry.homeKey.hasPrefix(asParent) {
                return entry.reason
            }
        }

        if explicitlyProtects(key: path) { return "on your protected list" }

        return nil
    }

    static func isProtected(_ url: URL) -> Bool {
        protectionReason(for: url) != nil
    }

    /// Whether a scanner should refuse to look *inside* a folder.
    ///
    /// This is deliberately narrower than `isProtected`. Downloads and Documents must never be
    /// deleted as folders, but their contents are exactly what a large-file or duplicate scan
    /// needs to see — treating "undeletable" as "unreadable" made those scans find nothing.
    static func blocksTraversal(_ url: URL) -> Bool {
        let path = pathKey(url.standardizedFileURL.resolvingSymlinksInPath().path)
        let home = homeKey
        guard path == home || path.hasPrefix(home + "/") else { return true }

        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path

        // Structural roots are containers we must not delete, not places we must not look.
        if explicitlyProtects(key: path) { return true }
        if structuralRoots.contains(trimmed) { return false }

        let lowered = trimmed.lowercased()
        if protectedVendors.contains(where: { lowered.contains($0) }) { return true }
        if fragmentKeys.contains(where: { containsFragment(trimmed, $0.key) }) { return true }
        return userProtectedKeys.contains { trimmed == $0 || trimmed.hasPrefix($0 + "/") }
    }

    /// App bundles outside the home folder are removable only through the uninstaller.
    static func canUninstall(_ url: URL) -> Bool {
        let normalized = url.standardizedFileURL
        guard normalized.pathExtension == "app",
              (try? normalized.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
              let bundle = Bundle(url: normalized),
              let id = bundle.bundleIdentifier, !id.lowercased().hasPrefix("com.apple."),
              id.lowercased() != Bundle.main.bundleIdentifier?.lowercased(), id.lowercased() != "com.santiago.sweep" else { return false }
        let parent = normalized.deletingLastPathComponent().resolvingSymlinksInPath().path
        if parent == "/Applications" || parent == "/Applications/Utilities" {
            let path = normalized.path.lowercased()
            return !protectedVendors.contains(where: { path.contains($0) })
                && !explicitlyProtects(normalized)
        }
        return !isProtected(normalized)
    }

    /// A removable parent must not carry protected descendants along with it.
    /// This disk walk runs only in the cleanup worker, never while drawing a row.
    static func removalProtectionReason(for url: URL, appBundle: Bool = false, inspecting staged: URL? = nil) -> String? {
        if appBundle && staged == nil {
            guard canUninstall(url) else { return "This app is protected." }
        } else if !appBundle, let reason = protectionReason(for: url) { return reason }
        let root = staged ?? url
        guard let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else {
            return "Could not inspect this item."
        }
        if values.isSymbolicLink == true || values.isDirectory != true { return nil }
        var unreadable = false
        // Resolved once; symlinked children are skipped below, so a child's real path is the
        // resolved root plus its relative path.
        let resolvedRoot = url.standardizedFileURL.resolvingSymlinksInPath().path
        guard let walker = FileManager.default.enumerator(
            at: root, includingPropertiesForKeys: [.isSymbolicLinkKey], options: [],
            errorHandler: { _, _ in unreadable = true; return false }
        ) else { return "Could not inspect this folder." }
        for case let child as URL in walker {
            if (try? child.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            let relative = String(child.path.dropFirst(root.path.count + 1))
            let key = pathKey(resolvedRoot + "/" + relative)
            // System app bundles have been validated separately; still honor explicit exclusions.
            if appBundle && !key.hasPrefix(homeKey + "/") {
                if explicitlyProtects(key: key) {
                    return "Contains a protected item."
                }
            } else if let reason = protectionReason(key: key) { return reason }
        }
        return unreadable ? "Could not inspect everything in this folder." : nil
    }

    /// Convenience for scanners: drop anything protected before it is ever offered.
    static func filtered(_ urls: [URL]) -> [URL] {
        urls.filter { !isProtected($0) }
    }
}
