import Foundation
import Observation

@Observable
@MainActor
final class AppModel {
    var section: Section = .smartCare {
        didSet {
            // The finish screen belongs to the section that did the cleaning. Without this it
            // follows the user into every other tool, hiding whatever is actually there.
            guard oldValue != section else { return }
            completion = nil
        }
    }

    let activity = ActivityStore()
    let memory = MemoryMonitor()
    let stats = SystemStats()
    let permissions = Permissions()
    let updater = UpdateChecker()

    /// Shown once, the first time Sweep is opened.
    var showingPermissions: Bool = !UserDefaults.standard.bool(forKey: "sweep.onboarded")

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "sweep.onboarded")
        showingPermissions = false
    }

    func reopenPermissions() {
        permissions.refresh()
        showingPermissions = true
    }

    init() {
        Sound.discardRetiredPreferences()
        // Wired here rather than from the main window: Sweep runs from the menu bar with no
        // window open, and the alert's Quit button was dead until that window had appeared.
        MemoryAlertPanel.shared.monitor = memory
        loadMachineName()
        // Health depends on live CPU and memory, so sampling runs for the whole session
        // rather than only while a particular view happens to be on screen.
        stats.onSample = { [weak self] in self?.refreshHealth() }
        stats.start()
        // Fire and forget: a failed update check must never be visible or delay launch.
        updater.checkInBackground()
    }

    /// The marketing name, e.g. "MacBook Air". Apple Silicon Macs report identifiers like
    /// "Mac15,12" from sysctl, which means nothing to a person, so this asks System Profiler
    /// for the real name in the background and fills it in when the answer arrives.
    var machineName: String = "This Mac"

    private func loadMachineName() {
        Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
            process.arguments = ["SPHardwareDataType", "-json"]
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let hardware = (json["SPHardwareDataType"] as? [[String: Any]])?.first,
                  let name = hardware["machine_name"] as? String,
                  !name.isEmpty else { return }

            await MainActor.run { self.machineName = name }
        }
    }

    /// The menu bar's "Free Up" for memory: quit whatever is holding the most, rather than
    /// pretending to purge RAM the way most cleaners do.
    /// Free Up used to quit the biggest app outright, without ever saying which one it was
    /// about to close. It now names the app and waits for an answer.
    func reviewBiggestMemoryUser() {
        memory.refresh()
        guard let worst = memory.hogs.first else { return }
        MemoryAlertPanel.shared.show(hog: worst, manual: true)
    }

    // Results, one set per kind of scan.
    var junkGroups: [ScanGroup] = []
    var clutterGroups: [ScanGroup] = []
    var duplicateGroups: [ScanGroup] = []
    /// Smart Care keeps its own combined list so its results do not leak into Cleanup,
    /// which reads the junk groups directly.
    var smartGroups: [ScanGroup] = []
    var performanceGroups: [ScanGroup] = []
    var maintenance: [MaintenanceTask] = PerformanceScanner.tasks

    // MARK: - System junk (needs an admin password)

    enum SystemJunkStatus: Equatable {
        case idle, working, ready, done, cancelled
        case failed(String)
    }

    /// Off by default and deliberately opt-in: with this on, nothing Sweep removes can be
    /// recovered from the Trash. The Trash is the app's main safety net, so turning it off
    /// is the user's call to make explicitly.
    var deletePermanently: Bool = UserDefaults.standard.bool(forKey: "sweep.deletePermanently") {
        didSet { UserDefaults.standard.set(deletePermanently, forKey: "sweep.deletePermanently") }
    }

    var systemJunk: [PrivilegedHelper.Entry] = []
    var systemJunkStatus: SystemJunkStatus = .idle
    var systemJunkSelected: Set<String> = []

    var systemJunkTotal: Int64 {
        systemJunk.filter { systemJunkSelected.contains($0.key) }.reduce(0) { $0 + $1.bytes }
    }

    func measureSystemJunk() {
        systemJunkStatus = .working
        Task {
            do {
                systemJunk = try await PrivilegedHelper.measure()
                // Caches and archived logs regenerate, so they are safe defaults. Document
                // versions are your old drafts and snapshots are macOS's business: both start
                // unticked, in line with everything else that holds real content.
                let safeByDefault: Set<String> = ["system-caches", "system-logs", "rotated-logs"]
                systemJunkSelected = Set(
                    systemJunk.filter { $0.bytes > 0 && safeByDefault.contains($0.key) }.map(\.key)
                )
                systemJunkStatus = .ready
            } catch PrivilegedHelper.Failure.cancelled {
                systemJunkStatus = .cancelled
            } catch {
                Sound.failed()
                systemJunkStatus = .failed(String(describing: error))
            }
        }
    }

    func cleanSystemJunk() {
        let expected = systemJunkTotal
        let freeBefore = freeSpace
        // Finding 2: only the ticked categories are passed through, so the script cannot
        // remove something the user was never shown.
        let categories = Array(systemJunkSelected)
        systemJunkStatus = .working
        Task {
            do {
                try await PrivilegedHelper.clean(keys: categories)
                systemJunk = []
                systemJunkSelected = []
                systemJunkStatus = .done
                refreshDiskNumbers()
                Sound.cleanComplete()
                invalidateOtherSections()
                activity.add(bytes: expected, items: 0, kind: "System Junk")
                completion = CleanupSummary(
                    freed: expected,
                    itemCount: 0,
                    freeBefore: freeBefore,
                    freeAfter: freeSpace,
                    verb: "Cleaned up",
                    detail: "System-level caches and logs, removed with your permission.",
                    pendingInTrash: 0
                )
            } catch PrivilegedHelper.Failure.cancelled {
                systemJunkStatus = .cancelled
            } catch {
                systemJunkStatus = .failed(String(describing: error))
            }
        }
    }
    var apps: [AppEntry] = []
    var spaceNodes: [SpaceNode] = []
    var spacePath: [URL] = [FileUtils.home]

    var states: [Section: ScanState] = [:]
    /// Invalidates late results when the user leaves a scan or starts another one.
    private var scanGeneration: [Section: UUID] = [:]

    /// Set when a clean finishes, which swaps the whole pane for the finish screen.
    var completion: CleanupSummary? = nil
    /// Trash deletion can take minutes when it contains many small files. Keep it off the
    /// main actor and expose one shared state so every button stays responsive and disabled.
    var isEmptyingTrash = false

    var hasFullDiskAccess: Bool = FileUtils.hasFullDiskAccess()

    var health: HealthReport = HealthReport(factors: [])

    func refreshHealth() {
        freeSpace = FileUtils.freeSpace()
        health = HealthMonitor.report(
            freeSpace: freeSpace,
            totalSpace: totalSpace,
            memoryPressure: stats.memoryPressure,
            cpuLoad: stats.cpuLoad,
            backgroundItems: state(.performance) == .done
                ? performanceGroups.reduce(0) { $0 + $1.items.count }
                : nil
        )
    }

    var freeSpace: Int64 = FileUtils.freeSpace()
    var totalSpace: Int64 = FileUtils.totalSpace()

    // MARK: - State helpers

    func state(_ s: Section) -> ScanState { states[s] ?? .idle }

    var currentState: ScanState { state(section) }

    var isScanning: Bool {
        if case .scanning = currentState { return true }
        return false
    }

    /// The tool currently mid-scan, if any. Only one runs at a time: scans are heavy on
    /// disk, and two at once make both slower and the numbers on screen untrustworthy.
    var scanningSection: Section? {
        states.first { if case .scanning = $0.value { return true }; return false }?.key
    }

    /// While a tool is scanning or showing what it found, the sidebar gets out of the way
    /// and the window belongs to that one tool. Back brings the sidebar, and the other
    /// tools, back.
    var isFocused: Bool {
        if section == .activity { return false }
        if completion != nil { return true }
        if case .idle = currentState { return false }
        return true
    }

    /// Switching tools, from anywhere. Ignored while a scan is in flight.
    func select(_ s: Section) {
        guard scanningSection == nil else { return }
        section = s
    }

    /// Groups shown by the current section, if it is a group-based one.
    var currentGroups: [ScanGroup] {
        get {
            switch section {
            case .smartCare:           return smartGroups
            case .cleanup:             return junkGroups
            case .largeFiles:          return clutterGroups
            case .duplicates:          return duplicateGroups
            case .performance:         return performanceGroups
            default:                   return []
            }
        }
        set {
            switch section {
            case .smartCare:           smartGroups = newValue
            case .cleanup:             junkGroups = newValue
            case .largeFiles:          clutterGroups = newValue
            case .duplicates:          duplicateGroups = newValue
            case .performance:         performanceGroups = newValue
            default: break
            }
        }
    }

    var selectedTotal: Int64 {
        switch section {
        case .spaceLens:
            return spaceNodes.filter(\.selected).reduce(0) { $0 + $1.size }
        case .applications:
            return apps.filter { selectedApps.contains($0.id) }.reduce(0) { $0 + $1.totalSize }
        default:
            return currentGroups.reduce(0) { $0 + $1.selectedTotal }
        }
    }

    var foundTotal: Int64 {
        switch section {
        case .applications: return apps.reduce(0) { $0 + $1.totalSize }
        case .spaceLens:    return spaceNodes.reduce(0) { $0 + $1.size }
        default:            return currentGroups.reduce(0) { $0 + $1.total }
        }
    }

    var selectedApps: Set<UUID> = []

    /// What will actually happen to the current selection, so the confirmation can say so
    /// instead of promising the Trash for things that are about to be erased outright.
    enum RemovalKind { case trash, permanent, mixed, disable }

    var removalKind: RemovalKind {
        if section == .performance { return .disable }
        if section == .applications { return .trash }

        let selected = currentGroups.flatMap { $0.items }.filter(\.selected)
        guard !selected.isEmpty else { return .trash }

        let permanent = selected.filter(\.permanentDelete).count
        if permanent == 0 { return .trash }
        if permanent == selected.count { return .permanent }
        return .mixed
    }

    var permanentSelectedTotal: Int64 {
        currentGroups.flatMap { $0.items }
            .filter { $0.selected && $0.permanentDelete }
            .reduce(0) { $0 + $1.size }
    }

    /// Login items weigh nothing on disk, so the Clean button keys off count, not bytes.
    var selectedCount: Int {
        switch section {
        case .spaceLens:    return spaceNodes.filter(\.selected).count
        case .applications: return selectedApps.count
        default:            return currentGroups.reduce(0) { $0 + $1.items.filter(\.selected).count }
        }
    }

    // MARK: - Scanning

    func scan() {
        let target = section
        guard target != .activity else { return }
        // One at a time. A second scan started elsewhere would fight this one for the disk.
        guard scanningSection == nil || scanningSection == target else { return }
        let generation = UUID()
        scanGeneration[target] = generation
        completion = nil
        Sound.scanStart()
        states[target] = .scanning(ScanTick(label: "Getting started", fraction: 0))

        Task {
            // Smart Care runs three scans back to back, so each one owns a slice of the bar.
            func report(_ start: Double = 0, _ span: Double = 1) -> ProgressReport {
                { [weak self] label, fraction in
                    Task { @MainActor in
                        guard let self, case .scanning = self.state(target) else { return }
                        let overall = fraction < 0 ? -1 : start + fraction * span
                        self.states[target] = .scanning(ScanTick(label: label, fraction: overall))
                    }
                }
            }

            switch target {
            case .cleanup:
                junkGroups = await JunkScanner.scan(progress: report(0.0, 0.7))
                junkGroups += await OrphanScanner.scan(progress: report(0.7, 0.3))

            case .smartCare:
                // One pass over everything. Each scanner owns a slice of the progress bar,
                // sized roughly by how long it actually takes.
                junkGroups = await JunkScanner.scan(progress: report(0.00, 0.18))
                junkGroups += await OrphanScanner.scan(progress: report(0.18, 0.10))
                performanceGroups = await PerformanceScanner.scan(progress: report(0.28, 0.06))
                apps = await AppScanner.scan(progress: report(0.34, 0.18))
                duplicateGroups = await DuplicateScanner.scan(progress: report(0.52, 0.26))
                clutterGroups = await ClutterScanner.scan(progress: report(0.78, 0.22))

                // Junk first because it is what people act on. Duplicates and startup items
                // arrive unticked here: in a combined scan the Clean button has a much wider
                // blast radius, and nothing should be removed that the user has not scrolled
                // down and looked at. Their own sections still pre-select as before.
                smartGroups = junkGroups + performanceGroups + duplicateGroups.map { group in
                    var copy = group
                    for index in copy.items.indices { copy.items[index].selected = false }
                    copy.expanded = false
                    return copy
                }

                states[.cleanup] = .done
                states[.performance] = .done
                states[.applications] = .done
                states[.duplicates] = .done
                states[.largeFiles] = .done

            case .applications:
                apps = await AppScanner.scan(progress: report())

            case .largeFiles:
                clutterGroups = await ClutterScanner.scan(progress: report())

            case .duplicates:
                duplicateGroups = await DuplicateScanner.scan(progress: report())

            case .performance:
                performanceGroups = await PerformanceScanner.scan(progress: report())

            case .spaceLens:
                spaceNodes = await SpaceLensScanner.scan(spacePath.last ?? FileUtils.home, progress: report())

            case .activity:
                break
            }

            guard scanGeneration[target] == generation,
                  case .scanning = state(target) else { return }
            refreshDiskNumbers()
            Sound.scanComplete()
            states[target] = .done
        }
    }

    /// Returns to the selected tool's opening screen. Results stay cached so Back is instant,
    /// but a scan still in flight is invalidated and cannot pop the results view back open.
    func returnToSectionHome() {
        scanGeneration[section] = UUID()
        states[section] = .idle
        completion = nil
        selectedApps.removeAll()
        if section == .spaceLens {
            spacePath = [FileUtils.home]
            spaceNodes = []
        }
    }

    func rescanCurrentSection() {
        scanGeneration[section] = UUID()
        states[section] = .idle
        selectedApps.removeAll()
        scan()
    }

    // MARK: - Space Lens navigation

    func descend(into node: SpaceNode) {
        guard node.isDirectory else { return }
        spacePath.append(node.url)
        spaceNodes = []
        scan()
    }

    func ascend(to index: Int) {
        guard index < spacePath.count - 1 else { return }
        spacePath = Array(spacePath.prefix(index + 1))
        spaceNodes = []
        scan()
    }

    // MARK: - Selection

    func toggleSpaceNode(_ id: UUID) {
        guard let index = spaceNodes.firstIndex(where: { $0.id == id }),
              !SafetyList.isProtected(spaceNodes[index].url) else { return }
        spaceNodes[index].selected.toggle()
    }

    func toggleGroup(_ groupID: UUID, on: Bool) {
        var groups = currentGroups
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        for i in groups[gi].items.indices {
            groups[gi].items[i].selected = on
        }
        currentGroups = groups
    }

    func toggleItem(_ groupID: UUID, _ itemID: UUID) {
        var groups = currentGroups
        guard let gi = groups.firstIndex(where: { $0.id == groupID }),
              let ii = groups[gi].items.firstIndex(where: { $0.id == itemID }) else { return }
        groups[gi].items[ii].selected.toggle()
        currentGroups = groups
    }

    func toggleExpanded(_ groupID: UUID) {
        var groups = currentGroups
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[gi].expanded.toggle()
        currentGroups = groups
    }

    // MARK: - Cleaning

    /// Everything goes to the Trash except the Trash itself, so mistakes stay recoverable.
    /// Removes a single path the way the user has asked for: to the Trash by default, or
    /// permanently when they have opted in. Items already in the Trash are always erased,
    /// since there is nowhere further for them to go.
    private func remove(_ url: URL, alreadyInTrash: Bool) -> Bool {
        (alreadyInTrash || deletePermanently)
            ? FileUtils.deleteOutright(url)
            : FileUtils.moveToTrash(url)
    }

    func clean() {
        var freed: Int64 = 0
        var removed = 0
        var blocked = 0
        var trashed: Int64 = 0
        let freeBefore = freeSpace
        var verb = "Cleaned up"
        var detail = ""

        if section == .spaceLens {
            for node in spaceNodes where node.selected {
                guard !SafetyList.isProtected(node.url) else { blocked += 1; continue }
                // The displayed size may have been cut short by the scan's 45 second budget,
                // so measure properly now that the user has committed to removing it.
                let size = FileUtils.size(of: node.url)
                if remove(node.url, alreadyInTrash: false) {
                    freed += size
                    if !deletePermanently { trashed += size }
                    removed += 1
                }
            }
            spaceNodes.removeAll(where: \.selected)
            detail = "\(removed) item\(removed == 1 ? "" : "s") from \(spacePath.last?.lastPathComponent ?? "this folder")."
        } else if section == .applications {
            verb = "Uninstalled"
            var leftoverCount = 0
            for app in apps where selectedApps.contains(app.id) {
                guard !SafetyList.isProtected(app.url) else { blocked += 1; continue }

                // A running app rewrites its preferences and caches as it exits, so removing
                // its files first just means they reappear moments later.
                AppScanner.quitIfRunning(app.url)

                var ok = remove(app.url, alreadyInTrash: false)
                for leftover in app.leftovers where !SafetyList.isProtected(leftover) {
                    if remove(leftover, alreadyInTrash: false) { leftoverCount += 1; ok = true }
                }
                if ok {
                    freed += app.totalSize
                    if !deletePermanently { trashed += app.totalSize }
                    removed += 1
                }
            }
            detail = leftoverCount > 0
                ? "\(removed) app\(removed == 1 ? "" : "s") and \(leftoverCount) leftover file\(leftoverCount == 1 ? "" : "s") they had scattered around your Library."
                : "\(removed) app\(removed == 1 ? "" : "s") removed."
            apps.removeAll { selectedApps.contains($0.id) }
            selectedApps.removeAll()
        } else {
            var groups = currentGroups
            for gi in groups.indices {
                var survivors: [ScanItem] = []
                for item in groups[gi].items {
                    guard item.selected else { survivors.append(item); continue }

                    // Login items are registrations, not files. Their marker URL is not a real
                    // path, so it must be handled before the safety check treats it as one.
                    if item.url.path.hasPrefix("/loginitem/") {
                        PerformanceScanner.removeLoginItem(named: item.name)
                        removed += 1
                        continue
                    }

                    // Checked again here on purpose: a rule added later must not be able
                    // to route around the safety list by skipping the scan-time filter.
                    if SafetyList.isProtected(item.url) {
                        survivors.append(item)
                        blocked += 1
                        continue
                    }

                    if item.url.path.contains("/LaunchAgents/") {
                        PerformanceScanner.unloadAgent(at: item.url)
                    }

                    // A row can stand for several paths. Measure each one as it goes rather
                    // than crediting the row's total, or a path skipped by the safety list
                    // still gets counted as space recovered.
                    var actuallyFreed: Int64 = 0
                    var anyRemoved = false

                    for target in [item.url] + item.extraURLs {
                        guard !SafetyList.isProtected(target) else { blocked += 1; continue }
                        let size = FileUtils.size(of: target, deadline: Date().addingTimeInterval(3))
                        let gone = remove(target, alreadyInTrash: item.permanentDelete)
                        if gone {
                            actuallyFreed += size
                            anyRemoved = true
                        }
                    }

                    if anyRemoved {
                        freed += actuallyFreed
                        removed += 1
                        if !item.permanentDelete && !deletePermanently { trashed += actuallyFreed }
                    } else {
                        survivors.append(item)
                    }
                }
                groups[gi].items = survivors
            }
            groups.removeAll { $0.items.isEmpty }
            currentGroups = groups
            detail = "\(removed) item\(removed == 1 ? "" : "s") your Mac was keeping for no good reason."
                + (blocked > 0 ? " \(blocked) protected item\(blocked == 1 ? " was" : "s were") left alone." : "")
        }

        refreshDiskNumbers()
        activity.add(bytes: freed, items: removed, kind: activityKind)
        if removed > 0 { Sound.cleanComplete() }
        invalidateOtherSections()

        completion = CleanupSummary(
            freed: freed,
            itemCount: removed,
            freeBefore: freeBefore,
            freeAfter: freeSpace,
            verb: verb,
            detail: detail,
            pendingInTrash: trashed
        )
    }

    /// Which bucket this clean counts toward in My Activity.
    private var activityKind: String {
        switch section {
        case .applications: return "Applications"
        case .largeFiles, .duplicates, .spaceLens: return "Personal Files"
        case .performance:  return "Startup Items"
        default:            return "System Junk"
        }
    }

    func runMaintenance(at index: Int) {
        guard maintenance.indices.contains(index) else { return }
        maintenance[index].running = true
        let task = maintenance[index]

        Task {
            let ok = await Task.detached(priority: .userInitiated) {
                PerformanceScanner.run(task)
            }.value
            maintenance[index].running = false
            maintenance[index].finished = ok
            if ok { Sound.removed() } else { Sound.failed() }
        }
    }

    /// Uninstall, optionally also removing the app's system-level files. Those need an admin
    /// password, so they are a deliberate second choice rather than something that happens
    /// silently on every uninstall.
    func uninstallApps(includingSystemFiles: Bool) {
        let identifiers = apps
            .filter { selectedApps.contains($0.id) }
            .compactMap(\.bundleID)
            .filter(PrivilegedHelper.isPlausibleIdentifier)

        clean()

        guard includingSystemFiles, !identifiers.isEmpty else { return }
        Task {
            do {
                let traces = try await PrivilegedHelper.appTraces(bundleIDs: identifiers)
                guard !traces.isEmpty else { return }
                try await PrivilegedHelper.cleanAppTraces(bundleIDs: identifiers)

                let extra = traces.reduce(0) { $0 + $1.bytes }
                refreshDiskNumbers()
                if var summary = completion {
                    summary.freed += extra
                    summary.detail += " Also removed \(traces.count) system-level file\(traces.count == 1 ? "" : "s")."
                    summary.freeAfter = freeSpace
                    completion = summary
                }
                activity.add(bytes: extra, items: traces.count, kind: "Applications")
            } catch {
                // Cancelling the password box is a normal outcome; the app-level uninstall
                // already succeeded, so there is nothing to undo or report.
            }
        }
    }

    /// Space Lens uses the same complete-uninstall pipeline instead of treating an app bundle
    /// like an ordinary folder. This avoids leaving preferences, caches and helpers behind.
    func openUninstaller(for appURL: URL) {
        section = .applications
        completion = nil

        if let match = apps.first(where: {
            $0.url.standardizedFileURL == appURL.standardizedFileURL
        }) {
            selectedApps = [match.id]
            states[.applications] = .done
            return
        }

        states[.applications] = .scanning(ScanTick(label: "Finding app files", fraction: 0))
        let generation = UUID()
        scanGeneration[.applications] = generation
        Task {
            let found = await AppScanner.scan { [weak self] label, fraction in
                Task { @MainActor in
                    guard let self, self.scanGeneration[.applications] == generation else { return }
                    self.states[.applications] = .scanning(ScanTick(label: label, fraction: fraction))
                }
            }
            guard scanGeneration[.applications] == generation else { return }
            apps = found
            if let match = apps.first(where: {
                $0.url.standardizedFileURL == appURL.standardizedFileURL
            }) {
                selectedApps = [match.id]
            }
            states[.applications] = .done
        }
    }

    /// True when the selection would remove every copy in at least one duplicate set.
    ///
    /// Scoped by whether the group actually is a duplicate set, not by which section is on
    /// screen. Smart Care shows junk groups alongside duplicates, and a fully ticked cache
    /// group is the normal, safe case rather than something to warn about.
    var deletesEveryCopyOfDuplicate: Bool {
        currentGroups.contains { group in
            group.items.count > 1
                && group.items.contains(where: \.isKeeper)
                && group.items.allSatisfy(\.selected)
        }
    }

    /// Throws away every other section's cached results after something is removed.
    ///
    /// Sections overlap: a file counted under Duplicates may also appear in My Clutter, and an
    /// app's caches show up in Cleanup as well. Once anything is deleted the other lists are
    /// describing a disk that no longer exists, and nobody should have to know to press Rescan
    /// to find that out. The section that just cleaned keeps its own results, since it has
    /// already removed what it took.
    private func invalidateOtherSections(except kept: Section? = nil) {
        let survivor = kept ?? section
        for target in Section.scanSections where target != survivor {
            // Bump the generation so a scan still running cannot land stale results later.
            scanGeneration[target] = UUID()
            states[target] = .idle
        }

        if survivor != .applications { apps = [] }
        if survivor != .duplicates { duplicateGroups = [] }
        if survivor != .largeFiles { clutterGroups = [] }
        if survivor != .cleanup { junkGroups = [] }
        if survivor != .performance { performanceGroups = [] }
        if survivor != .smartCare { smartGroups = [] }
        if survivor != .spaceLens {
            spaceNodes = []
            spacePath = [FileUtils.home]
        }
        selectedApps.removeAll()
    }

    /// Used by the finish screen so the reclaimed space becomes real.
    func emptyTrash() {
        guard !isEmptyingTrash else { return }
        isEmptyingTrash = true

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                let freed = FileUtils.emptyTrash()
                let trash = FileUtils.home.appending(path: ".Trash")
                let remaining = FileUtils.size(of: trash)
                return (freed: freed, remaining: remaining)
            }.value

            isEmptyingTrash = false
            refreshDiskNumbers()
            if result.freed > 0 { Sound.removed() }
            invalidateOtherSections()
            if var summary = completion {
                summary.pendingInTrash = result.remaining
                summary.freeAfter = freeSpace
                completion = summary
            }
            if result.freed > 0 {
                activity.add(bytes: result.freed, items: 0, kind: "System Junk")
            }
        }
    }

    func refreshDiskNumbers() {
        hasFullDiskAccess = FileUtils.hasFullDiskAccess()
        totalSpace = FileUtils.totalSpace()
        stats.sample()   // sampling triggers refreshHealth, which re-reads free space
    }
}
