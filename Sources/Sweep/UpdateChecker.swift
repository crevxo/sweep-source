import SwiftUI
import AppKit
import Security

/// Checks GitHub Releases for a newer build, and swaps the app over if the user asks.
///
/// Sweep is unsigned and distributed as a zip, so there is no Sparkle and no notarisation to
/// lean on. That rules out anything silent: nothing is downloaded until the user presses
/// Update, and the running app is only replaced after it has quit. Every failure here is
/// swallowed — an update check must never delay or block opening the app.
@Observable
@MainActor
final class UpdateChecker {

    private static let repository = "crevxo/sweep"
    private static let latestReleaseURL = URL(
        string: "https://api.github.com/repos/\(repository)/releases/latest"
    )!

    struct Update: Equatable {
        var version: String          // "v1.2" as published
        var downloadURL: URL
    }

    enum Stage: Equatable {
        case idle, downloading, installing
        case failed(String)
    }

    /// Set only when a strictly newer release exists. Nil means nothing to say.
    var available: Update?
    var stage: Stage = .idle
    var dismissed = false

    /// The version this build reports, from Info.plist.
    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: - Checking

    /// Fired once per launch, in the background. Silent on every failure.
    func checkInBackground() {
        Task.detached(priority: .background) {
            guard let update = await Self.fetchLatest() else { return }
            await MainActor.run { self.available = update }
        }
    }

    private static func fetchLatest() async -> Update? {
        var request = URLRequest(url: latestReleaseURL)
        request.timeoutInterval = 10
        // GitHub asks for an explicit Accept header; no token, no identifying information.
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")

        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String
        else { return nil }

        guard isNewer(tag, than: currentVersion) else { return nil }

        // The first .zip asset is the build; anything else attached is ignored.
        guard let assets = json["assets"] as? [[String: Any]],
              let zip = assets.first(where: {
                  ($0["name"] as? String)?.lowercased().hasSuffix(".zip") == true
              }),
              let urlString = zip["browser_download_url"] as? String,
              let url = URL(string: urlString)
        else { return nil }

        return Update(version: tag, downloadURL: url)
    }

    /// Compares "v1.2" style tags numerically, so v1.10 correctly beats v1.9.
    static func isNewer(_ tag: String, than current: String) -> Bool {
        func parts(_ text: String) -> [Int] {
            text.drop(while: { !$0.isNumber })
                .split(separator: ".")
                .map { Int($0.prefix(while: \.isNumber)) ?? 0 }
        }
        let new = parts(tag), old = parts(current)
        for index in 0..<max(new.count, old.count) {
            let a = index < new.count ? new[index] : 0
            let b = index < old.count ? old[index] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: - Installing

    func install() {
        guard let update = available else { return }
        stage = .downloading

        Task {
            do {
                let unpacked = try await Self.downloadAndUnpack(update.downloadURL)
                stage = .installing
                try Self.handOverToSwapScript(newApp: unpacked)
                // The script waits for this process to exit before touching anything.
                NSApplication.shared.terminate(nil)
            } catch {
                stage = .failed((error as? Failure)?.message ?? "Update failed.")
            }
        }
    }

    struct Failure: Error {
        var message: String
    }

    private static func downloadAndUnpack(_ url: URL) async throws -> URL {
        let scratch = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "SweepUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        var request = URLRequest(url: url)
        request.timeoutInterval = 120
        guard let (temporary, response) = try? await URLSession.shared.download(for: request),
              let http = response as? HTTPURLResponse, http.statusCode == 200
        else { throw Failure(message: "Could not download the update.") }

        let archive = scratch.appending(path: "update.zip")
        try FileManager.default.moveItem(at: temporary, to: archive)

        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, scratch.path]
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        unzip.waitUntilExit()
        guard unzip.terminationStatus == 0 else {
            throw Failure(message: "The downloaded file was not a readable zip.")
        }

        guard let app = findApp(in: scratch) else {
            throw Failure(message: "No app was found inside the download.")
        }
        guard isWellFormed(app) else {
            throw Failure(message: "The downloaded app looks incomplete.")
        }
        guard isSignedLikeThisApp(app) else {
            throw Failure(message: "The download is not signed the way Sweep is, so it was not installed.")
        }
        return app
    }

    private static func findApp(in directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return nil }

        if let direct = entries.first(where: { $0.pathExtension == "app" }) { return direct }
        // ditto sometimes unpacks into a nested folder rather than the root.
        for entry in entries where entry.hasDirectoryPath {
            if let nested = try? FileManager.default.contentsOfDirectory(
                at: entry, includingPropertiesForKeys: nil
            ), let app = nested.first(where: { $0.pathExtension == "app" }) {
                return app
            }
        }
        return nil
    }

