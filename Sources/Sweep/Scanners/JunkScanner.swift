import AppKit
import Foundation

/// Where a group's items come from.
enum JunkSource {
    /// Every immediate child of the folder becomes its own item.
    case childrenOf(URL)
    /// The folder (or file) itself is a single item.
    case single(URL)
    /// Files under the folder older than `days` and bigger than `minSize`.
    case olderThan(URL, days: Int, minSize: Int64)
    /// Interrupted browser downloads, which are dead weight the moment they stop.
    case partialDownloads(URL)
    /// Disk images and packages anywhere in your files, not just the top of Downloads.
    case installers
    case oldProjects
}

struct JunkRule {
    var isAppCache = false
    var name: String
    var icon: String
    var note: String?
    var sources: [JunkSource]
    /// Whether the items start out ticked. Anything the user might actually want back starts off.
    var onByDefault: Bool
    var permanentDelete: Bool = false
}

enum JunkScanner {
    private static var h: URL { FileUtils.home }

    /// How long any one rule gets before the scan moves on without it.
    static let perRuleBudget: TimeInterval = 8

    /// Chromium browsers keep several cache folders per profile, and profiles are named
    /// "Default", "Profile 1" and so on — so the profile folders have to be discovered.
    static var browserCacheSources: [URL] {
        let chromiumRoots = [
            "Library/Application Support/Google/Chrome",
            "Library/Application Support/Microsoft Edge",
            "Library/Application Support/BraveSoftware/Brave-Browser",
            "Library/Application Support/Arc/User Data",
            "Library/Application Support/Chromium"
        ]
        let cacheFolders = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache",
                            "DawnWebGPUCache", "Service Worker/CacheStorage"]

        var found: [URL] = []
        for root in chromiumRoots {
            let base = FileUtils.home.appending(path: root)
            guard FileUtils.exists(base) else { continue }
            let profiles = FileUtils.children(of: base, includeHidden: false).filter { url in
                let name = url.lastPathComponent
                return name == "Default" || name.hasPrefix("Profile ") || name == "Guest Profile"
            }
            for profile in profiles {
                found += cacheFolders.map { profile.appending(path: $0) }
            }
        }

