import AppKit

/// Opened straight from Downloads, Sweep would stay there for good. The first launch from
/// anywhere outside an Applications folder offers to move it, the way most Mac apps do.
@MainActor
enum MoveToApplications {
    static func offerIfNeeded() {
        let current = originalLocation(of: Bundle.main.bundleURL)
        guard needsMove(current.path) else { return }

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
        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            let fm = FileManager.default
            if fm.fileExists(atPath: destination.path) { try fm.trashItem(at: destination, resultingItemURL: nil) }
            try fm.copyItem(at: current, to: destination)
            try? fm.trashItem(at: current, resultingItemURL: nil)
        } catch {
            let failed = NSAlert()
            failed.messageText = "Sweep could not move itself"
            failed.informativeText = "Drag Sweep into the Applications folder in Finder instead. \(error.localizedDescription)"
            failed.runModal()
            return
        }

        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: destination, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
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
