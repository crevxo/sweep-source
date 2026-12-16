import AppKit

/// Only an explicit user action may trigger a folder or Automation prompt here.
enum Permissions: String, CaseIterable, Identifiable {
    case folders, automation
    var id: Self { self }

    var title: String {
        switch self {
        case .folders: return "Desktop, Documents & Downloads"
        case .automation: return "Automation"
        }
    }

    var detail: String {
        switch self {
        case .folders: return "Find large files, duplicates and old downloads."
        case .automation: return "Review login items with System Events."
        }
    }

    func openSettings() {
        let anchor = self == .folders ? "Privacy_FilesAndFolders" : "Privacy_Automation"
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    func request() async -> Bool {
        switch self {
        case .folders:
            var granted = true
            for name in ["Downloads", "Documents", "Desktop"] {
                guard !Task.isCancelled else { return false }
                let url = FileUtils.home.appending(path: name)
                do { _ = try FileManager.default.contentsOfDirectory(atPath: url.path) }
                catch CocoaError.fileReadNoSuchFile { continue }
                catch { granted = false }
            }
            return granted
        case .automation:
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-e", "tell application \"System Events\" to get the name of every login item"]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            let deadline = ContinuousClock.now + .seconds(60)
            while process.isRunning {
                guard !Task.isCancelled, ContinuousClock.now < deadline else {
                    process.terminate()
                    return false
                }
                try? await Task.sleep(for: .milliseconds(150))
            }
            return process.terminationStatus == 0
        }
    }
}
