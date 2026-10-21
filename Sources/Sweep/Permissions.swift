import Foundation
import AppKit

/// What Sweep needs from macOS, whether it has it, and how to ask.
///
/// macOS grants none of this silently: Full Disk Access can only be opened in Settings, and
/// the others prompt the first time the app actually touches the thing they protect.
@Observable
@MainActor
final class Permissions {
    enum State { case granted, denied, unknown }

    struct Item: Identifiable {
        let id: Kind
        var title: String
        var why: String
        var state: State
        /// True when the only route is System Settings rather than a prompt.
        var manualOnly: Bool
    }

    enum Kind: String, CaseIterable {
        case fullDisk, automation, folders
    }

    var fullDisk: State = .unknown
    var automation: State = .unknown
    var folders: State = .unknown
    @ObservationIgnored private var pendingRefresh: Task<Void, Never>?

    var items: [Item] {
        [
            Item(id: .fullDisk,
                 title: "Full Disk Access",
                 why: "Lets Sweep see caches and leftovers across your Library. Without it every scan under-reports, often by gigabytes.",
                 state: fullDisk,
                 manualOnly: true),
            Item(id: .automation,
                 title: "Automation",
                 why: "Lets Sweep read which apps launch when you log in, so Performance can turn them off.",
                 state: automation,
                 manualOnly: false),
            Item(id: .folders,
                 title: "Desktop, Documents & Downloads",
                 why: "Lets Sweep find large files, duplicates and old downloads in the folders you actually use.",
                 state: folders,
                 manualOnly: false)
        ]
    }

    var allGranted: Bool { items.allSatisfy { $0.state == .granted } }

    // MARK: - Checking

    func refresh() {
        guard pendingRefresh == nil else { return }
        pendingRefresh = Task {
            let result = await Task.detached(priority: .utility) {
                (FileUtils.hasFullDiskAccess(), Self.canReadUserFolders(), Self.automationState())
            }.value
            fullDisk = result.0 ? .granted : .denied
            folders = result.1 ? .granted : .denied
            automation = result.2
            pendingRefresh = nil
        }
    }

    /// Reading one entry from each protected folder is enough to know whether we are allowed in.
    private nonisolated static func canReadUserFolders() -> Bool {
        ["Downloads", "Documents", "Desktop"].allSatisfy { name in
            let url = FileUtils.home.appending(path: name)
            guard FileUtils.exists(url) else { return true }
            return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
        }
    }

    /// Asks System Events for something trivial. Success means Automation is granted;
    /// a non-zero exit means it is not. Kept on a short leash so a missing grant cannot hang.
    private nonisolated static func automationState() -> State {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", "tell application \"System Events\" to return name"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        guard (try? process.run()) != nil else { return .unknown }

        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            return .denied
        }
        return process.terminationStatus == 0 ? .granted : .denied
    }

    // MARK: - Requesting

    func request(_ kind: Kind) {
        switch kind {
        case .fullDisk:
            FileUtils.openFullDiskAccessSettings()

        case .automation:
            // Running the script is what raises the prompt; the answer arrives asynchronously.
            Task.detached(priority: .userInitiated) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                process.arguments = [
                    "-e", "tell application \"System Events\" to get the name of every login item"
                ]
                process.standardOutput = FileHandle.nullDevice
                process.standardError = FileHandle.nullDevice
                try? process.run()
                process.waitUntilExit()
                await MainActor.run { self.refresh() }
            }

        case .folders:
            // Touching each folder is what triggers macOS to ask.
            Task.detached(priority: .userInitiated) {
                for name in ["Downloads", "Documents", "Desktop"] {
                    let url = FileUtils.home.appending(path: name)
                    _ = try? FileManager.default.contentsOfDirectory(atPath: url.path)
                }
                await MainActor.run { self.refresh() }
            }
        }
    }

    func openPrivacySettings(for kind: Kind) {
        let anchor: String
        switch kind {
        case .fullDisk:   anchor = "Privacy_AllFiles"
        case .automation: anchor = "Privacy_Automation"
        case .folders:    anchor = "Privacy_FilesAndFolders"
        }
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") else { return }
        NSWorkspace.shared.open(url)
    }
}