    /// A bundle is only worth swapping in if it has the parts that make it launchable and
    /// actually claims to be Sweep.
    /// The download must satisfy this running app's own designated requirement, which pins
    /// it to the same signing certificate. Quarantine is cleared during the swap, so without
    /// this anyone able to publish a release could install whatever they liked.
    private static func isSignedLikeThisApp(_ app: URL) -> Bool {
        var me: SecCode?
        var meStatic: SecStaticCode?
        var requirement: SecRequirement?
        var downloaded: SecStaticCode?
        guard SecCodeCopySelf([], &me) == errSecSuccess, let me,
              SecCodeCopyStaticCode(me, [], &meStatic) == errSecSuccess, let meStatic,
              SecCodeCopyDesignatedRequirement(meStatic, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &downloaded) == errSecSuccess, let downloaded
        else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(downloaded, flags, requirement) == errSecSuccess
    }

    private static func isWellFormed(_ app: URL) -> Bool {
        let fileManager = FileManager.default
        let infoPlist = app.appending(path: "Contents/Info.plist")
        guard fileManager.fileExists(atPath: infoPlist.path),
              let data = try? Data(contentsOf: infoPlist),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              plist["CFBundleIdentifier"] as? String == Bundle.main.bundleIdentifier,
              let executable = plist["CFBundleExecutable"] as? String
        else { return false }

        let binary = app.appending(path: "Contents/MacOS/\(executable)")
        return fileManager.isExecutableFile(atPath: binary.path)
    }

    /// The running binary cannot overwrite itself, so the swap is handed to a small script
    /// that waits for this process to exit first. The old bundle is kept as a backup until the
    /// replacement is in place and has launched successfully.
    private static func handOverToSwapScript(newApp: URL) throws {
        let target = Bundle.main.bundleURL
        let script = newApp.deletingLastPathComponent().appending(path: "swap.sh")
        let executable = Bundle.main.executableURL?.lastPathComponent ?? "Sweep"
        let processID = ProcessInfo.processInfo.processIdentifier
        let targetPath = shellQuote(target.path)
        let newAppPath = shellQuote(newApp.path)
        let scratchPath = shellQuote(newApp.deletingLastPathComponent().path)
        let executableName = shellQuote(executable)

        let body = """
        #!/bin/sh
        # Wait for Sweep to quit, then perform a recoverable swap.
        while kill -0 \(processID) 2>/dev/null; do sleep 0.3; done
        sleep 0.5

        target=\(targetPath)
        new_app=\(newAppPath)
        scratch=\(scratchPath)
        backup="${target}.previous.$$"
        executable_name=\(executableName)
        executable="$target/Contents/MacOS/$executable_name"
        had_old=0

        restore_old() {
            rm -rf "$target" 2>/dev/null || true
            if [ "$had_old" -eq 1 ] && [ -e "$backup" ]; then
                mv "$backup" "$target" 2>/dev/null || true
            fi
        }

        # Keep the old version until the replacement has passed every check below.
        if [ -e "$target" ]; then
            mv "$target" "$backup" || exit 1
            had_old=1
        fi

        if ! mv "$new_app" "$target"; then
            restore_old
            exit 1
        fi

        # Moving a directory is not enough: confirm the bundle and executable are present.
        if [ ! -f "$target/Contents/Info.plist" ] || [ ! -x "$executable" ]; then
            restore_old
            exit 1
        fi

        # Unsigned builds arrive quarantined; clearing it avoids a spurious warning.
        xattr -cr "$target" 2>/dev/null || true
        if ! open "$target"; then
            restore_old
            exit 1
        fi

        # Do not discard the backup until the replacement process is actually running.
        started=0
        attempt=0
        while [ "$attempt" -lt 40 ]; do
            if pgrep -f "$executable" >/dev/null 2>&1; then
                started=1
                break
            fi
            sleep 0.25
            attempt=$((attempt + 1))
        done

        if [ "$started" -ne 1 ]; then
            restore_old
            open "$target" 2>/dev/null || true
            exit 1
        fi

        if [ "$had_old" -eq 1 ]; then rm -rf "$backup"; fi
        rm -rf "$scratch"
        """

        try body.write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [script.path]
        try process.run()   // deliberately not waited on; it outlives this process
    }

    /// Quotes a path before putting it in the temporary shell script. This also handles a
    /// user's home or app path containing an apostrophe.
    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

/// A quiet strip at the top of the window. Never modal, never shown twice in a launch.
struct UpdateBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let updater = model.updater

        if let update = updater.available, !updater.dismissed {
            HStack(spacing: 12) {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))

                VStack(alignment: .leading, spacing: 2) {
                    Text("A new version (\(update.version)) is available.")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white)

                    switch updater.stage {
                    case .downloading:
                        Text("Downloading…")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                    case .installing:
                        Text("Installing. Sweep will reopen itself.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.65))
                    case .failed(let message):
                        Text(message)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.orange.opacity(0.9))
                    case .idle:
                        Text("You have \(UpdateChecker.currentVersion).")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                }

                Spacer(minLength: 8)

                if updater.stage == .idle {
                    Button { updater.install() } label: {
                        Text("Update")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Capsule().fill(.white.opacity(0.22)))
                    }
                    .buttonStyle(.plain)

                    Button { updater.dismissed = true } label: {
                        Text("Later")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .buttonStyle(.plain)
                } else if case .downloading = updater.stage {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(.black.opacity(0.35))
            .glassCard(12)
        }
    }
}
