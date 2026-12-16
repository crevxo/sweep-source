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
        "lastpass", "enpass", "strongbox", "nordpass"
    ]

    /// "Proton" is also an ordinary word in other software: PyTorch ships a proton_utils.py,
    /// and matching it anywhere refused whole package caches. It counts as the vendor only as
    /// a word of its own (Proton Pass, me.proton.pass) or joined to one of its products.
    private static let protonProducts = ["pass", "mail", "vpn", "drive", "authenticator", "wallet", "calendar"]

    /// Expects a lowercased path.
    static func belongsToPasswordManager(_ path: String) -> Bool {
        if protectedVendors.contains(where: { contains(path, $0) }) { return true }
        // Runs per file during scans, and almost no path gets past this line.
        guard contains(path, "proton") else { return false }
        func isWordCharacter(_ character: Character) -> Bool {
            character.isLetter || character.isNumber || character == "_"
        }
        var rest = path[...]
        while let match = rest.range(of: "proton") {
            let before = match.lowerBound == path.startIndex ? nil : path[path.index(before: match.lowerBound)]
            let after = path[match.upperBound...]
            let startsWord = before.map { !isWordCharacter($0) } ?? true
            let endsWord = after.first.map { !isWordCharacter($0) } ?? true
            if startsWord && endsWord { return true }
            let product = after.drop { $0 == "_" }
            if protonProducts.contains(where: { product.hasPrefix($0) }) { return true }
            rest = after
        }
        return false
    }

    static let passwordReason = "password manager data"
    static let userListReason = "on your protected list"
    static let libraryReasons = Set(protectedFragments.map(\.reason))

    /// Extra paths the user has chosen to protect.
    static var userProtectedPaths: [String] {
        get { protectedCache().paths }
        set {
            UserDefaults.standard.set(newValue, forKey: userListKey)
            cacheLock.withLock { cache = nil }
        }
    }

    private static var userProtectedKeys: [String] { protectedCache().keys }

    /// Resolving is cached for scans, but a protected path can start pointing elsewhere, so
    /// anything about to remove files asks for a fresh answer first.
    static func reloadProtectedPaths() {
        cacheLock.withLock { cache = nil }
    }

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
        if belongsToPasswordManager(lowered) { return passwordReason }

        // Every fragment sits under a Library folder, and an ancestor of one is shorter than it.
        let asParent = trimmed + "/"
        if contains(trimmed + "/", libraryKey) || trimmed.utf8.count < homeKey.utf8.count + 64 {
            for entry in fragmentKeys where containsFragment(trimmed, entry.key)
                || entry.homeKey.hasPrefix(asParent) {
                return entry.reason
            }
        }

        if explicitlyProtects(key: path) { return userListReason }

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
        if belongsToPasswordManager(lowered) { return true }
        if fragmentKeys.contains(where: { containsFragment(trimmed, $0.key) }) { return true }
        return userProtectedKeys.contains { trimmed == $0 || trimmed.hasPrefix($0 + "/") }
    }

    // Both generations of iWork are separately installed App Store apps.
    static func isIWorkApp(_ identifier: String) -> Bool {
        switch identifier.lowercased() {
        case "com.apple.pages", "com.apple.numbers", "com.apple.keynote",
             "com.apple.iwork.pages", "com.apple.iwork.numbers", "com.apple.iwork.keynote":
            return true
        default: return false
        }
    }

    /// App bundles outside the home folder are removable only through the uninstaller.
    static func canUninstall(_ url: URL) -> Bool {
        let normalized = url.standardizedFileURL
        guard normalized.pathExtension == "app",
              (try? normalized.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true,
              let bundle = Bundle(url: normalized),
              let id = bundle.bundleIdentifier, !id.lowercased().hasPrefix("com.apple.") || isIWorkApp(id),
              id.lowercased() != Bundle.main.bundleIdentifier?.lowercased(), id.lowercased() != "com.santiago.sweep" else { return false }
        let parent = normalized.deletingLastPathComponent().resolvingSymlinksInPath().path
        if parent == "/Applications" || parent == "/Applications/Utilities" {
            let path = normalized.path.lowercased()
            return !belongsToPasswordManager(path)
                && !explicitlyProtects(normalized)
        }
        return !isProtected(normalized)
    }

    /// A removable parent must not carry protected descendants along with it. Returns the
    /// check for one path inside `url`, relative to it. Symlinks inside are never followed by
    /// removal, so each path's real location is the resolved root plus its relative path.
    static func contentCheck(for url: URL, appBundle: Bool = false) -> (String) -> String? {
        let root = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).path
        let iWorkContainer = url.deletingLastPathComponent().lastPathComponent == "Containers"
            && isIWorkApp(url.lastPathComponent)
        return { relative in
            if iWorkContainer && (relative.hasPrefix("Data/Documents/")
                || relative.hasPrefix("Data/Library/Autosave Information/")) {
                return "This app container holds documents or autosaved work."
            }
            let key = pathKey(root + "/" + relative)
            // System app bundles have been validated separately; still honor explicit exclusions.
            if appBundle && !key.hasPrefix(homeKey + "/") {
                return explicitlyProtects(key: key) ? "Contains a protected item." : nil
            }
            return protectionReason(key: key)
        }
    }

    /// Convenience for scanners: drop anything protected before it is ever offered.
    static func filtered(_ urls: [URL]) -> [URL] {
        urls.filter { !isProtected($0) }
    }
}
