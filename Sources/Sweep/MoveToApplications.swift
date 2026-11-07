import AppKit

/// Opened straight from Downloads, Sweep would stay there for good. The first launch from
/// anywhere outside an Applications folder offers to move it, the way most Mac apps do.
@MainActor
enum MoveToApplications {
    static func offerIfNeeded() {
        let current = originalLocation(of: Bundle.main.bundleURL)
        // Asked once per place: someone who keeps Sweep there on purpose is not asked every launch.
        let declinedKey = "sweep.moveDeclinedPath"
        guard needsMove(current.path), UserDefaults.standard.string(forKey: declinedKey) != current.path else { return }

        let destination = URL(fileURLWithPath: "/Applications").appendingPathComponent(current.lastPathComponent)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Move Sweep to your Applications folder?"
        let place = current.path.hasPrefix("/Volumes/") ? "the installer" : current.deletingLastPathComponent().lastPathComponent
        alert.informativeText = "It is running from \(place). "
            + (FileManager.default.fileExists(atPath: destination.path)
               ? "The copy already in Applications goes to the Trash."
               : "Sweep will reopen from Applications.")
        alert.addButton(withTitle: "Move to Applications")
        alert.addButton(withTitle: "Not Now")
        guard alert.runModal() == .alertFirstButtonReturn else {
            UserDefaults.standard.set(current.path, forKey: declinedKey)
            return
        }

        // Copied in beside the old copy first, so a failed copy never leaves Applications empty.
        let fm = FileManager.default
        let staged = destination.deletingLastPathComponent().appendingPathComponent(".moving-\(UUID().uuidString).app")
        var trashed: NSURL?
        do {
            try fm.copyItem(at: current, to: staged)
            if fm.fileExists(atPath: destination.path) { try fm.trashItem(at: destination, resultingItemURL: &trashed) }
            try fm.moveItem(at: staged, to: destination)
        } catch {
            try? fm.removeItem(at: staged)
            if let trashed { try? fm.moveItem(at: trashed as URL, to: destination) }
            fail("Sweep could not move itself", "Drag Sweep into the Applications folder in Finder instead. \(error.localizedDescription)")
            return
        }
        try? fm.trashItem(at: current, resultingItemURL: nil)

        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: config) { _, error in
            DispatchQueue.main.async {
                // Quitting is only safe once the new copy is running.
                if let error {
                    fail("Sweep is in Applications but could not reopen", "Open it from the Applications folder. \(error.localizedDescription)")
                } else {
                    NSApp.terminate(nil)
                }
            }
        }
    }

    private static func fail(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.runModal()
    }

    /// Anywhere but an Applications folder, except build output, which is run in place on purpose.
    nonisolated static func needsMove(_ path: String, home: String = NSHomeDirectory()) -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        return parent != "/Applications" && !parent.hasPrefix("/Applications/")
            && parent != home + "/Applications" && !parent.hasPrefix(home + "/Applications/")
            && (parent as NSString).lastPathComponent != "dist"
    }

    /// A downloaded app opened from Downloads runs from a hidden read-only copy (App
    /// Translocation). Moving that copy would do nothing, so find where the real one sits.
    private static func originalLocation(of url: URL) -> URL {
        guard url.path.contains("/AppTranslocation/"),
              let security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY),
              let symbol = dlsym(security, "SecTranslocateCreateOriginalPathForURL") else { return url }
        typealias Original = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
        let original = unsafeBitCast(symbol, to: Original.self)
        return original(url as CFURL, nil).map { $0.takeRetainedValue() as URL } ?? url
    }
}
