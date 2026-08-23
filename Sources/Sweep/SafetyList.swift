import Foundation

/// The list of things Sweep will not remove, whatever a scan rule says.
///
/// Every scanner routes its candidates through here, and the delete path checks again just
/// before acting. Two checks rather than one, because a rule added later must not be able to
/// reach around the guard by accident.
enum SafetyList {
    private static let userListKey = "sweep.safety.userPaths"

    /// Folders that must never be removed as a whole, even though junk may live beneath them.
    private static var structuralRoots: Set<String> {
        let home = FileUtils.home.path(percentEncoded: false)
        let names = ["", "Desktop", "Documents", "Downloads", "Library", "Movies", "Music",
                     "Pictures", "Public", "Applications", "Developer"]
        return Set(names.map { name in
            name.isEmpty ? home : home + (home.hasSuffix("/") ? "" : "/") + name
        })
    }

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

    /// Anything belonging to a password manager, wherever it lives. Losing a vault is
    /// not a recoverable mistake, and the space is never worth it.
    private static let protectedVendors: [String] = [
        "1password", "agilebits", "bitwarden", "keepassxc", "dashlane",
        "lastpass", "enpass", "strongbox", "nordpass", "proton"
    ]

    /// Extra paths the user has chosen to protect.
    static var userProtectedPaths: [String] {
        get { UserDefaults.standard.stringArray(forKey: userListKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: userListKey) }
    }

    static func addUserProtectedPath(_ url: URL) {
        var list = userProtectedPaths
        let path = url.path(percentEncoded: false)
        guard !list.contains(path) else { return }
        list.append(path)
        userProtectedPaths = list
    }

    static func removeUserProtectedPath(_ path: String) {
        userProtectedPaths = userProtectedPaths.filter { $0 != path }
    }

    /// Why this path is off limits, or nil when it is fine to remove.
    static func protectionReason(for url: URL) -> String? {
        let path = url.path(percentEncoded: false)
        let home = FileUtils.home.path(percentEncoded: false)

        // Nothing outside the user's own home is ever Sweep's business.
        guard path.hasPrefix(home) else {
            return "outside your home folder"
        }

        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        if structuralRoots.contains(trimmed) {
            return "a folder macOS depends on"
        }

        let lowered = trimmed.lowercased()
        for vendor in protectedVendors where lowered.contains(vendor) {
            return "password manager data"
        }

        for entry in protectedFragments where trimmed.contains(entry.fragment) {
            return entry.reason
        }

        for protectedPath in userProtectedPaths
        where trimmed == protectedPath || trimmed.hasPrefix(protectedPath + "/") {
            return "on your protected list"
        }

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
        let path = url.path(percentEncoded: false)
        let home = FileUtils.home.path(percentEncoded: false)
        guard path.hasPrefix(home) else { return true }

        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path

        // Structural roots are containers we must not delete, not places we must not look.
        if structuralRoots.contains(trimmed) { return false }

        let lowered = trimmed.lowercased()
        if protectedVendors.contains(where: { lowered.contains($0) }) { return true }
        if protectedFragments.contains(where: { trimmed.contains($0.fragment) }) { return true }
        return userProtectedPaths.contains {
            trimmed == $0 || trimmed.hasPrefix($0 + "/")
        }
    }

    /// Convenience for scanners: drop anything protected before it is ever offered.
    static func filtered(_ urls: [URL]) -> [URL] {
        urls.filter { !isProtected($0) }
    }
}
