import Foundation

/// Plain-English answers to "what is this and can I delete it?"
///
/// Everything here is derived locally from the path, the owning app and what Sweep already
/// knows. Nothing leaves the machine, and the same file always gets the same answer.
enum FileExplainer {

    enum Risk {
        case safe       // regenerates or is already disposable
        case rebuilds   // the app will recreate it, possibly re-downloading
        case caution    // real content or settings; think before removing

        var label: String {
            switch self {
            case .safe:     return "Safe to remove"
            case .rebuilds: return "Removable — the app rebuilds it"
            case .caution:  return "Check before removing"
            }
        }

        var icon: String {
            switch self {
            case .safe:     return "checkmark.circle.fill"
            case .rebuilds: return "arrow.clockwise.circle.fill"
            case .caution:  return "exclamationmark.triangle.fill"
            }
        }
    }

    struct Explanation {
        var title: String
        var summary: String
        var consequence: String
        var risk: Risk
        var location: String
    }

    // MARK: - Known vendors

    /// Bundle identifiers whose vendor component does not read as the app's real name.
    private static let knownApps: [String: String] = [
        "com.google.chrome": "Google Chrome",
        "com.google.drivefs": "Google Drive",
        "com.hnc.discord": "Discord",
        "com.hnc.discordcanary": "Discord Canary",
        "com.spotify.client": "Spotify",
        "com.tinyspeck.slackmacgap": "Slack",
        "com.microsoft.vscode": "Visual Studio Code",
        "com.microsoft.autoupdate": "Microsoft AutoUpdate",
        "com.valvesoftware.steam": "Steam",
        "com.figma.desktop": "Figma",
        "notion.id": "Notion",
        "com.openai.chat": "ChatGPT",
        "com.anthropic.claudefordesktop": "Claude",
        "com.brave.browser": "Brave",
        "org.mozilla.firefox": "Firefox",
        "com.operasoftware.opera": "Opera",
        "com.electron.realvnc": "RealVNC",
        "com.epicgames.epicgameslauncher": "Epic Games Launcher",
        "com.image-line.flstudio": "FL Studio",
        "net.voicemod.desktop": "Voicemod"
    ]

    /// Path fragment -> what that folder is for. Order matters: first match wins, so the
    /// more specific fragments come first.
    private static let categories: [(fragment: String, kind: Kind)] = [
        ("/Library/Developer/Xcode/DerivedData", .derivedData),
        ("/Library/Developer/Xcode/iOS DeviceSupport", .deviceSupport),
        ("/Library/Developer/CoreSimulator/Devices", .simulator),
        ("/Library/Application Support/MobileSync/Backup", .deviceBackup),
        ("/Library/Saved Application State", .windowState),
        ("/Library/Group Containers", .groupContainer),
        ("/Library/Containers", .container),
        ("/Library/HTTPStorages", .httpStorage),
        ("/Library/WebKit", .webKit),
        ("/Library/LaunchAgents", .launchAgent),
        ("/Library/Preferences", .preferences),
        ("/Library/Caches", .cache),
        ("/Library/Logs", .log),
        ("/Service Worker/CacheStorage", .browserCache),
        ("/Code Cache", .browserCache),
        ("/GPUCache", .browserCache),
        ("/Cache", .browserCache),
        ("/.Trash", .trashed),
        ("/.npm", .packageCache),
        ("/.cache", .packageCache),
        ("/.gradle", .packageCache),
        ("/.cargo", .packageCache),
        ("/.bun", .packageCache)
    ]

    private enum Kind {
        case cache, browserCache, packageCache, log, windowState, preferences
        case container, groupContainer, httpStorage, webKit, launchAgent
        case derivedData, deviceSupport, simulator, deviceBackup
        case trashed, installer, partialDownload, userFile
    }

    // MARK: - Entry point

    static func explain(_ url: URL, isOwnerInstalled: Bool? = nil) -> Explanation {
        let path = url.path(percentEncoded: false)
        let kind = classify(url: url, path: path)
        let app = owningApp(for: url, path: path)

        let (summary, consequence, risk) = describe(kind: kind, app: app, isOwnerInstalled: isOwnerInstalled)

        return Explanation(
            title: title(for: kind, app: app),
            summary: summary,
            consequence: consequence,
            risk: risk,
            location: path.replacingOccurrences(
                of: FileUtils.home.path(percentEncoded: false),
                with: "~/"
            )
        )
    }

    // MARK: - Classification

    private static func classify(url: URL, path: String) -> Kind {
        let ext = url.pathExtension.lowercased()
        if JunkScanner.partialDownloadExtensions.contains(ext) { return .partialDownload }
        if ext == "dmg" || ext == "pkg" || ext == "iso" { return .installer }

        for entry in categories where path.contains(entry.fragment) {
            return entry.kind
        }
        return .userFile
    }

    /// Pulls an app name out of the path — either a bundle identifier or a plain folder name.
    private static func owningApp(for url: URL, path: String) -> String? {
        for component in url.pathComponents.reversed() {
            let name = component
                .replacingOccurrences(of: ".savedState", with: "")
                .replacingOccurrences(of: ".plist", with: "")

            let lowered = name.lowercased()
            if let known = knownApps[lowered] { return known }

            let parts = lowered.split(separator: ".")
            guard parts.count >= 3,
                  ["com", "org", "net", "io", "co", "group", "dev"].contains(String(parts[0]))
            else { continue }

            if lowered.hasPrefix("com.apple.") { return "macOS" }

            // Prefer the last meaningful component, which is usually the product name.
            let uninformative: Set<String> = ["app", "mac", "macos", "osx", "desktop", "client", "helper"]
            for candidate in parts.reversed().map(String.init)
            where candidate.count > 2 && !uninformative.contains(candidate) {
                return candidate.prefix(1).uppercased() + candidate.dropFirst()
            }
            return String(parts[1]).prefix(1).uppercased() + String(parts[1]).dropFirst()
        }
        return nil
    }

