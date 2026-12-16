import Foundation

struct SystemJunkSelection {
    // nil means never measured. An empty selection is an explicit choice.
    private(set) var measured: Set<String>?
    var keys: Set<String> { measured ?? Self.defaults }
    static let defaults: Set<String> = ["system-caches", "system-logs", "rotated-logs"]

    mutating func refresh(available: Set<String>) {
        measured = keys.intersection(available)
    }

    mutating func toggle(_ key: String) {
        guard var next = measured else { return }
        if !next.insert(key).inserted { next.remove(key) }
        measured = next
    }
}

enum CleanupWording {
    static func systemConfirmation(count: Int, permanent: Bool, kind: AppModel.RemovalKind)
        -> (title: String, button: String) {
        if count == 0 { return ("Permanently erase system junk?", "Erase System Junk") }
        if permanent || kind == .permanent {
            return ("Permanently erase the selection and system junk?", "Erase Permanently")
        }
        return ("Clean selected items and permanently erase system junk?", "Clean & Erase System Junk")
    }

    static func message(kind: AppModel.RemovalKind, permanent: Bool, permanentBytes: Int64,
                        everyCopy: Bool, applications: Bool) -> String {
        let warning = everyCopy ? "Every copy in at least one duplicate set is selected. No copy will remain. " : ""
        if applications {
            let action = permanent ? "are permanently erased" : "go to the Trash"
            return "The app and its selected support files \(action). Shared and protected files stay. Sweep asks for admin approval before permanently erasing any system files."
        }
        if kind == .disable {
            return permanent
                ? "Login items are unregistered. Selected background-agent files are permanently erased and cannot be recovered."
                : "Login items are unregistered and background agents go to the Trash. Nothing else is touched."
        }
        if permanent { return warning + "Permanent deletion is turned on. All selected files and folders skip the Trash and cannot be recovered." }
        switch kind {
        case .permanent:
            return "These are already in your Trash. This erases them permanently and cannot be undone."
        case .mixed:
            return warning + "\(formatBytes(permanentBytes)) is already in your Trash and will be erased permanently. Everything else moves to the Trash and stays recoverable."
        case .trash:
            return warning + "Selected files and entire selected folders go to the Trash. Folder sizes are estimates. You can restore them until you empty the Trash."
        case .disable: return ""
        }
    }
}
