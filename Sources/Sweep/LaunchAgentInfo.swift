import Foundation
import Darwin

/// A user launch agent's configuration describes when it can run, not whether it is running.
struct LaunchAgentInfo: Hashable {
    let label: String?
    let owner: String?
    let trigger: String
    let missing: Bool
    let disabledByDefault: Bool

    static func read(_ url: URL) -> Self? {
        guard let snapshot = FileSnapshot.read(url), snapshot.mode & S_IFMT == S_IFREG,
              snapshot.size < 1_048_576, let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first
        var owner: String?
        var missing = false
        if var path = program {
            if path.hasPrefix("~/") { path = FileUtils.home.path + String(path.dropFirst()) }
            if path.hasPrefix("/") {
                let url = URL(fileURLWithPath: path).standardizedFileURL
                if let app = url.pathComponents.first(where: { $0.hasSuffix(".app") }) {
                    owner = String(app.dropLast(4))
                }
                // Unmounted volumes and permission errors don't prove an app was removed.
                var info = stat()
                missing = !url.path.hasPrefix("/Volumes/") && stat(url.path, &info) != 0 && errno == ENOENT
            }
        }
        var triggers = [String]()
        if plist["RunAtLoad"] as? Bool == true { triggers.append("Starts at login") }
        if plist["StartInterval"] != nil || plist["StartCalendarInterval"] != nil { triggers.append("Runs on a schedule") }
        if plist["WatchPaths"] != nil || plist["QueueDirectories"] != nil { triggers.append("Watches for file changes") }
        if plist["KeepAlive"] as? Bool == true { triggers.append("Restarts if it stops") }
        return Self(label: PerformanceScanner.agentLabel(data), owner: owner,
                    trigger: triggers.isEmpty ? "Background helper" : triggers.joined(separator: " · "),
                    missing: missing, disabledByDefault: plist["Disabled"] as? Bool == true)
    }

    func canManage(_ url: URL) -> Bool {
        guard let label, !missing, !label.lowercased().hasPrefix("com.apple."),
              label == url.deletingPathExtension().lastPathComponent else { return false }
        let folder = FileUtils.home.appending(path: "Library/LaunchAgents")
        return url.deletingLastPathComponent().standardizedFileURL.path == folder.standardizedFileURL.path
            && url.resolvingSymlinksInPath().path == url.path && url.pathExtension == "plist"
    }
}

enum AgentSettings {
    private static var domain: String { "gui/\(getuid())" }

    private static func run(_ arguments: [String]) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: output, as: UTF8.self) : nil
    }

    static func overrides() -> [String: Bool]? {
        run(["print-disabled", domain]).flatMap(parse)
    }

    static func parse(_ output: String) -> [String: Bool]? {
        guard output.contains("disabled services = {"), output.contains("}") else { return nil }
        var result = [String: Bool]()
        for line in output.split(separator: "\n") where line.contains("=>") {
            let parts = line.split(separator: "\"")
            guard parts.count == 3 else { return nil }
            switch parts[2].trimmingCharacters(in: .whitespaces) {
            case "=> enabled": result[String(parts[1])] = true
            case "=> disabled": result[String(parts[1])] = false
            default: return nil
            }
        }
        return result
    }

    /// Change only future logins. Never load an executable or delete its configuration.
    static func change(_ item: ScanItem, enabled: Bool) -> [String: Bool]? {
        guard let agent = item.agent, let label = agent.label, agent.canManage(item.url),
              let snapshot = item.snapshots[item.url], FileSnapshot.read(item.url) == snapshot,
              LaunchAgentInfo.read(item.url) == agent, let before = overrides(),
              (before[label] ?? !agent.disabledByDefault) != enabled,
              FileSnapshot.read(item.url) == snapshot,
              run([enabled ? "enable" : "disable", domain + "/" + label]) != nil,
              let after = overrides(), (after[label] ?? !agent.disabledByDefault) == enabled else { return nil }
        return after
    }
}