        // Firefox keeps its cache outside Application Support entirely.
        let firefox = FileUtils.home.appending(path: "Library/Caches/Firefox/Profiles")
        if FileUtils.exists(firefox) {
            found += FileUtils.children(of: firefox, includeHidden: false)
        }
        return found.filter { FileUtils.exists($0) }
    }

    /// Quick Look's cache lives in the per-user temporary directory, not under ~/Library.
    static var quickLookSources: [URL] {
        guard let cacheDir = ProcessInfo.processInfo.environment["TMPDIR"]
                .map({ URL(fileURLWithPath: $0).deletingLastPathComponent() }) else { return [] }
        let candidate = cacheDir.appending(path: "C/com.apple.QuickLook.thumbnailcache")
        return FileUtils.exists(candidate) ? [candidate] : []
    }

    /// Interrupted-download suffixes. Broken Downloads claims these, so Old Downloads must not,
    /// or the same file gets counted twice and the second delete silently fails.
    static let partialDownloadExtensions: Set<String> = [
        "crdownload", "part", "download", "opdownload", "partial"
    ]

    static func isGeneralCache(_ url: URL) -> Bool {
        !["com.apple.podcasts", "com.apple.tv"].contains(url.lastPathComponent.lowercased())
    }

    static var rules: [JunkRule] {
        [
            JunkRule(
                isAppCache: true,
                name: "User Cache Files",
                icon: "arrow.triangle.2.circlepath",
                note: "Apps rebuild these automatically.",
                sources: [.childrenOf(h.appending(path: "Library/Caches"))],
                onByDefault: true
            ),
            JunkRule(
                name: "Application Logs",
                icon: "doc.text.fill",
                note: "Diagnostic text. Nothing here affects how an app runs.",
                sources: [
                    .childrenOf(h.appending(path: "Library/Logs")),
                    .childrenOf(h.appending(path: "Library/Application Support/CrashReporter"))
                ],
                onByDefault: true
            ),
            JunkRule(
                name: "Xcode Junk",
                icon: "hammer.fill",
                note: "Build products. Xcode regenerates them on the next build.",
                sources: [
                    .childrenOf(h.appending(path: "Library/Developer/Xcode/DerivedData")),
                    .childrenOf(h.appending(path: "Library/Developer/Xcode/iOS DeviceSupport")),
                    .childrenOf(h.appending(path: "Library/Developer/Xcode/watchOS DeviceSupport")),
                    .childrenOf(h.appending(path: "Library/Developer/CoreSimulator/Caches"))
                ],
                onByDefault: true
            ),
            JunkRule(
                name: "Xcode Archives",
                icon: "archivebox.fill",
                note: "Saved release builds and debug symbols. Review before removing.",
                sources: [.childrenOf(h.appending(path: "Library/Developer/Xcode/Archives"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Developer Caches",
                icon: "chevron.left.forwardslash.chevron.right",
                note: "Package manager caches. They refill on the next install.",
                sources: [
                    .single(h.appending(path: ".npm/_cacache")),
                    .single(h.appending(path: ".gradle/caches")),
                    .single(h.appending(path: ".bun/install/cache")),
                    .single(h.appending(path: ".cargo/registry/cache")),
                    .single(h.appending(path: ".cocoapods/repos")),
                    .single(h.appending(path: "Library/pnpm/store"))
                ],
                onByDefault: true
            ),
            JunkRule(
                name: "Other Caches",
                icon: "folder",
                note: "Review these folders for downloaded models and offline files.",
                sources: [.childrenOf(h.appending(path: ".cache"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Old Project Files",
                icon: "chevron.left.forwardslash.chevron.right",
                note: nil,
                sources: [.oldProjects],
                onByDefault: false
            ),
            JunkRule(
                isAppCache: true,
                name: "Browser Caches",
                icon: "globe",
                note: "Cached pages and images, per browser profile.",
                sources: browserCacheSources.map { .single($0) },
                onByDefault: true
            ),
            JunkRule(
                name: "Quick Look Thumbnails",
                icon: "eye.fill",
                note: "Preview thumbnails macOS rebuilds on demand.",
                sources: quickLookSources.map { .single($0) },
                onByDefault: true
            ),
            JunkRule(
                name: "Saved Application State",
                icon: "macwindow.on.rectangle",
                note: "Removing these can reset open windows and sessions.",
                sources: [.childrenOf(h.appending(path: "Library/Saved Application State"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Mail Attachments",
                icon: "paperclip",
                note: "Check for local edits before removing attachments.",
                sources: [
                    .childrenOf(h.appending(path: "Library/Containers/com.apple.mail/Data/Library/Mail Downloads")),
                    .childrenOf(h.appending(path: "Library/Mail Downloads"))
                ],
                onByDefault: false
            ),
            JunkRule(
                name: "Broken Downloads",
                icon: "exclamationmark.triangle.fill",
                note: "Unfinished downloads untouched for a week. They may still be resumable.",
                sources: [.partialDownloads(h.appending(path: "Downloads"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Trash Bins",
                icon: "trash.fill",
                note: "Permanent. These files are already in the Trash.",
                sources: [.childrenOf(h.appending(path: ".Trash"))],
                onByDefault: false,
                permanentDelete: true
            ),
            JunkRule(
                name: "iOS Device Backups",
                icon: "iphone",
                note: "Full iPhone or iPad backups. Off by default.",
                sources: [.childrenOf(h.appending(path: "Library/Application Support/MobileSync/Backup"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Simulator Devices",
                icon: "ipad.and.iphone",
                note: "Devices may contain app data. Review before removing.",
                sources: [.childrenOf(h.appending(path: "Library/Developer/CoreSimulator/Devices"))],
                onByDefault: false
            ),
            JunkRule(
                name: "Installer Files",
                icon: "shippingbox.fill",
                note: "Disk images and packages. Off by default.",
                sources: [.installers],
                onByDefault: false
            ),
            JunkRule(
                name: "Docker & VM Images",
                icon: "cube.box.fill",
                note: "VM disks. Off by default because they hold your images and volumes.",
                sources: [
                    .single(h.appending(path: "Library/Containers/com.docker.docker/Data/vms")),
                    .single(h.appending(path: ".orbstack/data")),
                    .single(h.appending(path: ".docker/desktop"))
                ],
                onByDefault: false
            ),
            JunkRule(
                name: "Offline Media",
                icon: "play.rectangle.fill",
                note: "Podcasts, music and shows you chose to save. Off by default.",
                sources: [
                    .single(h.appending(path: "Library/Caches/com.apple.podcasts")),
                    .single(h.appending(path: "Library/Caches/com.apple.TV")),
                    .single(h.appending(path: "Music/Music/Media/Downloads"))
                ],
                onByDefault: false
            ),
            JunkRule(
                name: "Old Downloads",
                icon: "arrow.down.circle.fill",
                note: "Untouched for 90+ days and over 10 MB. Off by default.",
                sources: [.olderThan(h.appending(path: "Downloads"), days: 90, minSize: 10 * 1024 * 1024)],
                onByDefault: false
            )
        ]
    }

    /// Runs every rule, reporting the group name as each one starts.
    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await ScanWork.run { runRules(progress: progress) }
    }

    /// Bundle identifier (lowercased) to name, for every app open right now.
    static func runningApps() -> [String: String] {
        var apps: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications {
            guard let id = app.bundleIdentifier?.lowercased() else { continue }
            apps[id] = app.localizedName ?? id
        }
        return apps
    }

    /// Browsers keep their caches under their own folder rather than one named for the bundle.
    static let browserOwners: [(fragment: String, bundleID: String)] = [
        ("/Google/Chrome/", "com.google.chrome"),
        ("/Microsoft Edge/", "com.microsoft.edgemac"),
        ("/BraveSoftware/Brave-Browser/", "com.brave.browser"),
        ("/Arc/User Data/", "company.thebrowser.browser"),
        ("/Chromium/", "org.chromium.chromium"),
        ("/Caches/Firefox/", "org.mozilla.firefox")
    ]

    /// Vendor folders directly inside ~/Library/Caches that hold a browser's main cache.
    static let browserCacheFolders = [
        "google": "com.google.chrome",
        "microsoft edge": "com.microsoft.edgemac",
        "bravesoftware": "com.brave.browser",
        "arc": "company.thebrowser.browser",
        "chromium": "org.chromium.chromium",
        "firefox": "org.mozilla.firefox"
    ]

    /// The open app that owns this cache or saved state, if any. Removing a cache from under
    /// a running app frees nothing for long, since it refills straight away, and some apps
    /// misbehave until relaunched. So these start unticked and say why.
    static func openOwner(of url: URL, running: [String: String]) -> String? {
        var name = url.lastPathComponent.lowercased()
        if name.hasSuffix(".savedstate") { name.removeLast(".savedstate".count) }
        if let app = running[name] { return app }
        if url.deletingLastPathComponent().lastPathComponent == "Caches",
           let id = browserCacheFolders[name], let app = running[id] { return app }
        for owner in browserOwners where (url.path + "/").contains(owner.fragment) {
            if let app = running[owner.bundleID] { return app }
        }
        return nil
    }

    static func openNote(_ app: String) -> String {
        "\(app) is open. Quit it first, or it refills this right away."
    }

    private static func runRules(progress: @escaping ProgressReport) -> [ScanGroup] {
        var groups: [ScanGroup] = []
        let running = runningApps()

        let all = rules
        for (index, rule) in all.enumerated() {
            if ScanWork.isCancelled { return [] }
            progress(rule.name, Double(index) / Double(all.count))
            var items: [ScanItem] = []
            // No single rule may hold the scan up; whatever it has measured by then is used.
            let deadline = Date().addingTimeInterval(perRuleBudget)

            for source in rule.sources {
                switch source {
                case .childrenOf(let dir):
                    guard FileUtils.exists(dir) else { continue }
                    let children = SafetyList.filtered(FileUtils.children(of: dir)).filter {
                        rule.name != "User Cache Files" || isGeneralCache($0)
                    }
                    let childSizes = FileUtils.sizes(of: children, deadline: deadline)
                    for (child, size) in zip(children, childSizes) where size > 0 {
                        let open = openOwner(of: child, running: running)
                        items.append(ScanItem(
                            name: prettyName(child),
                            url: child,
                            size: size,
                            detail: open.map(openNote),
                            selected: rule.onByDefault && open == nil,
                            permanentDelete: rule.permanentDelete
                        ))
                    }

                case .single(let dir):
                    guard FileUtils.exists(dir), !SafetyList.isProtected(dir) else { continue }
                    let size = FileUtils.size(of: dir, deadline: deadline)
                    guard size > 0 else { continue }
                    let open = openOwner(of: dir, running: running)
                    items.append(ScanItem(
                        name: prettyName(dir),
                        url: dir,
                        size: size,
                        detail: open.map(openNote) ?? FileUtils.displayPath(dir),
                        selected: rule.onByDefault && open == nil,
                        permanentDelete: rule.permanentDelete
                    ))

                case .partialDownloads(let dir):
                    guard FileUtils.exists(dir) else { continue }
                    for child in SafetyList.filtered(FileUtils.children(of: dir, includeHidden: false)) {
                        guard partialDownloadExtensions.contains(child.pathExtension.lowercased()),
                              let modified = FileUtils.lastModified(child),
                              modified < Date().addingTimeInterval(-7 * 86_400) else { continue }
                        let size = FileUtils.size(of: child)
                        items.append(ScanItem(
                            name: child.lastPathComponent,
                            url: child,
                            size: size,
                            detail: "Unfinished · unchanged for at least a week",
                            selected: rule.onByDefault
                        ))
                    }

                case .installers:
                    for child in FileUtils.installerFiles() {
                        let size = FileUtils.size(of: child)
                        guard size > 0 else { continue }
                        items.append(ScanItem(
                            name: child.lastPathComponent,
                            url: child,
                            size: size,
                            detail: FileUtils.lastModified(child).map(relativeAge),
                            selected: rule.onByDefault
                        ))
                    }

                case .oldProjects:
                    items += OldProjectFiles.scan(home: h, deadline: deadline)

                case .olderThan(let dir, let days, let minSize):
                    guard FileUtils.exists(dir) else { continue }
                    let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
                    for child in SafetyList.filtered(FileUtils.children(of: dir, includeHidden: false)) {
                        guard !partialDownloadExtensions.contains(child.pathExtension.lowercased()) else { continue }
                        guard let modified = FileUtils.lastModified(child), modified < cutoff else { continue }
                        let size = FileUtils.size(of: child, deadline: deadline)
                        guard size >= minSize else { continue }
                        items.append(ScanItem(
                            name: child.lastPathComponent,
                            url: child,
                            size: size,
                            detail: relativeAge(modified),
                            selected: rule.onByDefault
                        ))
                    }
                }
            }

            guard !items.isEmpty else { continue }
            items.sort { $0.size > $1.size }
            groups.append(ScanGroup(name: rule.name, icon: rule.icon, note: rule.note, items: items, isAppCache: rule.isAppCache))
        }

        groups.sort { $0.total > $1.total }
        return groups
    }

    private static let reverseDomainPrefixes: Set<Substring> = ["com", "org", "io", "net", "co"]

    /// Turns "com.spotify.client" into "Spotify", so the list reads like English.
    private static func prettyName(_ url: URL) -> String {
        let raw = url.lastPathComponent
        let parts = raw.split(separator: ".")
        guard parts.count >= 3, reverseDomainPrefixes.contains(parts[0]) else { return raw }

        let vendor = parts[1]
        guard vendor.count > 2, !vendor.allSatisfy(\.isNumber) else { return raw }
        return vendor.prefix(1).uppercased() + vendor.dropFirst()
    }

    private static func relativeAge(_ date: Date) -> String {
        let days = Calendar.current.dateComponents([.day], from: date, to: Date()).day ?? 0
        if days > 365 { return "Untouched for over a year" }
        return "Untouched for \(days) days"
    }
}
