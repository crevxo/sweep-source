import Foundation

/// Finds support files whose app is gone, and installers for apps you already have.
///
/// This is heuristic by nature, so it errs heavily toward silence: only reverse-DNS named
/// folders are considered, anything touched recently is skipped, Apple's own identifiers are
/// ignored, and nothing is ever pre-selected.
enum OrphanScanner {
    private static var h: URL { FileUtils.home }

    /// How long something must sit untouched before it counts as abandoned.
    private static let staleDays = 30.0

    /// Places apps leave things behind, and whether the entry is a folder or a file.
    private static let leftoverLocations: [(path: String, suffix: String)] = [
        ("Library/Application Support", ""),
        ("Library/Caches", ""),
        ("Library/Containers", ""),
        ("Library/Group Containers", ""),
        ("Library/HTTPStorages", ""),
        ("Library/WebKit", ""),
        ("Library/Logs", ""),
        ("Library/Preferences", ".plist"),
        ("Library/Saved Application State", ".savedState"),
        ("Library/LaunchAgents", ".plist")
    ]

    /// Data folders that command-line tools and apps leave in the home directory.
    ///
    /// Only folders that are *data* for a separately-installed tool are listed. Folders that
    /// are themselves the installation — .nvm, .bun, .cargo, .pyenv, conda — are deliberately
    /// absent, because removing those uninstalls the tool rather than freeing junk.
    private static let toolDataFolders: [(folder: String, tool: String, commands: [String], apps: [String])] = [
        (".ollama",     "Ollama",        ["ollama"],   ["Ollama"]),
        (".lunarclient","Lunar Client",  [],           ["Lunar Client"]),
        (".docker",     "Docker",        ["docker"],   ["Docker", "OrbStack"]),
        (".android",    "Android SDK",   ["adb"],      ["Android Studio"]),
        (".gradle",     "Gradle",        ["gradle"],   ["Android Studio", "IntelliJ IDEA"]),
        (".m2",         "Maven",         ["mvn"],      ["IntelliJ IDEA"]),
        (".cocoapods",  "CocoaPods",     ["pod"],      []),
        (".minikube",   "minikube",      ["minikube"], []),
        (".vagrant.d",  "Vagrant",       ["vagrant"],  []),
        (".rbenv",      "rbenv",         ["rbenv"],    []),
        (".sdkman",     "SDKMAN",        ["sdk"],      [])
    ]

