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

    static func clean() async throws {
        _ = try await run("clean")
    }

    // MARK: - Running as root

    private static func run(_ operation: String) async throws -> String {
        guard let script = scriptURL else { throw Failure.scriptMissing }

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            // The path is inside our own bundle and contains no quotes, and `operation`
            // is one of a fixed set of literals — never anything the user typed.
            process.arguments = [
                "-e",
                "do shell script \"'\(script.path)' \(operation)\" with administrator privileges"
            ]

            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err

            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            let errorData = err.fileHandleForReading.readDataToEndOfFile()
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
        }.value
    }
}
