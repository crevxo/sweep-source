import Foundation
import Darwin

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
        let names = loginItemNames()
        for name in names ?? [] {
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
            note: names == nil
                ? "Couldn’t check login items. Review Automation in My Activity › Settings."
                : loginItems.isEmpty
                    ? "No classic login items found. See System Settings › General › Login Items for newer apps."
                    : "Apps that launch when you log in.",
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
    private static func loginItemNames() -> [String]? {
        let script = "JSON.stringify(Application('System Events').loginItems.name())"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }

        let deadline = Date().addingTimeInterval(4)
        while process.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
        }
        if process.isRunning {
            process.terminate()
            return nil
        }

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0 else { return nil }

        return parseLoginItemNames(data)
    }

    static func parseLoginItemNames(_ data: Data) -> [String] {
        (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    /// True when the agent launches something that is not on disk any more.
    static func targetIsMissing(_ plist: URL) -> Bool {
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
    static func agentLabel(_ data: Data) -> String? {
        guard let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let label = plist["Label"] as? String, PrivilegedHelper.isPlausibleIdentifier(label) else { return nil }
        return label
    }

    static func unloadAgent(at url: URL, expected: FileSnapshot? = nil) -> Bool {
        guard let before = FileSnapshot.read(url), expected == nil || expected == before,
              let parent = try? DirectoryHandle(url.deletingLastPathComponent()) else { return false }
        let fd = openat(parent.fd, url.lastPathComponent, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { return false }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var opened = stat()
        guard fstat(fd, &opened) == 0, FileSnapshot(opened) == before else { return false }
        guard let data = try? handle.readToEnd(), let label = agentLabel(data), FileSnapshot.read(url) == before,
              parent.snapshot(url.lastPathComponent) == before else { return false }
        let target = "gui/\(getuid())/\(label)"
        func run(_ verb: String) -> (Int32, String)? {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
            process.arguments = [verb, target]
            process.standardOutput = FileHandle.nullDevice
            let pipe = Pipe()
            process.standardError = pipe
            guard (try? process.run()) != nil else { return nil }
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (process.terminationStatus, String(decoding: output, as: UTF8.self))
        }
        guard let state = run("print") else { return false }
        if state.0 != 0 { return state.1.contains("Could not find service") }
        return run("bootout")?.0 == 0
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
