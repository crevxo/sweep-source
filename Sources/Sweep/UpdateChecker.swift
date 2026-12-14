import SwiftUI
import AppKit
import Security

/// Checks GitHub Releases for a newer build, and swaps the app over if the user asks.
///
/// Downloads require an explicit request and a stable signing identity. The running app
/// is only replaced after it has quit. A failed check never delays opening the app.
@Observable
@MainActor
final class UpdateChecker {

    private nonisolated static let repository = "crevxo/sweep"
    private nonisolated static let latestReleaseURL = URL(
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
    var hasBanner: Bool { available != nil && !dismissed }
    @ObservationIgnored var canInstall: () -> Bool = { true }
    var isInstalling: Bool { stage == .downloading || stage == .installing }

    /// The version this build reports, from Info.plist.
    nonisolated static var currentVersion: String {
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

    private nonisolated static func fetchLatest() async -> Update? {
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
    nonisolated static func isNewer(_ tag: String, than current: String) -> Bool {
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

    nonisolated static func acceptsDownloadedVersion(_ actual: String, advertised: String, current: String) -> Bool {
        isNewer(actual, than: current) && !isNewer(actual, than: advertised) && !isNewer(advertised, than: actual)
    }

    func install() {
        guard let update = available, canInstall(), !isInstalling else { return }
        stage = .downloading
        Task {
            var package: UpdateInstaller.Package?
            do {
                package = try await Self.downloadAndUnpack(update)
                guard let package, canInstall() else { throw Failure(message: "Finish the active operation before updating.") }
                stage = .installing
                try Self.handOverToInstaller(package, version: update.version)
                NSApplication.shared.terminate(nil)
            } catch {
                if let package {
                    _ = await Task.detached(priority: .utility) {
                        try? SafeFileOperations.discardPrivateDirectory(package.scratch, identity: package.scratchIdentity)
                    }.value
                }
                stage = .failed((error as? Failure)?.message ?? error.localizedDescription)
            }
        }
    }

    struct Failure: Error {
        var message: String
    }

    private nonisolated static func downloadAndUnpack(_ update: Update) async throws -> UpdateInstaller.Package {
        let requirement = try UpdateInstaller.runningRequirement()
        let temporaryRoot = try SafeFileOperations.temporaryDirectory()
        let scratch = try DirectoryHandle(temporaryRoot).makePrivateDirectory()
        guard let identity = scratch.identity else { throw Failure(message: "Could not identify the update folder.") }
        var handedOff = false
        defer { if !handedOff { try? SafeFileOperations.discardPrivateDirectory(scratch.url, identity: identity) } }
        var request = URLRequest(url: update.downloadURL)
        request.timeoutInterval = 120
        let (temporary, response) = try await URLSession.shared.download(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            try? FileManager.default.removeItem(at: temporary)
            throw Failure(message: "Could not download the update.")
        }
        let archive = scratch.url.appending(path: "update.zip")
        try FileManager.default.moveItem(at: temporary, to: archive)
        // Limits come before unpacking: the signature can only be checked on an unpacked app.
        let downloaded = (try? archive.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? Int.max
        guard downloaded <= maximumDownload, let listing = zipListing(archive), archiveFits(listing) else {
            throw Failure(message: "The download is larger than any Sweep update should be, so it was not unpacked.")
        }
        let unpacked = try scratch.makePrivateDirectory()
        let unzip = Process()
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unzip.arguments = ["-x", "-k", archive.path, unpacked.url.path]
        unzip.standardOutput = FileHandle.nullDevice
        unzip.standardError = FileHandle.nullDevice
        try unzip.run()
        let unpackDeadline = Date().addingTimeInterval(60)
        while unzip.isRunning {
            if Date() > unpackDeadline { unzip.terminate(); unzip.waitUntilExit(); throw Failure(message: "The download took too long to unpack.") }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard unzip.terminationStatus == 0 else { throw Failure(message: "The downloaded file was not a readable zip.") }
        guard let app = findApp(in: unpacked.url) else { throw Failure(message: "No app was found inside the download.") }
        try UpdateInstaller.validate(app, requirement: requirement, version: update.version, current: currentVersion,
                                     identifier: Bundle.main.bundleIdentifier ?? "com.santiago.sweep")
        handedOff = true
        return UpdateInstaller.Package(app: app, scratch: scratch.url, scratchIdentity: identity)
    }

    private nonisolated static let maximumDownload = 200 * 1024 * 1024

    /// The last line of `unzip -l`: total bytes when unpacked, then the number of files.
    nonisolated static func archiveFits(_ listing: String) -> Bool {
        guard let last = listing.split(whereSeparator: \.isNewline).last else { return false }
        let fields = last.split(separator: " ")
        guard fields.count >= 2, let bytes = Int64(fields[0]), let files = Int(fields[1]) else { return false }
        return bytes <= 500 * 1024 * 1024 && files <= 20_000
    }

    private nonisolated static func zipListing(_ archive: URL) -> String? {
        let list = Process()
        list.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        list.arguments = ["-l", archive.path]
        let pipe = Pipe()
        list.standardOutput = pipe
        list.standardError = FileHandle.nullDevice
        guard (try? list.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        list.waitUntilExit()
        return list.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    private nonisolated static func findApp(in directory: URL) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil
        ) else { return nil }

        if let direct = entries.first(where: { $0.pathExtension == "app" && FileSnapshot.read($0)?.isDirectory == true && FileSnapshot.read($0)?.isSymlink == false }) { return direct }
        // ditto sometimes unpacks into a nested folder rather than the root.
        for entry in entries where FileSnapshot.read(entry)?.isDirectory == true && FileSnapshot.read(entry)?.isSymlink == false {
            if let nested = try? FileManager.default.contentsOfDirectory(
                at: entry, includingPropertiesForKeys: nil
            ), let app = nested.first(where: { $0.pathExtension == "app" && FileSnapshot.read($0)?.isDirectory == true && FileSnapshot.read($0)?.isSymlink == false }) {
                return app
            }
        }
        return nil
    }

    private static func handOverToInstaller(_ package: UpdateInstaller.Package, version: String) throws {
        guard let executable = Bundle.main.executableURL,
              let snapshot = FileSnapshot.read(Bundle.main.bundleURL) else { throw Failure(message: "Could not identify the installed app.") }
        let request = UpdateInstaller.Handoff(app: package.app, scratch: package.scratch,
            scratchIdentity: package.scratchIdentity, target: Bundle.main.bundleURL, targetSnapshot: snapshot,
            version: version, parentPID: ProcessInfo.processInfo.processIdentifier)
        let file = package.scratch.appending(path: "handoff.json")
        try JSONEncoder().encode(request).write(to: file, options: [.atomic])
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--finish-update", file.path]
        try process.run()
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
                            .glassPill()
                    }
                    .buttonStyle(.plain)
                    .disabled(!updater.canInstall())

                    Button { updater.dismissed = true } label: {
                        Text("Later")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(.horizontal, 16).padding(.vertical, 7)
                            .glassPill()
                    }
                    .buttonStyle(.plain)
                } else if case .failed = updater.stage {
                    Button("Download manually") {
                        NSWorkspace.shared.open(URL(string: "https://github.com/crevxo/sweep/releases/latest")!)
                    }.buttonStyle(GlassButton())
                } else if case .downloading = updater.stage {
                    ProgressView().controlSize(.small)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .glassCard(12, tint: .black.opacity(0.35))
        }
    }
}
