import AppKit

/// Homebrew owns installation and rollback. Sweep never extracts a third-party executable.
enum AppUpdates {
    struct Report: Decodable {
        struct Cask: Decodable {
            let name: String
            let installed_versions: [String]
            let current_version: String
            let pinned: Bool
        }
        let casks: [Cask]
    }

    struct Offer: Identifiable, Equatable {
        let token: String
        let url: URL
        let bundleID: String
        let installed: String
        let target: String
        let snapshot: FileSnapshot
        var id: String { token }
        var name: String { url.deletingPathExtension().lastPathComponent }
    }

    enum Failure: LocalizedError {
        case unavailable, check, changed, running, upgrade, unverified
        var errorDescription: String? {
            switch self {
            case .unavailable: return "Homebrew isn’t installed. Use the App Store or the app’s own updater."
            case .check: return "Homebrew couldn’t check for updates. Check your connection and try again."
            case .changed: return "The app or available version changed. Check again."
            case .running: return "Quit the app and try again. Sweep won’t close it for you."
            case .upgrade: return "Homebrew couldn’t finish the update. Try the app’s own updater."
            case .unverified: return "The new version couldn’t be verified. Check the app before retrying."
            }
        }
    }

    static func validToken(_ token: String) -> Bool {
        token.range(of: "^[a-z0-9][a-z0-9+@._-]{0,120}$", options: .regularExpression) != nil
            && !token.contains("..") && !token.contains(where: { $0.isWhitespace })
    }

    static func numericVersion(_ version: String) -> Bool {
        !version.isEmpty && version.components(separatedBy: ".").allSatisfy {
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } && Int($0) != nil
        }
    }

    static func metadata(_ app: URL) -> (String, String)? {
        guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let id = info["CFBundleIdentifier"] as? String,
              let version = info["CFBundleShortVersionString"] as? String else { return nil }
        return (id, version)
    }

    private struct Receipt: Decodable {
        struct Source: Decodable { let tap: String }
        let source: Source
    }

    static func offers(_ report: Report, apps: [AppEntry], room: URL) -> [Offer] {
        var seen = Set<String>()
        return report.casks.compactMap { cask in
            guard !cask.pinned, validToken(cask.name), cask.installed_versions.count == 1,
                  let version = cask.installed_versions.first, !version.isEmpty, version != ".", version != "..",
                  !version.contains("/"), !version.contains("\0"),
                  let target = cask.current_version.components(separatedBy: ",").first,
                  numericVersion(target) else { return nil }
            let root = room.appending(path: cask.name)
            guard let data = try? Data(contentsOf: root.appending(path: ".metadata/INSTALL_RECEIPT.json")),
                  let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
                  receipt.source.tap == "homebrew/cask" else { return nil }
            let folder = root.appending(path: version)
            let links = FileUtils.children(of: folder).filter { $0.pathExtension == "app" }
            guard links.count == 1, let link = links.first, FileSnapshot.read(link)?.isSymlink == true else { return nil }
            let path = link.resolvingSymlinksInPath().path
            guard let app = apps.first(where: { $0.url.path == path }),
                  let snapshot = app.snapshot, snapshot == FileSnapshot.read(app.url),
                  let (id, installed) = metadata(app.url), id == app.bundleID, id != Bundle.main.bundleIdentifier,
                  numericVersion(installed), UpdateChecker.isNewer(target, than: installed),
                  seen.insert(cask.name).inserted else { return nil }
            return Offer(token: cask.name, url: app.url, bundleID: id, installed: installed, target: target, snapshot: snapshot)
        }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func check(_ apps: [AppEntry]) throws -> [Offer] {
        let executable = try brew()
        let data = try run(executable, ["outdated", "--cask", "--greedy-auto-updates", "--json=v2"], installing: false)
        guard let report = try? JSONDecoder().decode(Report.self, from: data) else { throw Failure.check }
        return offers(report, apps: apps, room: executable.deletingLastPathComponent().deletingLastPathComponent().appending(path: "Caskroom"))
    }

    static func install(_ offer: Offer, apps: [AppEntry]) throws {
        guard try check(apps).contains(offer) else { throw Failure.changed }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: offer.bundleID).isEmpty else { throw Failure.running }
        _ = try run(brew(), ["upgrade", "--cask", "--greedy-auto-updates", "--require-sha", "--no-quit",
                              "homebrew/cask/" + offer.token], installing: true)
        guard let (id, version) = metadata(offer.url), id == offer.bundleID,
              UpdateChecker.acceptsDownloadedVersion(version, advertised: offer.target, current: offer.installed)
        else { throw Failure.unverified }
    }

    private static func brew() throws -> URL {
        guard let path = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: {
            FileManager.default.isExecutableFile(atPath: $0)
        }) else { throw Failure.unavailable }
        return URL(fileURLWithPath: path)
    }

    private static func run(_ url: URL, _ args: [String], installing: Bool) throws -> Data {
        let process = Process()
        process.executableURL = url
        process.arguments = args
        process.environment = ["HOME": FileUtils.home.path, "PATH": url.deletingLastPathComponent().path + ":/usr/bin:/bin:/usr/sbin:/sbin",
                               "USER": NSUserName(), "LANG": "en_US.UTF-8", "HOMEBREW_NO_AUTO_UPDATE": "1",
                               "HOMEBREW_NO_INSTALL_CLEANUP": "1", "HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK": "1",
                               "HOMEBREW_NO_ANALYTICS": "1", "HOMEBREW_NO_ENV_HINTS": "1", "NONINTERACTIVE": "1"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        guard (try? process.run()) != nil else { throw Failure.unavailable }
        // A check can be abandoned. Never interrupt an installation halfway through a swap.
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        if !installing { DispatchQueue.global().asyncAfter(deadline: .now() + 45, execute: timeout) }
        defer { timeout.cancel() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw installing ? Failure.upgrade : Failure.check }
        return data
    }
}
