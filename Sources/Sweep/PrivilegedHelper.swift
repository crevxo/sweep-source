import Foundation
import CryptoKit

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
    static func appTraces(bundleIDs: [String], keepingSettings: Bool = false) async throws -> [AppTrace] {
        let ids = bundleIDs.filter(isPlausibleIdentifier)
        guard !ids.isEmpty else { return [] }

        let output = try await run(keepingSettings ? "app-traces-keep-settings" : "app-traces", arguments: ids)
        return output.split(whereSeparator: \.isNewline).compactMap { line in
            let parts = line.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, parts[1].hasPrefix("/") else { return nil }
            // An unreadable directory can be identified even when du cannot size it.
            let kb = Int64(parts[0]) ?? 0
            guard kb >= 0, kb <= Int64.max / 1024 else { return nil }
            return AppTrace(path: String(parts[1]), bytes: kb * 1024)
        }
    }

    static func cleanAppTraces(bundleIDs: [String], keepingSettings: Bool = false) async throws -> [CleanupEntry] {
        let inventory = await ScanWork.run { AppScanner.installedApps() }
        guard inventory.complete else { throw Failure.failed("Could not verify all remaining app owners. System files were kept.") }
        let ids = AppScanner.unclaimedIdentifiers(bundleIDs.filter(isPlausibleIdentifier), inventory: inventory)
        guard !ids.isEmpty else { return [] }
        return parseRemovalLog(try await run(keepingSettings ? "app-clean-keep-settings" : "app-clean", arguments: ids))
    }

    /// Mirrors the script's own check so a malformed identifier is dropped here rather than
    /// aborting the whole batch on the other side.
    static func isPlausibleIdentifier(_ id: String) -> Bool {
        !id.isEmpty
            && !id.hasPrefix(".")
            && !id.contains("..")
            && id.utf8.allSatisfy { (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 46 || $0 == 95 || $0 == 45 }
    }

    static func clean(keys: [String]) async throws -> [CleanupEntry] {
        let categories = keys.compactMap { categoryForKey[$0] }
        guard !categories.isEmpty else { return [] }
        return parseRemovalLog(try await run("clean", arguments: categories))
    }

    static func parseRemovalLog(_ output: String) -> [CleanupEntry] {
        var entries: [CleanupEntry] = output.split(whereSeparator: \.isNewline).compactMap { line in
            let pair = line.split(separator: "=", maxSplits: 1)
            guard pair.count == 2, ["removed", "failed", "skipped"].contains(String(pair[0])) else { return nil }
            let fields = pair[1].split(separator: "|", maxSplits: 2)
            guard fields.count >= 2, let kb = Int64(fields[0]), kb >= 0, kb <= Int64.max / 1024,
                  let data = Data(base64Encoded: String(fields[1])),
                  let path = String(data: data, encoding: .utf8), path.hasPrefix("/") else { return nil }
            let removed = pair[0] == "removed"
            let skipped = pair[0] == "skipped"
            let recovery = fields.count == 3 ? Data(base64Encoded: String(fields[2])).flatMap { String(data: $0, encoding: .utf8) } : nil
            return CleanupEntry(originalPath: path, bytes: removed ? kb * 1024 : 0,
                status: removed ? .erased : skipped ? .skipped : .failed,
                message: removed ? nil : skipped ? "On your protected list; kept." : recovery.map { "Removal stopped. Remaining files are preserved at " + $0 }
                    ?? "The system helper could not remove this item. Later items may not have been attempted.")
        }
        if let status = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("sweep-status=") }),
           status != "sweep-status=0", !entries.contains(where: { $0.status == .failed }) {
            entries.append(CleanupEntry(originalPath: "/Library", status: .failed,
                message: "The system operation stopped before completing. Only confirmed removals are counted."))
        }
        return entries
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
        guard let script = scriptURL, let source = try? Data(contentsOf: script) else { throw Failure.scriptMissing }
        // The bundle is writable by any program running as the user, so the script is checked
        // against the fingerprint compiled into the app, and the checked bytes themselves are
        // what root runs. Running the file by path would leave a gap to swap it after the check.
        let digest = SHA256.hash(data: source).map { String(format: "%02x", $0) }.joined()
        guard digest == privilegedScriptSHA256 else {
            throw Failure.failed("Sweep's system helper does not match this build, so it was not run. Reinstall Sweep.")
        }
        let scriptText = String(decoding: source, as: UTF8.self)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The verified script, fixed literals, validated identifiers and encoded exclusions
        // are each single-quoted for the shell.
        SafetyList.reloadProtectedPaths()
        let exclusions = SafetyList.userProtectedPaths.map { "--exclude=" + Data($0.utf8).base64EncodedString() }
        let words = (["/bin/bash", "-c", scriptText, "sweep-privileged", operation] + arguments + exclusions)
            .map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            .joined(separator: " ")
        // Keep partial removal logs even if the script exits with an error.
        let command = words + "; sweep_status=$?; printf '\\nsweep-status=%s\\n' \"$sweep_status\""
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        if operation == "app-traces" || operation == "app-traces-keep-settings" {
            // Looking for app leftovers is read-only. Request admin access only for removal.
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = ["-c", scriptText, "sweep-privileged", operation] + arguments
        } else {
            process.arguments = ["-e", "do shell script \"\(escaped)\" with administrator privileges"]
        }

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
        let output = String(decoding: data, as: UTF8.self)
        if let statusLine = output.split(whereSeparator: \.isNewline).last(where: { $0.hasPrefix("sweep-status=") }),
           statusLine != "sweep-status=0", operation != "clean", !operation.hasPrefix("app-clean") {
            throw Failure.failed("The system operation did not complete.")
        }
        return output
    }
}
