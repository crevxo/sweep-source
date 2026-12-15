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
        var trashHome: URL = FileUtils.home
        var runningApps: @Sendable () -> [String: String] = { JunkScanner.runningApps() }
    }

    struct Result {
        var groups: [ScanGroup] = []
        var nodes: [SpaceNode] = []
        var apps: [AppEntry] = []
        var bytes: Int64 = 0
        var trashed: Int64 = 0
        var removed = 0
        var failures: [CleanupFailure] = []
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
        func advance(_ name: String, by count: Int = 1) {
            guard count > 0 else { return }
            tick.name = name
            tick.completed += count
            request.progress?(tick)
        }

        func remove(_ url: URL, expected: FileSnapshot?, permanently: Bool, appBundle: Bool = false,
                    bundleID: String? = nil, fingerprint: String? = nil) -> Bool {
            let path = url.standardizedFileURL.path
            // Already gone with a removed parent. Walking up the path is a handful of set
            // lookups; checking against every removed path made big cleans quadratic.
            var ancestor = path
            while !ancestor.isEmpty {
                if completed.contains(ancestor) {
                    advance(url.lastPathComponent)
                    return true
                }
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
            defer { advance(url.lastPathComponent) }
            SafetyList.reloadProtectedPaths()
            let inTrash = SafeFileOperations.isTrashChild(url, home: request.trashHome)
            // Shallow here; everything inside is checked once, against the record taken of the
            // staged copy. Walking it here as well tripled the cost of a clean.
            let refusal: String? = inTrash && permanently ? nil
                : appBundle ? (SafetyList.canUninstall(url) ? nil : "This app is protected.")
                : SafetyList.protectionReason(for: url)
            if let reason = refusal {
                result.failures.append(CleanupFailure(name: url.lastPathComponent, reason: reason, url: url))
                result.entries.append(CleanupEntry(originalPath: path, status: .failed, message: reason))
                return false
            }
            let original = url.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(url.lastPathComponent).path
            do {
                guard let expected else { throw RestoreFailure(CleanupFailure.unidentifiedReason) }
                if url.path.contains("/LaunchAgents/") {
                    guard FileSnapshot.read(url) == expected, PerformanceScanner.unloadAgent(at: url, expected: expected) else {
                        throw RestoreFailure("The background job could not be stopped safely. Its file was kept.")
                    }
                }
                let removed = try SafeFileOperations.remove(url, expected: expected, permanently: permanently, trashHome: request.trashHome,
                    inspect: inTrash && permanently ? nil : SafetyList.contentCheck(for: url, appBundle: appBundle)) { staged in
                    if appBundle, Bundle(url: staged)?.bundleIdentifier != bundleID { throw RestoreFailure("The app changed since the scan.") }
                    if let fingerprint, DuplicateScanner.fingerprint(staged) != fingerprint { throw RestoreFailure("The duplicate changed since the scan.") }
                }
                result.entries.append(CleanupEntry(originalPath: original, trashPath: removed.trashURL?.path,
                    identity: removed.identity, bytes: removed.bytes, status: permanently ? .erased : .trashed))
                result.bytes += removed.bytes
                if !permanently { result.trashed += removed.bytes }
            } catch {
                let message = error.localizedDescription
                let recovery = (error as? SafeFileOperations.Failure)?.recoveryURL
                result.failures.append(CleanupFailure(name: url.lastPathComponent, reason: message, url: recovery ?? url,
                    blockedBy: (error as? RestoreFailure)?.blockedBy.map { url.appendingPathComponent($0) }))
                result.entries.append(CleanupEntry(originalPath: original, status: .failed, message: message))
                if let recovery {
                    result.entries.append(CleanupEntry(originalPath: original, trashPath: recovery.path,
                        identity: FileIdentity.read(recovery), status: .trashed, message: "Preserved after the operation stopped."))
                }
                return false
            }
            completed.insert(path)
            return true
        }

        for node in request.nodes {
            if node.selected && remove(node.url, expected: node.snapshot, permanently: request.permanent) {
                result.removed += 1
            } else { result.nodes.append(node) }
        }

        for var app in request.apps {
            guard request.selectedApps.contains(app.id) else { result.apps.append(app); continue }
            guard !request.refusedApps.contains(app.id) else {
                result.failures.append(CleanupFailure(name: app.name, reason: "It didn't quit, so nothing was removed.",
                    url: app.url, advice: "Save your work, quit \(app.name) yourself, then uninstall it again."))
                result.entries.append(CleanupEntry(originalPath: app.url.path, status: .failed, message: "The app did not quit safely."))
                advance(app.name, by: 1 + app.leftovers.count)
                result.apps.append(app)
                continue
            }
            // Do not strip an installed app's data when removing its bundle fails.
            guard remove(app.url, expected: app.snapshot, permanently: request.permanent, appBundle: true, bundleID: app.bundleID) else {
                if !result.stopped { advance(app.name, by: app.leftovers.count) }
                result.apps.append(app)
                continue
            }
            result.removed += 1
            if let id = app.bundleID { result.uninstalledIDs.append(id) }
            var remaining: [URL] = []
            for shared in app.sharedFiles {
                result.entries.append(CleanupEntry(originalPath: shared.path, status: .skipped,
                    message: app.ownershipVerified ? "Shared with another installed app." : "App ownership could not be verified; kept."))
            }
            for leftover in app.leftovers {
                if request.keepSettings && AppScanner.keepForReinstall(leftover) {
                    result.entries.append(CleanupEntry(originalPath: leftover.path, status: .skipped, message: "Kept for reinstalling."))
                    advance(leftover.lastPathComponent)
                    continue
                }
                if !remove(leftover, expected: app.leftoverSnapshots[leftover], permanently: request.permanent) { remaining.append(leftover) }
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
            guard group.items.contains(where: \.selected) else {
                result.groups.append(group)
                continue
            }
            var survivors: [ScanItem] = []
            let duplicatesValid = group.duplicateKind != .exact || group.items.allSatisfy { item in
                guard let hash = item.duplicateFingerprint else { return false }
                return FileSnapshot.read(item.url) == item.snapshots[item.url] && DuplicateScanner.fingerprint(item.url) == hash
            }
            for var item in group.items {
                guard item.selected else { survivors.append(item); continue }
                if group.isAppCache, let owner = JunkScanner.openOwner(of: item.url, running: request.runningApps()) {
                    let reason = "\(owner) is open. Its cache was left in place."
                    result.entries.append(CleanupEntry(originalPath: item.url.path, status: .skipped, message: reason))
                    result.failures.append(CleanupFailure(name: item.name, reason: reason, url: item.url))
                    item.selected = false
                    item.detail = reason
                    advance(item.name, by: 1 + item.extraURLs.count)
                    survivors.append(item)
                    continue
                }
                guard duplicatesValid else {
                    advance(item.name, by: 1 + item.extraURLs.count)
                    result.failures.append(CleanupFailure(name: item.name, reason: "Kept because the copies in this set no longer match the scan.",
                        url: item.url, advice: "Scan for duplicates again, then clean."))
                    result.entries.append(CleanupEntry(originalPath: item.url.path, status: .skipped, message: "The duplicate set changed since the scan."))
                    survivors.append(item)
                    continue
                }
                if item.url.path.hasPrefix("/loginitem/") {
                    if request.stop?.isCancelled == true {
                        result.stopped = true
                        survivors.append(item)
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .skipped, message: "Stopped."))
                    } else if PerformanceScanner.removeLoginItem(named: item.name) {
                        result.removed += 1
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .disabled))
                        advance(item.name)
                    } else {
                        advance(item.name)
                        result.failures.append(CleanupFailure(name: item.name, reason: "Sweep couldn't turn off this login item.",
                            advice: "Turn it off in System Settings › General › Login Items & Extensions."))
                        result.entries.append(CleanupEntry(originalPath: item.url.path, status: .failed, message: "Could not remove login item."))
                        survivors.append(item)
                    }
                    continue
                }
                var remaining: [URL] = []
                var removedAny = false
                for url in ([item.url] + item.extraURLs).sorted(by: { $0.path.count < $1.path.count }) {
                    if remove(url, expected: item.snapshots[url], permanently: request.permanent || item.permanentDelete,
                              fingerprint: item.duplicateFingerprint) { removedAny = true }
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
            // As in ScanResults.pruning, retire a changed set. Its recommended
            // copy and comparison details may no longer describe the survivors.
            if group.duplicateKind != nil && survivors.count != group.items.count { continue }
            group.items = survivors
            if !survivors.isEmpty { result.groups.append(group) }
        }
        return result
    }
}
