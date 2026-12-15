import SwiftUI

struct CacheOwner: Identifiable {
    let id: String
    let name: String
    let items: [ScanItem]
    var bytes: Int64 { items.reduce(0) { $0 + $1.size } }

    static func matches(_ groups: [ScanGroup], running: [String: String]) -> [CacheOwner] {
        let ids = Dictionary(uniqueKeysWithValues: running.keys.map { ($0, $0) })
        var grouped: [String: [ScanItem]] = [:]
        for group in groups where group.isAppCache {
            for item in group.items {
                if let id = JunkScanner.openOwner(of: item.url, running: ids) {
                    grouped[id, default: []].append(item)
                }
            }
        }
        return grouped.map { CacheOwner(id: $0.key, name: running[$0.key] ?? $0.key, items: $0.value) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    @MainActor static func candidates(_ groups: [ScanGroup]) -> [CacheOwner] {
        var running: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            guard let id = app.bundleIdentifier?.lowercased(), id != "com.apple.finder",
                  id != Bundle.main.bundleIdentifier?.lowercased(),
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { continue }
            running[id] = app.localizedName ?? id
        }
        return matches(groups, running: running)
    }

    func refreshed() -> [UUID: ScanItem] {
        var updated: [UUID: ScanItem] = [:]
        for var item in items {
            guard !ScanWork.isCancelled, let original = item.snapshots[item.url],
                  let current = FileSnapshot.read(item.url), current.identity == original.identity,
                  !SafetyList.isProtected(item.url) else { continue }
            item.size = FileUtils.size(of: item.url)
            guard item.size > 0 else { continue }
            item.snapshots[item.url] = current
            item.detail = nil
            item.selected = true
            updated[item.id] = item
        }
        return updated
    }
}

/// A suggestion above Smart Care results. Closing an app never starts a clean.
struct OpenCacheApps: View {
    @Environment(AppModel.self) private var model
    @State private var owners: [CacheOwner] = []
    private var pending: CacheOwner? { model.pendingCacheReview?.owner }
    private var note: String? { model.cacheReviewNote }
    @State private var dismissed = false

    var body: some View {
        VStack(spacing: 0) {
            if !dismissed && (!owners.isEmpty || note != nil || pending != nil) {
                VStack(alignment: .leading, spacing: 10) {
                    if !owners.isEmpty {
                        Text("Quit apps for a more complete cleanup")
                            .font(.system(size: 15, weight: .semibold))
                        Text("Save your work first. Sweep skips caches for open apps. Quitting selects their caches for review.")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.75))
                        ForEach(owners) { owner in
                            HStack {
                                Text(owner.name).lineLimit(1)
                                Spacer()
                                Text(formatBytes(owner.bytes)).monospacedDigit()
                                Button(pending?.id == owner.id ? "Waiting…" : "Quit & select caches") {
                                    model.pendingCacheReview = CacheReview(owner: owner)
                                }
                                .buttonStyle(GlassButton())
                                .disabled(pending != nil)
                            }
                        }
                    }
                    if let pending, owners.isEmpty { Text("Checking " + pending.name + " caches…") }
                    if let note { Text(note).font(.system(size: 12)) }
                    Button(pending != nil ? "Stop waiting" : owners.isEmpty ? "Done" : "Continue without quitting") {
                        model.pendingCacheReview = nil
                        dismissed = true
                    }.buttonStyle(GlassButton())
                }
                .font(.system(size: 13)).foregroundStyle(.white)
                .padding(18).glassCard()
            }
        }
        .onAppear { owners = CacheOwner.candidates(model.smartGroups) }
        .onChange(of: model.pendingCacheReview?.id) {
            if pending == nil { owners = CacheOwner.candidates(model.smartGroups) }
        }
    }
}

struct CacheReview: Identifiable {
    let id = UUID()
    let owner: CacheOwner
}

extension AppModel {
    /// Owned by the results screen, so scrolling the suggestion out of view is harmless.
    func reviewCaches(_ review: CacheReview) async {
        let owner = review.owner
        guard pendingCacheReview?.id == review.id, section == .smartCare,
              !isCleaning, !Task.isCancelled else { return }
        cacheReviewNote = nil
        defer {
            if pendingCacheReview?.id == review.id { pendingCacheReview = nil }
        }
        let apps = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier?.lowercased() == owner.id && $0.activationPolicy == .regular
        }
        for app in apps { app.terminate() }
        for _ in 0..<80 {
            if apps.allSatisfy(\.isTerminated) { break }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
        }
        guard !Task.isCancelled, pendingCacheReview?.id == review.id else { return }
        guard JunkScanner.runningApps()[owner.id] == nil else {
            cacheReviewNote = owner.name + " is still open. Its caches will be skipped."
            return
        }
        let updated = await ScanWork.run { owner.refreshed() }
        guard !Task.isCancelled, pendingCacheReview?.id == review.id, section == .smartCare, !isCleaning,
              JunkScanner.runningApps()[owner.id] == nil else { return }
        var selected = 0
        var groups = smartGroups
        for gi in groups.indices where groups[gi].isAppCache {
            for i in groups[gi].items.indices {
                let old = groups[gi].items[i]
                if var item = updated[old.id] {
                    item.selected = !selectionMemory.remembers(old)
                    if item.selected { selected += 1 }
                    groups[gi].items[i] = item
                }
            }
        }
        smartGroups = groups
        cacheReviewNote = selected == 0 ? "No new caches selected. Remembered choices stay unchecked."
            : "Selected " + owner.name + " caches for review."
    }
}
