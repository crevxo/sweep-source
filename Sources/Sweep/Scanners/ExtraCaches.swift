import Foundation

enum ExtraCaches {
    // Only explicit cache leaves. Never include profile roots, offline web storage or user settings.
    static let profiles: [(folder: String, id: String)] = [
        ("net.imput.helium", "net.imput.helium"), ("Vivaldi", "com.vivaldi.vivaldi"),
        ("Google/Chrome Beta", "com.google.chrome.beta"), ("Google/Chrome Canary", "com.google.chrome.canary"),
        ("Microsoft Edge Beta", "com.microsoft.edgemac.beta"), ("Microsoft Edge Dev", "com.microsoft.edgemac.dev"),
        ("BraveSoftware/Brave-Browser-Beta", "com.brave.browser.beta")
    ]
    static let desktop: [(folder: String, id: String)] = [
        ("Code", "com.microsoft.vscode"), ("Cursor", "com.todesktop.230313mzl4w4u92"),
        ("VSCodium", "com.vscodium"), ("discord", "com.hnc.discord"),
        ("Slack", "com.tinyspeck.slackmacgap"), ("Notion", "notion.id")
    ]
    static let leaves = ["Cache", "Code Cache", "GPUCache", "DawnGraphiteCache", "DawnWebGPUCache"]

    static func directory(_ url: URL) -> Bool {
        FileSnapshot.read(url)?.isDirectory == true &&
            url.standardizedFileURL.path == url.resolvingSymlinksInPath().path
    }

    static func browserFolders(_ root: URL) -> [URL] {
        guard directory(root) else { return [] }
        return FileUtils.children(of: root, includeHidden: false).flatMap { profile -> [URL] in
            let name = profile.lastPathComponent
            guard name == "Default" || name == "Guest Profile" ||
                    (name.hasPrefix("Profile ") && Int(name.dropFirst(8)) != nil),
                  directory(profile) else { return [] }
            return leaves.map { profile.appending(path: $0) }.filter(directory)
        }
    }

    static func obsolete(_ parent: URL, now: Date) -> [URL] {
        guard directory(parent) else { return [] }
        let builds = FileUtils.children(of: parent).compactMap { folder -> (URL, Date)? in
            let name = folder.lastPathComponent
            guard name.count == 40, name.allSatisfy({ $0.isHexDigit && $0.isASCII }),
                  directory(folder), let date = FileUtils.lastModified(folder) else { return nil }
            return (folder, date)
        }
        guard let latest = builds.map(\.1).max() else { return [] }
        return builds.filter { $0.1 < latest && OldProjectFiles.isOld($0.1, now: now) }.map(\.0)
    }

    static func rules(home: URL) -> [JunkRule] {
        let support = home.appending(path: "Library/Application Support")
        let browsers = profiles.flatMap { browserFolders(support.appending(path: $0.folder)) }
        let caches = desktop.flatMap { app in
            ["Code Cache", "GPUCache", "Cache/Cache_Data"].map { support.appending(path: app.folder).appending(path: $0) }
        }.filter(directory)
        let previous = desktop.flatMap { obsolete(support.appending(path: $0.folder + "/CachedData"), now: Date()) }
        let tools = [".npm/_npx", ".gradle/wrapper/dists", ".rustup/downloads",
                     "go/pkg/mod/cache/download"].map { home.appending(path: $0) }.filter(directory)
        return [
            JunkRule(isAppCache: true, name: "Additional Browser Profiles", icon: "globe",
                     note: "Graphics and page caches only. Cookies and offline site data stay.",
                     sources: browsers.map(JunkSource.single), onByDefault: false),
            JunkRule(isAppCache: true, name: "Desktop App Caches", icon: "macwindow",
                     note: "Generated code, graphics and web caches. Quit these apps before cleaning.",
                     sources: caches.map(JunkSource.single), onByDefault: false),
            JunkRule(isAppCache: true, name: "Older App Build Caches", icon: "clock.arrow.circlepath",
                     note: "Compiled caches over 90 days old. The newest cache stays.",
                     sources: previous.map(JunkSource.single), onByDefault: false),
            JunkRule(name: "Developer Downloads", icon: "shippingbox",
                     note: "Tools may need to download these packages again. Keep them for offline builds.",
                     sources: tools.map(JunkSource.single), onByDefault: false)
        ]
    }
}
