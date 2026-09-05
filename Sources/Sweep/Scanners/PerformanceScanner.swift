import Foundation

/// A maintenance job the user can run by hand. Only jobs that work without an admin
/// password are listed — anything needing sudo would just fail silently in a GUI app.
struct MaintenanceTask: Identifiable {
    let id = UUID()
    var name: String
    var icon: String
    var detail: String
    var command: [String]
    var running: Bool = false
    var finished: Bool = false
}

enum PerformanceScanner {
    private static var h: URL { FileUtils.home }

    static let tasks: [MaintenanceTask] = [
        MaintenanceTask(
            name: "Flush DNS Cache",
            icon: "network",
            detail: "Fixes sites that load for everyone else but not for you.",
            command: ["/usr/bin/dscacheutil", "-flushcache"]
        ),
        MaintenanceTask(
            name: "Rebuild Launch Services",
            icon: "arrow.triangle.2.circlepath",
            detail: "Repairs duplicate or wrong 'Open With' entries in Finder.",
            // -kill was removed by Apple and now makes lsregister exit non-zero without
            // doing anything, which is why this always reported failure.
            command: ["/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister",
                      "-r", "-domain", "local", "-domain", "user"]
        ),
        MaintenanceTask(
            name: "Clear Quick Look Cache",
            icon: "eye.fill",
            detail: "Fixes blank or stale previews when you press space on a file.",
            command: ["/usr/bin/qlmanage", "-r", "cache"]
        ),
        MaintenanceTask(
            name: "Rebuild Font Cache",
            icon: "textformat",
            detail: "Fixes garbled or missing fonts in apps.",
            // The ATS.framework copy no longer ships; the tool lives in /usr/bin now.
            command: ["/usr/bin/atsutil", "databases", "-removeUser"]
        )
    ]

    /// Login items and background agents, as two groups.
    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await ScanWork.run { collect(progress: progress) }
    }

    private static func collect(progress: @escaping ProgressReport) -> [ScanGroup] {
        var groups: [ScanGroup] = []

        progress("Login items", 0.2)
        var loginItems: [ScanItem] = []
        for name in loginItemNames() {
            loginItems.append(ScanItem(
                name: name,
                url: URL(fileURLWithPath: "/loginitem/\(name)"),   // marker, never touched on disk
                size: 0,
                detail: "Opens automatically when you log in",
                selected: false
            ))
        }
        groups.append(ScanGroup(
            name: "Login Items",
            icon: "power",
            note: loginItems.isEmpty
                ? "None found. Newer apps register startup differently and stay invisible here — check System Settings › General › Login Items."
                : "Apps that launch themselves when you log in.",
            items: loginItems,
            expanded: true
        ))

        progress("Background items", 0.6)
        var agents: [ScanItem] = []
        for folder in ["Library/LaunchAgents"] {
            let dir = h.appending(path: folder)
            guard FileUtils.exists(dir) else { continue }
            for plist in FileUtils.children(of: dir) where plist.pathExtension == "plist" {
                // An agent pointing at a binary that no longer exists cannot do anything except
                // make macOS complain at every login, so those are safe to tick by default.
                let broken = targetIsMissing(plist)
                agents.append(ScanItem(
                    name: friendlyAgentName(plist),
                    url: plist,
                    size: FileUtils.size(of: plist),
                    detail: broken
                        ? "Broken — points at software that is no longer installed"
                        : "Runs in the background · \(plist.lastPathComponent)",
                    selected: broken
                ))
            }
        }
        if !agents.isEmpty {
            agents.sort { $0.name < $1.name }
            groups.append(ScanGroup(
                name: "Background Items",
                icon: "gearshape.2.fill",
                note: "Helpers that run whether or not their app is open.",
                items: agents,
                expanded: true
            ))
        }

        progress("Done", 1)
        return groups
    }

    /// System Events knows the classic login-item list. Modern apps register through
    /// SMAppService instead and simply are not enumerable, so this is a partial picture.
    ///
    /// The call needs Automation permission, and if macOS has not granted it the AppleScript
    /// can block indefinitely — so it runs on a short leash and gives up rather than hanging.
    private static func loginItemNames() -> [String] {
        let script = "tell application \"System Events\" to get the name of every login item"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return [] }

        let deadline = Date().addingTimeInterval(4)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            return []
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else { return [] }

        return String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// True when the agent launches something that is not on disk any more.
    private static func targetIsMissing(_ plist: URL) -> Bool {
        guard let data = try? Data(contentsOf: plist),
              let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return false }

        var program: String?
        if let direct = parsed["Program"] as? String {
            program = direct
        } else if let arguments = parsed["ProgramArguments"] as? [String], let first = arguments.first {
            program = first
        }

        guard var path = program, !path.isEmpty else { return false }
        if path.hasPrefix("~") {
            path = FileUtils.home.path(percentEncoded: false) + String(path.dropFirst(1))
        }
        // Bare command names are resolved via PATH at launch, so absence proves nothing.
        guard path.hasPrefix("/") else { return false }
        return !FileManager.default.fileExists(atPath: path)
    }

    /// Turns "com.spotify.webhelper.plist" into "Spotify webhelper".
    private static func friendlyAgentName(_ url: URL) -> String {
        let base = url.deletingPathExtension().lastPathComponent
        let parts = base.split(separator: ".")
        guard parts.count > 2 else { return base }
        let words = parts.dropFirst(2).joined(separator: " ")
        return words.isEmpty ? base : words.prefix(1).uppercased() + words.dropFirst()
    }

    static func removeLoginItem(named name: String) -> Bool {
        let name = name.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let script = "tell application \"System Events\" to delete login item \"\(name)\""
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }

    /// Unloads an agent before its plist goes to the Trash, so it stops now rather than at reboot.
    static func unloadAgent(at url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = ["bootout", "gui/\(getuid())/\(url.deletingPathExtension().lastPathComponent)"]
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    @discardableResult
    static func run(_ task: MaintenanceTask) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: task.command[0])
        process.arguments = Array(task.command.dropFirst())
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