    private static func title(for kind: Kind, app: String?) -> String {
        let what: String
        switch kind {
        case .cache, .browserCache: what = "cached data"
        case .packageCache:         what = "downloaded packages"
        case .log:                  what = "log files"
        case .windowState:          what = "saved windows"
        case .preferences:          what = "settings"
        case .container:            what = "app data"
        case .groupContainer:       what = "shared app data"
        case .httpStorage:          what = "cookies and web data"
        case .webKit:               what = "embedded browser data"
        case .launchAgent:          what = "background launcher"
        case .derivedData:          what = "build products"
        case .deviceSupport:        what = "device debug symbols"
        case .simulator:            what = "simulator device"
        case .deviceBackup:         what = "device backup"
        case .trashed:              what = "item in the Trash"
        case .installer:            what = "installer"
        case .partialDownload:      what = "unfinished download"
        case .userFile:             what = "file"
        }
        guard let app else { return what.prefix(1).uppercased() + what.dropFirst() }
        return "\(app) — \(what)"
    }

    // MARK: - The actual explanation

    private static func describe(
        kind: Kind, app: String?, isOwnerInstalled: Bool?
    ) -> (String, String, Risk) {
        let owner = app ?? "An app"

        // An orphan is worth calling out whatever kind of file it is.
        if isOwnerInstalled == false {
            return (
                "\(owner) left this behind. The app itself is no longer installed on your Mac.",
                "Nothing uses it. Removing it frees the space for good — unless you plan to reinstall \(owner) and want its old settings back.",
                .safe
            )
        }

        switch kind {
        case .cache:
            return ("\(owner) stores copies of things here so it does not have to fetch or compute them twice.",
                    "\(owner) rebuilds this automatically. The app may be slightly slower the first time you open it.",
                    .rebuilds)
        case .browserCache:
            return ("Cached pages, images and scripts from sites you have visited.",
                    "Sites reload their content next visit. You stay signed in — logins live elsewhere.",
                    .rebuilds)
        case .packageCache:
            return ("Downloaded packages kept so reinstalling does not re-download them.",
                    "The next install downloads again. Costs time and bandwidth, nothing else.",
                    .rebuilds)
        case .log:
            return ("Diagnostic text \(owner) writes while running.",
                    "Nothing breaks. You only lose history that would help debug a past problem.",
                    .safe)
        case .windowState:
            return ("Remembers which windows \(owner) had open and where they were.",
                    "\(owner) opens with fresh windows next time instead of restoring your last session.",
                    .safe)
        case .preferences:
            return ("\(owner)'s settings — your preferences for this app.",
                    "\(owner) resets to defaults. Not dangerous, but you will have to set it up again.",
                    .caution)
        case .container:
            return ("The private folder a sandboxed app keeps everything in, including its own documents.",
                    "This can hold real content, not just cache. Removing it resets \(owner) completely.",
                    .caution)
        case .groupContainer:
            return ("Data \(owner) shares between its main app and its helpers or extensions.",
                    "May contain real content. Removing it can reset \(owner) and its extensions.",
                    .caution)
        case .httpStorage:
            return ("Cookies and network data for \(owner)'s built-in web views.",
                    "You may be signed out of things inside \(owner). Nothing else is lost.",
                    .rebuilds)
        case .webKit:
            return ("Data from web pages displayed inside \(owner).",
                    "\(owner) reloads what it needs. You may be signed out of embedded pages.",
                    .rebuilds)
        case .launchAgent:
            return ("Instructions telling macOS to start \(owner) or one of its helpers in the background.",
                    "That background item stops launching. The app still works when you open it yourself.",
                    .caution)
        case .derivedData:
            return ("Xcode's build products — compiled output and indexes for a project.",
                    "Xcode rebuilds from source. Your next build is slow; nothing is lost.",
                    .safe)
        case .deviceSupport:
            return ("Debug symbols Xcode copied from an iPhone or iPad you connected.",
                    "Xcode copies them again the next time you connect that device.",
                    .safe)
        case .simulator:
            return ("A simulated iPhone or iPad, including anything installed inside it.",
                    "That simulator and its contents are gone. Xcode can create a new one.",
                    .caution)
        case .deviceBackup:
            return ("A full backup of an iPhone or iPad made through Finder or iTunes.",
                    "You lose the ability to restore that device from this backup. It cannot be recreated.",
                    .caution)
        case .trashed:
            return ("Something already in your Trash, waiting to be erased.",
                    "This is the last step — it is erased permanently and cannot be recovered.",
                    .caution)
        case .installer:
            return ("An installer for an app, kept after installing.",
                    "The installed app is unaffected. You would need to download it again to reinstall.",
                    .safe)
        case .partialDownload:
            return ("A download that stopped partway and was never finished.",
                    "It is incomplete and cannot be resumed. Download the file again if you still want it.",
                    .safe)
        case .userFile:
            return ("A file in your home folder — this is your own content, not something an app generated.",
                    "It goes to the Trash. Only you know whether you still need it.",
                    .caution)
        }
    }
}
