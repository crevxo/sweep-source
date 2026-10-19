import Foundation

/// Immutable input and returned results keep disk work off the UI thread.
enum CleanupWorker {
    struct Request {
        var groups: [ScanGroup] = []
        var nodes: [SpaceNode] = []
        var apps: [AppEntry] = []
        var selectedApps: Set<UUID> = []
        var refusedApps: Set<UUID> = []
        var permanent = false
        var keepSettings = false
        var stop: ScanWork.Cancellation? = nil
        var progress: (@Sendable (CleanupProgress) -> Void)? = nil
    }

    struct Result {
        var groups: [ScanGroup] = []
        var nodes: [SpaceNode] = []
        var apps: [AppEntry] = []
        var bytes: Int64 = 0
        var trashed: Int64 = 0
        var removed = 0
        var failures: [String] = []
        var uninstalledIDs: [String] = []
        var entries: [CleanupEntry] = []
        var stopped = false
    }

    static func run(_ request: Request) -> Result {
        var result = Result()
        var completed = Set<String>()
        var tick = CleanupProgress(total: request.nodes.filter(\.selected).count
            + request.apps.filter { request.selectedApps.contains($0.id) }.reduce(0) { $0 + 1 + $1.leftovers.count }
            + request.groups.flatMap(\.items).filter(\.selected).reduce(0) { $0 + 1 + $1.extraURLs.count })
        func remove(_ url: URL, permanently: Bool, appBundle: Bool = false) -> Bool {
            let path = url.standardizedFileURL.path
            // Already gone with a removed parent. Walking up the path is a handful of set
            // lookups; checking against every removed path made big cleans quadratic.
            var ancestor = path
            while !ancestor.isEmpty {
                if completed.contains(ancestor) { return true }
                guard let slash = ancestor.lastIndex(of: "/") else { break }
                ancestor = String(ancestor[..<slash])
            }
            if request.stop?.isCancelled == true {
                result.stopped = true
                result.entries.append(CleanupEntry(originalPath: path, status: .skipped, message: "Stopped before removing this item."))
                return false
            }
            tick.name = url.lastPathComponent
            request.progress?(tick)
            defer { tick.completed += 1; request.progress?(tick) }
            let trashRoot = FileUtils.home.appending(path: ".Trash").standardizedFileURL.resolvingSymlinksInPath()
            let inTrash = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == trashRoot
            if let reason = inTrash && permanently ? nil : SafetyList.removalProtectionReason(for: url, appBundle: appBundle) {
                result.failures.append("\(url.lastPathComponent): \(reason)")
                result.entries.append(CleanupEntry(originalPath: path, status: .failed, message: reason))
                return false
            }
            let bytes = FileUtils.size(of: url)
            let identity = FileIdentity.read(url)
            let original = url.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent).path
            do {
                if permanently {
                    try FileManager.default.removeItem(at: url)
                    result.entries.append(CleanupEntry(originalPath: original, identity: identity, bytes: bytes, status: .erased))
                } else {
                    var destination: NSURL?
                    try FileManager.default.trashItem(at: url, resultingItemURL: &destination)
                    let trash = destination.map { $0 as URL }
                    result.entries.append(CleanupEntry(originalPath: original, trashPath: trash?.path,
                        identity: trash.flatMap(FileIdentity.read), bytes: bytes, status: .trashed))
                }
            } catch {
                let message = error.localizedDescription
                result.failures.append("\(url.lastPathComponent): \(message)")
                result.entries.append(CleanupEntry(originalPath: original, status: .failed, message: message))
                return false
            }
            completed.insert(path)
            result.bytes += bytes
            if !permanently { result.trashed += bytes }
            return true
        }

        for node in request.nodes {
            if node.selected && remove(node.url, permanently: request.permanent) {
                result.removed += 1
            } else { result.nodes.append(node) }
        }

        for var app in request.apps {
            guard request.selectedApps.contains(app.id) else { result.apps.append(app); continue }
            guard !request.refusedApps.contains(app.id) else {
                result.failures.append("\(app.name): could not quit safely; nothing removed.")
                result.entries.append(CleanupEntry(originalPath: app.url.path, status: .failed, message: "The app did not quit safely."))
                result.apps.append(app)
                continue
            }
            // Do not strip an installed app's data when removing its bundle fails.
            guard remove(app.url, permanently: request.permanent, appBundle: true) else {
                result.apps.append(app)
                continue
            }
            result.removed += 1
            if let id = app.bundleID { result.uninstalledIDs.append(id) }
            var remaining: [URL] = []
            for shared in app.sharedFiles {
                result.entries.append(CleanupEntry(originalPath: shared.path, status: .skipped, message: "Shared with another installed app."))
            }
            for leftover in app.leftovers {
                if request.keepSettings && AppScanner.keepForReinstall(leftover) {
                    result.entries.append(CleanupEntry(originalPath: leftover.path, status: .skipped, message: "Kept for reinstalling."))
                    tick.completed += 1
                    request.progress?(tick)
                    continue
                }
                if !remove(leftover, permanently: request.permanent) { remaining.append(leftover) }
            }
            if !remaining.isEmpty {
                // The bundle is gone, but keep an explicit retryable list of failed traces.
                result.groups.append(ScanGroup(name: "\(app.name) — remaining files", icon: "exclamationmark.triangle",
                    note: "The app was removed. These files were left in place.",
                    items: remaining.map { ScanItem(name: $0.lastPathComponent, url: $0,
                        size: FileUtils.size(of: $0), selected: false) }, expanded: true))
            }
            app.leftovers = remaining
        }

        for var group in request.groups {
            var survivors: [ScanItem] = []
            for var item in group.items {
                guard item.selected else { survivors.append(item); continue }
                if item.url.path.hasPrefix("/loginitem/") {
                    if request.stop?.isCancelled == true {
                        result.stopped = true
                        survivors.append(item)
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .skipped, message: "Stopped."))
                    } else if PerformanceScanner.removeLoginItem(named: item.name) {
                        result.removed += 1
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .disabled))
                        tick.completed += 1
                        tick.name = item.name
                        request.progress?(tick)
                    }
                    else {
                        result.failures.append("\(item.name): could not remove login item.")
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .failed, message: "Could not remove login item."))
                        survivors.append(item)
                    }
                    continue
                }
                var remaining: [URL] = []
                var removedAny = false
                for url in ([item.url] + item.extraURLs).sorted(by: { $0.path.count < $1.path.count }) {
                    if request.stop?.isCancelled != true, url.path.contains("/LaunchAgents/"), !SafetyList.isProtected(url) {
                        PerformanceScanner.unloadAgent(at: url)
                    }
                    if remove(url, permanently: request.permanent || item.permanentDelete) { removedAny = true }
                    else { remaining.append(url) }
                }
                if removedAny { result.removed += 1 }
                if let first = remaining.first {
                    item.url = first
                    item.extraURLs = Array(remaining.dropFirst())
                    item.size = remaining.reduce(0) { $0 + FileUtils.size(of: $1) }
                    survivors.append(item)
                }
            }
            group.items = survivors
            if !survivors.isEmpty { result.groups.append(group) }
        }
        return result
    }
}
