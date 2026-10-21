import Foundation

enum CleanupWording {
    static func message(kind: AppModel.RemovalKind, permanent: Bool, permanentBytes: Int64,
                        everyCopy: Bool, applications: Bool) -> String {
        let warning = everyCopy ? "Every copy in at least one duplicate set is selected. No copy will remain. " : ""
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
            return warning + (applications
                ? "The app and its support files go to the Trash. System-level files need your admin password. Shared or protected files are kept."
                : "Selected files and entire selected folders go to the Trash. Folder sizes are estimates. You can restore them until you empty the Trash.")
        case .disable: return ""
        }
    }
}
