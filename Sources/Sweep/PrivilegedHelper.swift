import Foundation

/// Runs the one privileged operation Sweep has, via an admin prompt.
///
/// Rather than installing a permanent root daemon, Sweep ships a fixed script and asks macOS
/// to run *that* as root, passing only an operation name. Root never receives a path from the
/// app, so there is nothing to inject; and there is no always-running privileged process
/// sitting on the machine between uses.
enum PrivilegedHelper {

    struct Entry: Identifiable {
        var id: String { key }
        var key: String
        var label: String
        var detail: String
        var bytes: Int64
    }

    enum Failure: Error {
        case scriptMissing
        case cancelled
        case failed(String)
    }

    /// Display key to the keyword the script accepts. Anything not here cannot be cleaned.
    static let categoryForKey: [String: String] = [
        "system-caches": "caches",
        "system-logs": "logs",
        "rotated-logs": "rotated",
        "document-versions": "versions",
        "snapshots": "snapshots"
    ]

    private static let labels: [String: (String, String)] = [
        "system-caches": ("System Caches", "Shared caches macOS and installed software rebuild on demand."),
        "system-logs":   ("System Logs", "Diagnostic reports and logs written by macOS itself."),
        "rotated-logs":  ("Archived Logs", "Old compressed log files. Current logs are left untouched."),
        "document-versions": ("Document Versions", "Old drafts macOS keeps so you can revert a file. Your documents themselves are untouched.")
    ]

    private static var scriptURL: URL? {
        Bundle.main.url(forResource: "sweep-privileged", withExtension: "sh")
    }

    // MARK: - Operations

    static func measure() async throws -> [Entry] {
        let output = try await run("measure")
        var entries: [Entry] = []
        var snapshots = 0

        // AppleScript's `do shell script` hands back carriage returns rather than newlines,
        // so splitting on "\n" alone would see the whole output as a single line.
        for line in output.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, let value = Int64(parts[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let key = String(parts[0])

            if key == "snapshots" {
                snapshots = Int(value)
                continue
            }
            guard let label = labels[key], value > 0 else { continue }
            entries.append(Entry(key: key, label: label.0, detail: label.1, bytes: value * 1024))
        }

        if snapshots > 0 {
            entries.append(Entry(
                key: "snapshots",
                label: "Local Time Machine Snapshots",
                detail: "\(snapshots) snapshot\(snapshots == 1 ? "" : "s"). macOS reclaims these itself when space runs low.",
                bytes: 0
            ))
        }
        return entries
    }

    /// Removes only the categories asked for. Passing the selection through means the script
    /// can never delete something the user was not shown and did not tick.
    struct AppTrace: Identifiable {
        var id: String { path }
        var path: String
        var bytes: Int64
    }

    /// System-level files belonging to these apps. Bundle identifiers only — the script
    /// builds the paths itself, so root is never handed anything path-shaped.
    static func appTraces(bundleIDs: [String]) async throws -> [AppTrace] {
        let ids = bundleIDs.filter(isPlausibleIdentifier)
        guard !ids.isEmpty else { return [] }

        let output = try await run("app-traces", arguments: ids)
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0]) else { return nil }
            return AppTrace(path: String(parts[1]), bytes: kb * 1024)
        }
    }

    static func cleanAppTraces(bundleIDs: [String]) async throws {
        let ids = bundleIDs.filter(isPlausibleIdentifier)
        guard !ids.isEmpty else { return }
        _ = try await run("app-clean", arguments: ids)
    }

    /// Mirrors the script's own check so a malformed identifier is dropped here rather than
    /// aborting the whole batch on the other side.
    static func isPlausibleIdentifier(_ id: String) -> Bool {
        !id.isEmpty
            && !id.hasPrefix(".")
            && !id.contains("..")
            && id.allSatisfy { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-" }
    }

    static func clean(keys: [String]) async throws {
        let categories = keys.compactMap { categoryForKey[$0] }
        guard !categories.isEmpty else { return }
        _ = try await run("clean", arguments: categories)
    }

    // MARK: - Running as root

    private static func run(_ operation: String, arguments: [String] = []) async throws -> String {
        try await Task.detached(priority: .userInitiated) {
            try runSync(operation, arguments: arguments)
        }.value
    }

    /// Synchronous on purpose: draining two pipes needs a blocking wait, which does not
    /// belong in an async context. The caller hops onto a detached task instead.
    private static func runSync(_ operation: String, arguments: [String]) throws -> String {
        guard let script = scriptURL else { throw Failure.scriptMissing }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // Every word is either our own bundle path or one of a fixed set of literals —
        // never anything the user typed — and each is single-quoted for the shell.
        let words = ([script.path, operation] + arguments)
            .map { "'\($0)'" }
            .joined(separator: " ")
        process.arguments = [
            "-e",
            "do shell script \"\(words)\" with administrator privileges"
        ]

        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err

        try process.run()

        // Both pipes must be drained at the same time. Reading stdout to EOF first would let
        // a large stderr burst fill its buffer and block the child while we wait on stdout —
        // a deadlock neither side can break.
        var data = Data()
        var errorData = Data()
        let group = DispatchGroup()

        DispatchQueue.global().async(group: group) {
            data = out.fileHandleForReading.readDataToEndOfFile()
        }
        DispatchQueue.global().async(group: group) {
            errorData = err.fileHandleForReading.readDataToEndOfFile()
        }
        group.wait()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let message = String(decoding: errorData, as: UTF8.self)
            // -128 is what osascript reports when the user dismisses the password box.
            if message.contains("-128") || message.localizedCaseInsensitiveContains("cancel") {
                throw Failure.cancelled
            }
            throw Failure.failed(message.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return String(decoding: data, as: UTF8.self)
    }
}