    /// Where command-line tools actually live on a Mac.
    private static let binaryPaths = [
        "/usr/local/bin", "/opt/homebrew/bin", "/usr/bin", "/opt/local/bin"
    ]

    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await ScanWork.run { run(progress: progress) }
    }

    private static func run(progress: @escaping ProgressReport) -> [ScanGroup] {
        progress("Reading installed apps", 0.1)
        let appPaths = installedAppPaths()
        if ScanWork.isCancelled { return [] }
        let installed = installedBundleIdentifiers(in: appPaths)
        let appNames = Set(appPaths.map { normalise($0.deletingPathExtension().lastPathComponent) })

        progress("Looking for orphaned files", 0.4)
        var orphans = findOrphans(installed: installed)

        progress("Checking known app leftovers", 0.6)
        let caskOrphans = findCaskOrphans(installedAppNames: Set(appPaths.map { $0.lastPathComponent }))

        progress("Checking tool data", 0.7)
        let abandoned = findAbandonedToolData(installedApps: appNames)

        progress("Checking installers", 0.85)
        let installers = findRedundantInstallers(appNames: appNames)

        orphans.sort { $0.size > $1.size }

        var groups: [ScanGroup] = []
        if !orphans.isEmpty {
            groups.append(ScanGroup(
                name: "Leftovers From Removed Apps",
                icon: "shippingbox.and.arrow.backward.fill",
                note: "Files whose app is gone, untouched for a month.",
                items: Array(orphans.prefix(200))
            ))
        }
        if !caskOrphans.isEmpty {
            groups.append(ScanGroup(
                name: "Leftovers From Known Apps",
                icon: "checkmark.seal.fill",
                note: "Homebrew lists these files under apps you no longer have.",
                items: caskOrphans
            ))
        }
        if !abandoned.isEmpty {
            groups.append(ScanGroup(
                name: "Data From Uninstalled Tools",
                icon: "terminal.fill",
                note: "Caches and models for tools no longer on your Mac.",
                items: abandoned
            ))
        }
        if !installers.isEmpty {
            groups.append(ScanGroup(
                name: "Installers You Already Used",
                icon: "arrow.down.app.fill",
                note: "Packages for apps you already have installed.",
                items: installers
            ))
        }
        return groups
    }

    // MARK: - What is installed

    /// Every app bundle Spotlight knows about, including apps outside /Applications. Otherwise,
    /// anything installed by Homebrew or living in a subfolder looks abandoned.
    private static func installedAppPaths() -> [URL] {
        var found = FileUtils.spotlight(["kMDItemContentType == 'com.apple.application-bundle'"], deadline: Date().addingTimeInterval(8))
        // Spotlight can come back empty without an error (indexing off, rebuilding, or
        // filtered), and then every app would look uninstalled. The usual folders are listed
        // directly as well, so the answer never rests on Spotlight alone.
        let roots = ["/Applications", "/Applications/Utilities", "/System/Applications",
                     FileUtils.home.appending(path: "Applications").path]
        for root in roots {
            found += FileUtils.children(of: URL(fileURLWithPath: root)).filter { $0.pathExtension == "app" }
        }
        return Array(Set(found.map(\.standardizedFileURL)))
    }

    private static func installedBundleIdentifiers(in appPaths: [URL]) -> Set<String> {
        var ids = Set<String>()
        for app in appPaths {
            guard let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let id = plist["CFBundleIdentifier"] as? String else { continue }
            ids.insert(id.lowercased())
        }
        return ids
    }

    // MARK: - Orphans

    private static func findOrphans(installed: Set<String>) -> [ScanItem] {
        let cutoff = Date().addingTimeInterval(-staleDays * 86_400)
        var found: [ScanItem] = []

        for location in leftoverLocations {
            if ScanWork.isCancelled { return [] }
            let dir = h.appending(path: location.path)
            guard FileUtils.exists(dir) else { continue }

            for child in SafetyList.filtered(FileUtils.children(of: dir)) {
                var name = child.lastPathComponent
                if !location.suffix.isEmpty, name.hasSuffix(location.suffix) {
                    name = String(name.dropLast(location.suffix.count))
                }

                guard looksLikeBundleIdentifier(name), !isSystemIdentifier(name) else { continue }
                guard !isClaimedByInstalledApp(name, installed: installed) else { continue }
                guard !isWorkingJob(child, in: location.path) else { continue }
                guard let modified = FileUtils.lastModified(child), modified < cutoff else { continue }

                let size = FileUtils.size(of: child, deadline: Date().addingTimeInterval(3))
                guard size > 0 else { continue }

                found.append(ScanItem(
                    name: displayName(for: name),
                    url: child,
                    size: size,
                    detail: "\(location.path.replacingOccurrences(of: "Library/", with: ""))  ·  \(name)",
                    selected: false
                ))
            }
        }
        return found
    }

    /// A background job that can still run is not a leftover, even with no app behind it:
    /// scheduled scripts have no app, and an old file just means the schedule hasn't changed.
    /// Removing one on purpose stays possible under Background Items.
    static func isWorkingJob(_ url: URL, in folder: String) -> Bool {
        folder == "Library/LaunchAgents" && !PerformanceScanner.targetIsMissing(url)
    }

    /// Browser automation names some apps by channel instead of path; Playwright's
    /// `channel="chrome"` is how the PowerSchool digest broke when Chrome was uninstalled.
    private static let automationChannels: [String: String] = [
        "com.google.Chrome": "chrome", "com.google.Chrome.beta": "chrome-beta", "com.microsoft.edgemac": "msedge",
    ]

    /// One launchd job or crontab line: what it runs, and the text of that command plus any
    /// script it names.
    struct ScheduledJob {
        var label: String
        var plist: URL?
        var paths: [String]
        var text: String
    }

    /// Every background job on this Mac, read once however many apps are checked against it.
    static func scheduledJobs(
        folders: [URL] = [FileUtils.home.appending(path: "Library/LaunchAgents"),
                          URL(fileURLWithPath: "/Library/LaunchAgents"), URL(fileURLWithPath: "/Library/LaunchDaemons")],
        crontab: String? = userCrontab()
    ) -> [ScheduledJob] {
        var jobs: [ScheduledJob] = folders.flatMap { FileUtils.children(of: $0) }
            .filter { $0.pathExtension == "plist" }.compactMap { plist in
                guard let data = try? Data(contentsOf: plist),
                      let parsed = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
                else { return nil }
                let arguments = [parsed["Program"] as? String].compactMap { $0 } + (parsed["ProgramArguments"] as? [String] ?? [])
                return job(label: parsed["Label"] as? String ?? plist.deletingPathExtension().lastPathComponent,
                           plist: plist, arguments: arguments, directory: parsed["WorkingDirectory"] as? String)
            }
        for line in (crontab ?? "").split(separator: "\n").map({ $0.trimmingCharacters(in: .whitespaces) })
        where !line.isEmpty && !line.hasPrefix("#") {
            jobs.append(job(label: "cron: " + line.prefix(40), plist: nil, arguments: [line], directory: nil))
        }
        return jobs
    }

    private static func job(label: String, plist: URL?, arguments: [String], directory: String?) -> ScheduledJob {
        // An argument can be a whole shell command, so its words are candidates too. Relative
        // names are tried against the job's working directory and anything it `cd`s into.
        // Quotes keep a path with spaces in one piece, the way the shell would.
        var words: [String] = [], current = "", quote: Character?
        for character in arguments.joined(separator: "\n") {
            if let open = quote {
                if character == open { quote = nil } else { current.append(character) }
            } else if character == "\"" || character == "'" {
                quote = character
            } else if character.isWhitespace || ";&|()".contains(character) {
                if !current.isEmpty { words.append(current); current = "" }
            } else {
                current.append(character)
            }
        }
        if !current.isEmpty { words.append(current) }
        var folders = [directory].compactMap { $0 }
        for (index, word) in words.enumerated() where word == "cd" && index + 1 < words.count { folders.append(words[index + 1]) }
        let home = FileUtils.home.path(percentEncoded: false)
        func absolute(_ path: String) -> String {
            path == "~" || path.hasPrefix("~/") ? home + path.dropFirst() : path
        }
        var paths: [String] = [], seen = Set<String>()
        for candidate in arguments + words {
            let path = absolute(candidate)
            for full in path.hasPrefix("/") ? [path] : folders.map({ absolute($0) + "/" + path }) where seen.insert(full).inserted {
                paths.append(full)
            }
        }
        var text = arguments.joined(separator: " ")
        // shortcut: reads the scripts a job names directly, not what those scripts import; follow imports if a miss shows up.
        for path in paths.prefix(40) {
            let url = URL(fileURLWithPath: path)
            guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) < 2_000_000,
                  let script = try? String(contentsOf: url, encoding: .utf8) else { continue }
            text += "\n" + script
        }
        return ScheduledJob(label: label, plist: plist, paths: paths, text: text)
    }

    static func userCrontab() -> String? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/crontab")
        process.arguments = ["-l"]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// Labels of the jobs that mention the app, by path, by name or by automation channel, and
    /// so may stop working once it is gone. `own` is what the uninstall removes with the app:
    /// a job that is one of those files, or runs from them, is the app's own and not listed.
    static func jobsDepending(on app: URL, bundleID: String?, name: String? = nil, own: [URL] = [],
                              jobs: [ScheduledJob]) -> [String] {
        func plain(_ url: URL) -> String {
            // Directory URLs end in "/", which a script naming just the bundle would not have.
            let path = url.standardizedFileURL.path(percentEncoded: false)
            return path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        let appPath = plain(app), leftovers = own.map(plain)
        func inside(_ path: String, _ folders: [String]) -> Bool {
            folders.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        var needles = [appPath]
        if let executable = Bundle(url: app)?.executableURL?.lastPathComponent {
            needles += ["/\(executable)\"", "/\(executable)'"]   // a quoted path ending in the executable
        }
        if let name, !name.isEmpty {
            // `open -a Name` and AppleScript's `application "Name"`, in shell and in argument-list form.
            needles += ["-a \"\(name)\"", "-a '\(name)'", "'-a', '\(name)'", "\"-a\", \"\(name)\"",
                        "application \"\(name)\"", "application \\\"\(name)\\\""]
        }
        if let channel = automationChannels[bundleID ?? ""] {
            needles += ["=", ": ", ":"].flatMap { ["channel\($0)\"\(channel)\"", "channel\($0)'\(channel)'"] }
        }
        return jobs.filter { job in
            // The app's own: the job file goes with it, it is named after the app, it runs the app itself, or it runs from the app's files.
            if let plist = job.plist, inside(plain(plist), leftovers) { return false }
            if let bundleID, !bundleID.isEmpty, job.label.lowercased().hasPrefix(bundleID.lowercased()) { return false }
            if let program = job.paths.first, inside(program, [appPath]) { return false }
            if job.paths.contains(where: { inside($0, leftovers) }) { return false }
            return needles.contains { job.text.contains($0) }
        }.map(\.label).sorted()
    }

    /// Only reverse-DNS names are considered. A folder called "Steam" could belong to anything;
    /// "com.valvesoftware.steam" is unambiguous.
    private static func looksLikeBundleIdentifier(_ name: String) -> Bool {
        let parts = name.split(separator: ".")
        guard parts.count >= 3 else { return false }
        let prefixes: Set<Substring> = ["com", "org", "net", "io", "co", "de", "app", "dev", "group"]
        return prefixes.contains(parts[0].lowercased()[...])
    }

    private static func isSystemIdentifier(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return lowered.hasPrefix("com.apple.")
            || lowered.hasPrefix("group.com.apple.")
            || lowered.hasPrefix("systemgroup.")
    }

    /// Helpers and extensions carry their parent's identifier as a prefix, so a match either
    /// way round means the owning app is still installed.
    private static func isClaimedByInstalledApp(_ name: String, installed: Set<String>) -> Bool {
        var candidate = name.lowercased()
        for prefix in ["group.", "groups."] where candidate.hasPrefix(prefix) {
            candidate = String(candidate.dropFirst(prefix.count))
        }
        // Team-ID prefixed group containers look like "ABCDE12345.group.com.foo".
        if let range = candidate.range(of: ".group."), range.lowerBound != candidate.startIndex {
            candidate = String(candidate[range.upperBound...])
        }

        for id in installed {
            if candidate == id { return true }
            // Helpers append a separator, and it is not always a dot:
            // "com.spotify.client-launcher" belongs to installed "com.spotify.client".
            if startsWithComponent(candidate, prefix: id) { return true }
            if startsWithComponent(id, prefix: candidate) { return true }
        }
        return false
    }

    /// True when `text` begins with `prefix` followed by a separator rather than more letters,
    /// so "com.foo.bar" matches "com.foo.bar-helper" but not "com.foo.barn".
    private static func startsWithComponent(_ text: String, prefix: String) -> Bool {
        guard text.hasPrefix(prefix), text.count > prefix.count else { return false }
        let next = text[text.index(text.startIndex, offsetBy: prefix.count)]
        return !next.isLetter && !next.isNumber
    }

    /// The last component names the app — "com.microsoft.Powerpoint" is PowerPoint, not
    /// "Microsoft". Falls back to the vendor when the tail is a meaningless suffix.
    private static func displayName(for identifier: String) -> String {
        let parts = identifier.split(separator: ".").map(String.init)
        guard parts.count >= 2 else { return identifier }

        let uninformative: Set<String> = ["app", "mac", "macos", "osx", "desktop", "client", "helper"]
        for component in parts.reversed() {
            guard component.count > 2, !uninformative.contains(component.lowercased()) else { continue }
            return component.prefix(1).uppercased() + component.dropFirst()
        }
        return parts[1].prefix(1).uppercased() + parts[1].dropFirst()
    }

    // MARK: - Curated leftovers

    /// Walks the curated catalogue rather than the filesystem: for every app Homebrew knows
    /// about that is NOT installed here, check whether its known leftovers are still present.
    /// Far more confident than name-matching, because the paths are hand-verified.
    /// The catalogue holds thousands of apps, and checking each one touches the filesystem.
    /// Like the junk rules, the whole pass gets a budget rather than running unbounded.
    private static let caskBudget: TimeInterval = 12

    private static func findCaskOrphans(installedAppNames: Set<String>) -> [ScanItem] {
        guard CaskCatalog.isLoaded else { return [] }
        let cutoff = Date().addingTimeInterval(-staleDays * 86_400)
        let deadline = Date().addingTimeInterval(caskBudget)
        var found: [ScanItem] = []
        var seen = Set<String>()
        var checked = 0

        let installedNames = Set(installedAppNames.map { $0.lowercased() })
        let claimed = CaskCatalog.allAppNames.filter { installedNames.contains($0.lowercased()) }
            .flatMap { CaskCatalog.leftovers(forAppNamed: $0) }
        let claimedIndex = PathIndex(claimed)
        for appName in CaskCatalog.allAppNames where !installedNames.contains(appName.lowercased()) {
            if ScanWork.isCancelled { return [] }
            checked += 1
            if checked % 64 == 0 && Date() > deadline { break }
            let leftovers = CaskCatalog.orphanCandidates(forAppNamed: appName).filter { candidate in
                !claimedIndex.overlaps(candidate)
            }
            guard !leftovers.isEmpty else { continue }

            var total: Int64 = 0
            var newest: Date?
            var paths: [URL] = []

            for url in leftovers where !SafetyList.isProtected(url) && seen.insert(url.path).inserted {
                let size = FileUtils.size(of: url, deadline: min(deadline, Date().addingTimeInterval(2)))
                guard size > 0 else { continue }
                total += size
                paths.append(url)
                if let modified = FileUtils.lastModified(url) {
                    newest = max(newest ?? modified, modified)
                }
            }

            guard total > 0, let newest, newest < cutoff, let first = paths.first else { continue }

            let display = appName.replacingOccurrences(of: ".app", with: "")
            found.append(ScanItem(
                name: display,
                url: first,
                size: total,
                detail: "\(display) is not installed  ·  \(paths.count) leftover path\(paths.count == 1 ? "" : "s")",
                selected: false,
                extraURLs: Array(paths.dropFirst())
            ))
        }
        return found.sorted { $0.size > $1.size }
    }

    // MARK: - Abandoned tool data

    /// A dotfolder whose tool is gone is pure dead weight — and often the largest single
    /// thing in a home directory, since model and SDK downloads live here.
    private nonisolated(unsafe) static var installedApps: Set<String> = []

    private static func findAbandonedToolData(installedApps apps: Set<String>) -> [ScanItem] {
        installedApps = apps
        let cutoff = Date().addingTimeInterval(-staleDays * 86_400)
        var found: [ScanItem] = []

        for entry in toolDataFolders {
            if ScanWork.isCancelled { return [] }
            let dir = h.appending(path: entry.folder)
            guard FileUtils.exists(dir), !SafetyList.isProtected(dir) else { continue }
            guard !isToolInstalled(entry) else { continue }
            guard let modified = FileUtils.lastModified(dir), modified < cutoff else { continue }

            let size = FileUtils.size(of: dir, deadline: Date().addingTimeInterval(6))
            guard size > 0 else { continue }

            found.append(ScanItem(
                name: entry.tool,
                url: dir,
                size: size,
                detail: "\(entry.tool) is not installed  ·  ~/\(entry.folder)  ·  \(ageText(modified))",
                selected: false
            ))
        }
        return found.sorted { $0.size > $1.size }
    }

    private static func isToolInstalled(_ entry: (folder: String, tool: String, commands: [String], apps: [String])) -> Bool {
        for command in entry.commands {
            for directory in binaryPaths
            where FileUtils.exists(URL(fileURLWithPath: directory).appending(path: command)) {
                return true
            }
        }
        for app in entry.apps where installedApps.contains(normalise(app)) {
            return true
        }
        return false
    }

    private static func ageText(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        if days > 365 { return "untouched for over a year" }
        return "untouched for \(days) days"
    }

    // MARK: - Installers

    /// A .dmg or .pkg whose app is already installed has done its job.
    private static func findRedundantInstallers(appNames: Set<String>) -> [ScanItem] {
        var found: [ScanItem] = []
        for file in FileUtils.installerFiles() {
            let stem = installerStem(file.deletingPathExtension().lastPathComponent)
            guard stem.count >= 4, let match = appNames.first(where: { $0 == stem }) else { continue }

            let size = FileUtils.size(of: file)
            guard size > 0 else { continue }

            found.append(ScanItem(
                name: file.lastPathComponent,
                url: file,
                size: size,
                detail: "\(displayAppName(match)) is already installed",
                selected: false
            ))
        }
        return found.sorted { $0.size > $1.size }
    }

    /// Words installer names add around the app's own name.
    private static let installerNoise: Set<String> = [
        "install", "installer", "setup", "mac", "macos", "osx", "darwin", "universal",
        "arm", "arm64", "aarch64", "x64", "x86", "intel", "apple", "silicon", "latest", "release"
    ]

    /// "Install_ChatGPT_Atlas.dmg" -> "chatgptatlas", "Discord 0.0.309.dmg" -> "discord".
    /// Whole words are compared, so ChatGPT Atlas's installer is not mistaken for ChatGPT's.
    static func installerStem(_ name: String) -> String {
        name.lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .filter { word in !installerNoise.contains(String(word)) && !word.contains(where: \.isNumber) }
            .joined()
    }

    /// Strips version numbers, spaces and punctuation so "Discord 0.0.309.dmg" matches "Discord".
    private static func normalise(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter }
    }

    private static func displayAppName(_ normalised: String) -> String {
        normalised.prefix(1).uppercased() + normalised.dropFirst()
    }
}
