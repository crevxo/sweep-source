import Foundation

/// Something a clean left behind, in words a person can act on: what it was, why it stayed,
/// and what to do next. `reason` stays exactly as the delete path reported it, because other
/// code compares it; only what is shown gets translated.
struct CleanupFailure: Equatable, Sendable {
    var name: String? = nil
    var reason: String
    /// The item that stayed, for Show in Finder.
    var url: URL? = nil
    /// The file inside `url` that made Sweep refuse the whole folder.
    var blockedBy: URL? = nil
    /// Set when the failure already knows its own remedy.
    var advice: String? = nil
    /// How many items this stands for. Zero when nothing was left behind, such as a history
    /// that could not be saved, or when the number is not known.
    var count = 1

    /// The tail of the finish screen's summary line, or nothing when no item stayed.
    static func leftInPlace(_ failures: [CleanupFailure]) -> String {
        let left = failures.reduce(0) { $0 + $1.count }
        return left == 0 ? "" : " \(left) left in place."
    }

    var explanation: String { Self.explain(reason, blockedBy: blockedBy, inTrash: inTrash).what }
    var nextStep: String? { advice ?? Self.explain(reason, blockedBy: blockedBy, inTrash: inTrash).next }
    /// Points at the file that caused the refusal when there is one, since that is what to check.
    var revealURL: URL? { blockedBy ?? url }

    private var inTrash: Bool { url?.pathComponents.contains(".Trash") == true }

    static let unidentifiedReason = "This item could not be identified when scanned. Scan again."

    static func explain(_ reason: String, blockedBy: URL? = nil, inTrash: Bool = false) -> (what: String, next: String?) {
        if reason == SafetyList.passwordReason {
            let what = blockedBy.map { "Kept because “\($0.lastPathComponent)” inside it looks like it belongs to a password manager." }
                ?? "Kept because it, or something inside it, looks like it belongs to a password manager."
            return (what, "If you're sure there are no passwords in it, delete it in Finder.")
        }
        if reason == SafetyList.userListReason {
            return ("Kept because it is, or contains, something on your protected list.",
                    "If you want it gone, delete it in Finder.")
        }
        if SafetyList.libraryReasons.contains(reason) {
            return ("Kept because it holds data Sweep never deletes: \(reason).", "Nothing to do.")
        }
        if reason == String(cString: strerror(EPERM)) || reason == String(cString: strerror(EACCES)) {
            return ("macOS didn't let Sweep remove this.", inTrash
                ? "Empty the Trash in Finder, which can ask for your password."
                : "Turn on Sweep in System Settings › Privacy & Security › Full Disk Access and clean again. If it still stays, delete it in Finder.")
        }
        if reason == unidentifiedReason {
            return ("Kept because Sweep couldn't tell whether it's still the item it scanned.", "Scan again, then clean.")
        }
        if reason.localizedCaseInsensitiveContains("changed") {
            return ("Kept because it changed after the scan, so an app may be using it.",
                    "Quit the app that uses it, then scan and clean again.")
        }
        return (reason, nil)
    }
}
