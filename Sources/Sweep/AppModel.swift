import Foundation
import AppKit
import Observation

@Observable
@MainActor
final class AppModel {
    var section: Section = .smartCare {
        didSet {
            // The finish screen belongs to the section that did the cleaning. Without this it
            // follows the user into every other tool, hiding whatever is actually there.
            guard oldValue != section else { return }
            cancelCacheReview()
            completion = nil
        }
    }

    let activity = ActivityStore()
    let healthHistory = HealthHistory()
    let memory = MemoryMonitor()
    let stats = SystemStats()
    let updater = UpdateChecker()
    let storage = StorageOverview()

    /// Shown once, the first time Sweep is opened.
    private(set) var isFirstLaunch = !UserDefaults.standard.bool(forKey: "sweep.onboarded")
    var showingPermissions = false

    func finishOnboarding() {
        UserDefaults.standard.set(true, forKey: "sweep.onboarded")
        showingPermissions = false
        isFirstLaunch = false
    }

    /// The heavy readings (network, top process, ping, Trash, free space) spawn processes or
    /// go through CacheDelete, and exist only to be looked at, so they run only while one of
    /// Sweep's windows is genuinely visible. CPU and memory keep ticking slowly regardless,
    /// because health scoring judges them over an unbroken minute. Low-storage alerts also
    /// read free space at most once every ten minutes while hidden, and the hourly health
    /// score reads it once just before saving.
    ///
    /// "Visible" is read from the windows themselves rather than counted from view
    /// appear/disappear calls: a window that exists but is hidden, minimized, fully covered,
    /// or behind a locked screen still counts as appeared, and a missed disappear would leave
    /// sampling at full rate forever. Occlusion state answers the question actually being
    /// asked — can anyone see this.
    private var windowObservers: [NSObjectProtocol] = []

    func surfaceAppeared() { scheduleForegroundCheck() }
    func surfaceDisappeared() { scheduleForegroundCheck() }

    private func observeWindowVisibility() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
            NSApplication.didHideNotification,
            NSApplication.didUnhideNotification,
        ]
        windowObservers = names.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleForegroundCheck() }
            }
        }
    }

    /// Deferred a turn of the run loop: a closing window is still visible while its
    /// will-close notification is being delivered.
    private func scheduleForegroundCheck() {
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { self?.updateForeground() }
        }
    }

    private func updateForeground() {
        let showing = NSApp.windows.contains { window in
            window !== LowStorageAlertPanel.shared.panel
                && window.isVisible && window.occlusionState.contains(.visible)
        }
        stats.setForeground(showing)
        memory.isForeground = showing
    }

    func reopenPermissions() {
        hasFullDiskAccess = FileUtils.hasFullDiskAccess()
        showingPermissions = true
    }

    init() {
        showingPermissions = isFirstLaunch
        Sound.discardRetiredPreferences()
        // Wired here rather than from the main window: Sweep runs from the menu bar with no
        // window open, and the alert's Quit button was dead until that window had appeared.
        MemoryAlertPanel.shared.monitor = memory
        loadMachineName()
        // Health depends on live CPU and memory, so a light sample runs for the whole session
        // rather than only while a particular view happens to be on screen.
        stats.onSample = { [weak self] in self?.refreshHealth() }
        Task { await healthHistory.load() }
        updater.canInstall = { [weak self] in
            guard let self else { return false }
            return !self.installingAppUpdate && !self.isCleaning && !self.isEmptyingTrash && self.restoringEntry == nil && self.scanningSection == nil && !self.activity.isLoading
        }
        stats.start()
        observeWindowVisibility()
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
        Task {
            await memory.refreshNow()
            guard let worst = memory.hogs.first else { return }
            MemoryAlertPanel.shared.show(hog: worst, manual: true)
        }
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
    var systemSelection = SystemJunkSelection()

    var systemJunkTotal: Int64 {
        systemJunk.filter { systemSelection.keys.contains($0.key) }.reduce(0) { $0 + $1.bytes }
    }

    /// Whether Clean in Cleanup and Smart Care also clears system junk. It rides along with
    /// the main Clean so there is one button and one password prompt, at the moment of
    /// cleaning, rather than a separate check and a separate clean further down the page.
    var includeSystemJunk: Bool = UserDefaults.standard.bool(forKey: "sweep.includeSystemJunk") {
        didSet { UserDefaults.standard.set(includeSystemJunk, forKey: "sweep.includeSystemJunk") }
    }

    var systemJunkCleanKeys: [String] { systemSelection.keys.sorted() }

    var cleansSystemJunk: Bool {
        guard offersSystemJunk, includeSystemJunk else { return false }
        if case .working = systemJunkStatus { return false }
        return !systemJunkCleanKeys.isEmpty
    }

    func measureSystemJunk() {
        systemJunkStatus = .working
        Task {
            do {
                systemJunk = try await PrivilegedHelper.measure()
                systemSelection.refresh(available: Set(systemJunk.map(\.key)))
                systemJunkStatus = .ready
            } catch PrivilegedHelper.Failure.cancelled {
                systemJunkStatus = .cancelled
            } catch {
                Sound.failed()
                systemJunkStatus = .failed(String(describing: error))
            }
        }
    }

    var apps: [AppEntry] = []
    var spaceNodes: [SpaceNode] = []
    var spacePath: [URL] = [FileUtils.home]
    var spaceTimeline: SpaceGrowth.Timeline?
    /// Marked for removal, keyed by path. Kept apart from `spaceNodes` so marks survive
    /// moving between folders; they used to vanish silently the moment you opened one.
    var spaceMarked: [URL: SpaceNode] = [:]
    /// Set while a folder is being measured in place. Opening a folder used to throw the
    /// whole pane back to the scan screen; now only the map waits.
    var spaceLoading: ScanTick?
    /// Every folder the scan has listed, so moving around the map needs no further measuring.
    @ObservationIgnored private var spaceCache: [URL: [SpaceNode]] = [:]

    private func cacheSpace(_ tree: SpaceLensScanner.Tree, at url: URL) {
        let incoming = tree.index.values.reduce(tree.nodes.count) { $0 + $1.count }
        if spaceCache.values.reduce(incoming, { $0 + $1.count }) > SpaceLensScanner.indexedNodeLimit * 2 { spaceCache = [:] }
        spaceCache.merge(tree.index) { _, new in new }
        spaceCache[url] = tree.nodes
    }
    @ObservationIgnored private var spaceLoadTask: Task<Void, Never>?

    var states: [Section: ScanState] = [:] {
        didSet { if scanningSection != nil { LowStorageAlertPanel.shared.close() } }
    }
    /// Invalidates late results when the user leaves a scan or starts another one.
    private var scanGeneration: [Section: UUID] = [:]

    /// Set when a clean finishes, which swaps the whole pane for the finish screen.
    var completion: CleanupSummary? = nil {
        didSet {
            undoEntries = []
            undoNote = nil
        }
    }
    private(set) var undoEntries: [CleanupEntry] = []
    private(set) var undoNote: String?
    /// Trash deletion can take minutes when it contains many small files. Keep it off the
    /// main actor and expose one shared state so every button stays responsive and disabled.
    var isEmptyingTrash = false
    var isCleaning = false {
        didSet { if isCleaning { LowStorageAlertPanel.shared.close() } }
    }
    /// The tool whose results are being cleaned, which is what the working screen takes over
    /// for. Nil for the Trash: emptying it shows its own progress where it was started, and
    /// should not replace whatever tool happens to be open.
    var cleaningSection: Section?
    var cleanupFailures: [CleanupFailure] = []
    var cleanupProgress = CleanupProgress()
    var cleanupStop: ScanWork.Cancellation?
    var cleanupStopRequested = false
    var keepAppSettings = false
    var restoringEntry: UUID?
    var restoreMessage: String?
    var remainingAppFiles: [ScanGroup] = []
    private var scanTask: Task<Void, Never>?

    var hasFullDiskAccess: Bool = FileUtils.hasFullDiskAccess()
    /// Whether anything is showing above the page, so titles know how much room to leave.
    var hasBanner: Bool { updater.hasBanner || !hasFullDiskAccess }

    private var healthTrend = HealthTrend()
    var healthAssessment = HealthAssessment()
    var health: HealthReport = HealthReport(factors: [])

    func refreshHealth() {
        if !scanDates.isEmpty && !AppDelegate.hasVisibleMainWindow() { expireScans() }
        refreshFreeSpace()
        let assessment = healthTrend.record(cpu: stats.liveCPU, memory: stats.liveMemory,
                                            pressure: HealthMonitor.memoryPressureLevel().value,
                                            swap: HealthMonitor.swapUsed())
        // Pressure has held for the last minute: nudge, whether or not a window is open.
        if !assessment.warmingUp && assessment.pressureAverage >= 0.5 {
            memory.considerPressureWarning()
        }

        let date = Date()
        // Hidden, keep the one-minute readings unbroken and save one score an hour without
        // publishing a report. The assessment is only republished when its verdict changes.
        guard stats.isForeground else {
            let quiet = HealthAssessment(sustainedCPU: assessment.sustainedCPU,
                                         memoryStrained: assessment.memoryStrained,
                                         cpuAverage: 0, warmingUp: assessment.warmingUp)
            let shown = HealthAssessment(sustainedCPU: healthAssessment.sustainedCPU,
                                         memoryStrained: healthAssessment.memoryStrained,
                                         cpuAverage: 0, warmingUp: healthAssessment.warmingUp)
            if quiet != shown { healthAssessment = assessment }
            if !readingFreeSpace, healthHistory.needsRecord(at: date) {
                // The alert's read can be ten minutes old, and with the alert off there is none,
                // so the saved score waits for a read of its own.
                refreshFreeSpace(force: true) { [weak self] in
                    guard let self, self.totalSpace > 0 else { return }
                    let report = HealthMonitor.report(
                        freeSpace: self.freeSpace, totalSpace: self.totalSpace,
                        memoryPressure: self.stats.liveMemory, cpuLoad: self.stats.liveCPU,
                        assessment: assessment,
                        backgroundItems: self.state(.performance) == .done
                            ? self.performanceGroups.reduce(0) { $0 + $1.items.count } : nil,
                        refreshSmart: false
                    )
                    Task { await self.healthHistory.record(score: report.score, at: date) }
                }
            }
            return
        }

        healthAssessment = assessment
        health = HealthMonitor.report(
            freeSpace: freeSpace,
            totalSpace: totalSpace,
            memoryPressure: stats.memoryPressure,
            cpuLoad: stats.cpuLoad,
            assessment: assessment,
            backgroundItems: state(.performance) == .done
                ? performanceGroups.reduce(0) { $0 + $1.items.count }
                : nil
        )
        if totalSpace > 0, healthHistory.needsRecord(at: date) {
            let score = health.score
            Task { await healthHistory.record(score: score, at: date) }
        }
        healthHistory.publish()
    }

    var freeSpace: Int64 = 0
    var totalSpace: Int64 = 0
    @ObservationIgnored private var lastFreeSpaceRead: TimeInterval?
    @ObservationIgnored private var readingFreeSpace = false
    @ObservationIgnored private var needsDiskRefresh = false

    var lowStorageSelection = LowStorageAlert.selection(UserDefaults.standard.object(forKey: "sweep.storage.limitGB") as? Int) {
        didSet {
            UserDefaults.standard.set(lowStorageSelection, forKey: "sweep.storage.limitGB")
            if lowStorageSelection != oldValue {
                // A new limit starts fresh: alert the next time space is below it.
                storageRecovered = false
                lastStorageAlert = nil
                UserDefaults.standard.removeObject(forKey: "sweep.storage.lastAlert")
                LowStorageAlertPanel.shared.close()
            }
        }
    }
    // Bounded to one alert date and one threshold in defaults; recovery and polling stay in memory.
    @ObservationIgnored private var lastStorageAlert = UserDefaults.standard.object(forKey: "sweep.storage.lastAlert") as? Date
    @ObservationIgnored private var storageRecovered = false

    var storageAlertBusy: Bool {
        scanningSection != nil || isCleaning || isEmptyingTrash || restoringEntry != nil
            || spaceLoading != nil || systemJunkStatus == .working || updater.isInstalling || installingAppUpdate
    }

    private func refreshFreeSpace(force: Bool = false, then done: (() -> Void)? = nil) {
        let now = ProcessInfo.processInfo.systemUptime
        guard force ? !readingFreeSpace : LowStorageAlert.shouldRead(isForeground: stats.isForeground,
            enabled: lowStorageSelection != 0, isReading: readingFreeSpace,
            lastRead: lastFreeSpaceRead, now: now) else { return }
        lastFreeSpaceRead = now
        readingFreeSpace = true
        // CacheDelete can be slow. Share one read with health, with no extra timer or disk walk.
        Task {
            let reading = await Task.detached(priority: .utility) {
                let values = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [
                    .volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey
                ])
                return (free: values?.volumeAvailableCapacityForImportantUsage,
                        total: values?.volumeTotalCapacity)
            }.value
            readingFreeSpace = false
            // A clean or restore may have completed during this read. Coalesce
            // repeated refreshes and pass the health callback to the fresh read.
            if needsDiskRefresh {
                needsDiskRefresh = false
                refreshFreeSpace(force: true, then: done)
                return
            }
            if let total = reading.total, totalSpace != Int64(total) { totalSpace = Int64(total) }
            guard let free = reading.free, free >= 0 else { return }
            if freeSpace != free { freeSpace = free }
            done?()
            let date = Date()
            let decision = LowStorageAlert.decision(freeSpace: free, selection: lowStorageSelection, totalSpace: totalSpace,
                recovered: storageRecovered, lastAlert: lastStorageAlert, now: date,
                isBusy: storageAlertBusy)
            if decision.show {
                guard LowStorageAlertPanel.shared.show(freeSpace: free) else { return }
                lastStorageAlert = date
                UserDefaults.standard.set(date, forKey: "sweep.storage.lastAlert")
            }
            storageRecovered = decision.recovered
        }
    }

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
        if cleaningSection != nil { return true }
        if section == .activity { return false }
        if completion != nil { return true }
        if case .idle = currentState { return false }
        return true
    }

    @ObservationIgnored private var scanDates: [Section: Date] = [:]

    private func finishScan(_ tool: Section, at date: Date) {
        scanDates[tool] = date
        states[tool] = .done
    }

    // Leave an open review alone. Check its age when returning to the window or a tool.
    func expireScans(now: Date = Date()) {
        guard !storageAlertBusy, pendingCacheReview == nil else { return }
        for (tool, date) in scanDates where now.timeIntervalSince(date) >= 30 * 60 {
            scanDates[tool] = nil
            scanGeneration[tool] = UUID()
            states[tool] = .idle
            switch tool {
            case .smartCare: smartGroups = []
            case .cleanup: junkGroups = []
            case .performance: performanceGroups = []
            case .applications:
                apps = []
                selectedApps.removeAll()
            case .duplicates: duplicateGroups = []
            case .largeFiles: clutterGroups = []
            case .spaceLens: resetSpaceLens()
            case .activity: break
            }
        }
    }

    /// Switching tools, from anywhere. Ignored while a scan is in flight.
    func select(_ s: Section) {
        guard scanningSection == nil, !isCleaning else { return }
        expireScans()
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
            return spaceMarked.values.reduce(0) { $0 + $1.size }
        case .applications:
            return apps.reduce(into: Int64(0)) { total, app in
                if selectedApps.contains(app.id) {
                    total += app.totalSize - (keepAppSettings ? app.settingsSize : 0)
                }
            }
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
    private(set) var installingAppUpdate = false

    func installAppUpdate(_ offer: AppUpdates.Offer) async throws {
        guard section == .applications, scanningSection == nil, !isCleaning, !isEmptyingTrash,
              restoringEntry == nil, !updater.isInstalling, !installingAppUpdate, selectedApps.isEmpty
        else { throw AppUpdates.Failure.changed }
        let inventory = apps
        installingAppUpdate = true
        defer { installingAppUpdate = false }
        try await Task.detached(priority: .userInitiated) {
            try AppUpdates.install(offer, apps: inventory)
        }.value
    }

    func finishAppUpdates() {
        invalidateOtherSections(except: .activity)
        if section == .applications { scan() }
    }

    /// What will actually happen to the current selection, so the confirmation can say so
    /// instead of promising the Trash for things that are about to be erased outright.
    enum RemovalKind { case trash, permanent, mixed, disable }

    var removalKind: RemovalKind {
        if section == .performance { return .disable }
        if section == .applications { return .trash }

        var hasPermanent = false
        var hasTrash = false
        for group in currentGroups {
            for item in group.items where item.selected {
                if item.permanentDelete { hasPermanent = true } else { hasTrash = true }
                if hasPermanent && hasTrash { return .mixed }
            }
        }
        return hasPermanent ? .permanent : .trash
    }

    var permanentSelectedTotal: Int64 {
        currentGroups.reduce(into: Int64(0)) { total, group in
            for item in group.items where item.selected && item.permanentDelete {
                total += item.size
            }
        }
    }

    /// Login items weigh nothing on disk, so the Clean button keys off count, not bytes.
    var selectedCount: Int {
        switch section {
        case .spaceLens:    return spaceMarked.count
        case .applications: return selectedApps.count
        default:            return currentGroups.reduce(0) { $0 + $1.items.lazy.filter(\.selected).count }
        }
    }

    // MARK: - Scanning

    var offersSystemJunk: Bool { section == .smartCare || section == .cleanup }

    func scan() {
        let target = section
        guard target != .activity, !isCleaning, restoringEntry == nil, !updater.isInstalling, !installingAppUpdate else { return }
        // One at a time. A second scan started elsewhere would fight this one for the disk.
        guard scanningSection == nil || scanningSection == target else { return }
        cancelCacheReview()
        let generation = UUID()
        scanGeneration[target] = generation
        completion = nil
        Sound.scanStart()
        states[target] = .scanning(ScanTick(label: "Getting started", fraction: 0))

        let previous = scanTask
        previous?.cancel()
        let directory = spacePath.last ?? FileUtils.home
        scanTask = Task { [self] in
            await previous?.value
            guard !Task.isCancelled, scanGeneration[target] == generation else { return }
            let feed = ScanWork.ProgressFeed<ScanTick>()
            let observer = feed.observe { [weak self] tick in
                guard let self, self.scanGeneration[target] == generation,
                      case .scanning = self.state(target) else { return }
                self.states[target] = .scanning(tick)
            }
            defer { feed.finish(); observer.cancel() }
            func report(_ start: Double = 0, _ span: Double = 1) -> ProgressReport {
                { label, fraction in
                    let overall = fraction < 0 ? -1 : start + fraction * span
                    feed.send(ScanTick(label: label, fraction: overall))
                }
            }

            switch target {
            case .cleanup:
                let found1 = await JunkScanner.scan(progress: report(0.0, 0.7))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                let found2 = await OrphanScanner.scan(progress: report(0.7, 0.3))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                junkGroups = ScanResults.unique(found1 + found2)

            case .smartCare:
                // Two streams at once: the Library-side scans one after another, and a single
                // walk of your own files for duplicates and large files alongside them. They
                // read different parts of the disk, so neither waits on the other.
                let split = SplitProgress(report(), streams: 2)
                let library = split.stream(0)
                async let homeFiles = HomeFilesScanner.scan(progress: split.stream(1))

                let found3 = await JunkScanner.scan(progress: SplitProgress.slice(library, 0.00, 0.45))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                let found4 = await OrphanScanner.scan(progress: SplitProgress.slice(library, 0.45, 0.25))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                let found5 = await PerformanceScanner.scan(progress: SplitProgress.slice(library, 0.70, 0.10))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                let found6 = await AppScanner.scan(progress: SplitProgress.slice(library, 0.80, 0.20))
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                let found7 = await homeFiles
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                // Publish together so cancelling Smart Care preserves previous results.
                apps = found6
                selectedApps.removeAll()
                junkGroups = selectionMemory.applying(to: ScanResults.unique(found3 + found4))
                duplicateGroups = selectionMemory.applying(to: found7.duplicates)
                clutterGroups = selectionMemory.applying(to: found7.clutter)
                performanceGroups = selectionMemory.applying(to: found5)
                smartGroups = ScanResults.smartCare(junk: junkGroups, startup: performanceGroups,
                                                    duplicates: duplicateGroups)

                let finished = Date()
                for tool in [Section.cleanup, .performance, .applications, .duplicates, .largeFiles] {
                    finishScan(tool, at: finished)
                }

            case .applications:
                let found9 = await AppScanner.scan(progress: report())
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                apps = found9
                selectedApps.removeAll()

            case .largeFiles:
                let found10 = await ClutterScanner.scan(progress: report())
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                clutterGroups = found10

            case .duplicates:
                let found11 = await DuplicateScanner.scan(progress: report())
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                duplicateGroups = found11

            case .performance:
                let found12 = await PerformanceScanner.scan(progress: report())
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                performanceGroups = found12

            case .spaceLens:
                let found13 = await SpaceLensScanner.scan(directory, progress: report())
                guard !Task.isCancelled, scanGeneration[target] == generation else { return }
                cacheSpace(found13, at: directory)
                spaceNodes = withMarks(found13.nodes)
                await recordSpaceGrowth(found13, at: directory)

            case .activity:
                break
            }

            guard scanGeneration[target] == generation,
                  case .scanning = state(target) else { return }
            if section == target && target != .smartCare && !currentGroups.isEmpty {
                currentGroups = selectionMemory.applying(to: currentGroups)
            }
            refreshDiskNumbers()
            Sound.scanComplete()
            finishScan(target, at: Date())
        }
    }

    /// Returns to the selected tool's opening screen. Results stay cached so Back is instant,
    /// but a scan still in flight is invalidated and cannot pop the results view back open.
    func returnToSectionHome() {
        guard !isCleaning else { return }
        cancelCacheReview()
        scanTask?.cancel()
        scanGeneration[section] = UUID()
        states[section] = .idle
        completion = nil
        selectedApps.removeAll()
        if section == .spaceLens {
            resetSpaceLens()
        }
    }

    func rescanCurrentSection() {
        guard !isCleaning else { return }
        scanTask?.cancel()
        if section == .spaceLens {
            // A rescan means the disk may have changed, so every folder measured so far is
            // suspect, not just the one on screen.
            spaceLoadTask?.cancel()
            spaceLoading = nil
            spaceCache = [:]
            // Marks hold the size and identity from before; cleaning from them would use stale
            // facts or refuse with no visible reason.
            spaceMarked = [:]
        }
        scanGeneration[section] = UUID()
        states[section] = .idle
        selectedApps.removeAll()
        scan()
    }

    func openStorage(_ entry: StorageOverview.Entry) {
        guard !isCleaning, scanningSection == nil else { return }
        if entry.id == .applications {
            section = .applications
        } else {
            section = .spaceLens
            resetSpaceLens()
            spacePath = [entry.folder]
        }
        scan()
    }

    // MARK: - Space Lens navigation

    func descend(into node: SpaceNode) {
        guard !isCleaning, node.isDirectory else { return }
        spacePath.append(node.url)
        loadSpaceFolder()
    }

    func descend(to folder: URL) {
        guard !isCleaning else { return }
        let path = SpaceGrowth.path(to: folder, home: FileUtils.home)
        guard !path.isEmpty else { return }
        spacePath = path
        loadSpaceFolder()
    }

    private func recordSpaceGrowth(_ tree: SpaceLensScanner.Tree, at directory: URL) async {
        guard directory.standardizedFileURL == FileUtils.home.standardizedFileURL else { return }
        let growth = await SpaceGrowth.timeline(tree)
        guard !Task.isCancelled else { return }
        spaceTimeline = growth
    }

    func ascend(to index: Int) {
        guard !isCleaning else { return }
        guard index < spacePath.count - 1 else { return }
        spacePath = Array(spacePath.prefix(index + 1))
        loadSpaceFolder()
    }

    /// Measures the current folder without leaving the results screen.
    private func loadSpaceFolder() {
        spaceLoadTask?.cancel()
        let directory = spacePath.last ?? FileUtils.home
        if let cached = spaceCache[directory] {
            spaceLoading = nil
            spaceNodes = withMarks(cached)
            return
        }
        spaceNodes = []
        spaceLoading = ScanTick(label: "Measuring " + directory.lastPathComponent)
        spaceLoadTask = Task { [weak self] in
            let tree = await SpaceLensScanner.scan(directory) { label, fraction in
                Task { @MainActor in
                    guard let self, self.spaceLoading != nil, self.spacePath.last == directory else { return }
                    self.spaceLoading = ScanTick(label: label, fraction: fraction)
                }
            }
            guard let self, !Task.isCancelled, self.spacePath.last == directory else { return }
            self.cacheSpace(tree, at: directory)
            self.spaceNodes = self.withMarks(tree.nodes)
            self.spaceLoading = nil
            await self.recordSpaceGrowth(tree, at: directory)
        }
    }

    private func withMarks(_ nodes: [SpaceNode]) -> [SpaceNode] {
        nodes.map { node in
            var copy = node
            copy.selected = spaceMarked[node.url] != nil
            return copy
        }
    }

    private func resetSpaceLens() {
        spaceLoadTask?.cancel()
        spaceLoading = nil
        spacePath = [FileUtils.home]
        spaceNodes = []
        spaceTimeline = nil
        spaceMarked = [:]
        spaceCache = [:]
    }

    /// The marked folder this path sits inside, if any. Marking both a folder and something
    /// inside it would count the inner item twice and try to remove it twice.
    func spaceMarkedAncestor(of url: URL) -> URL? {
        let path = url.standardizedFileURL.path
        return spaceMarked.keys.first { marked in
            let base = marked.standardizedFileURL.path
            return path != base && path.hasPrefix(base.hasSuffix("/") ? base : base + "/")
        }
    }

    // MARK: - Selection

    var selectionMemory = SelectionMemory()
    var pendingCacheReview: CacheReview?
    var cacheReviewNote: String?

    func cancelCacheReview() {
        pendingCacheReview = nil
        cacheReviewNote = nil
    }

    func excludeOpenCaches() {
        var groups = currentGroups
        guard groups.contains(where: \.isAppCache) else { return }
        if ScanResults.excludeOpenCaches(&groups, running: JunkScanner.runningApps()) {
            currentGroups = groups
        }
    }

    func rememberUnchecked(_ groupID: UUID, _ itemID: UUID) {
        var groups = currentGroups
        guard let gi = groups.firstIndex(where: { $0.id == groupID }),
              let ii = groups[gi].items.firstIndex(where: { $0.id == itemID }) else { return }
        groups[gi].items[ii].selected = false
        selectionMemory.record(groups[gi].items[ii], always: true)
        currentGroups = groups
    }

    func toggleSpaceNode(_ id: UUID) {
        guard let index = spaceNodes.firstIndex(where: { $0.id == id }) else { return }
        let node = spaceNodes[index]
        guard !SafetyList.isProtected(node.url), spaceMarkedAncestor(of: node.url) == nil else { return }
        if spaceMarked[node.url] != nil {
            spaceMarked[node.url] = nil
        } else {
            // Marking a folder absorbs anything already marked inside it.
            let base = node.url.standardizedFileURL.path + "/"
            for key in spaceMarked.keys where key.standardizedFileURL.path.hasPrefix(base) {
                spaceMarked[key] = nil
            }
            var marked = node
            marked.selected = true
            spaceMarked[node.url] = marked
        }
        spaceNodes = withMarks(spaceNodes)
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
        selectionMemory.record(groups[gi].items[ii])
        currentGroups = groups
    }

    func toggleExpanded(_ groupID: UUID) {
        var groups = currentGroups
        guard let gi = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[gi].expanded.toggle()
        currentGroups = groups
    }

    // MARK: - Cleaning

    func clean() {
        guard pendingCacheReview == nil, !offersSystemJunk || systemJunkStatus != .working else { return }
        guard !isCleaning, !isEmptyingTrash, restoringEntry == nil, !updater.isInstalling, !installingAppUpdate, !activity.isLoading, activity.persistenceError == nil, scanningSection == nil else { return }
        isCleaning = true
        cleaningSection = section
        cleanupFailures = []
        cleanupProgress = CleanupProgress()
        cleanupStopRequested = false
        let stop = ScanWork.Cancellation()
        cleanupStop = stop
        remainingAppFiles = []
        let target = section
        let kind = activityKind
        let systemKeys = cleansSystemJunk ? systemJunkCleanKeys : []
        let feed = ScanWork.ProgressFeed<CleanupProgress>()
        let request = CleanupWorker.Request(
            groups: target == .applications || target == .spaceLens ? [] : currentGroups,
            nodes: target == .spaceLens ? Array(spaceMarked.values) : [],
            apps: target == .applications ? apps : [],
            selectedApps: selectedApps,
            permanent: deletePermanently,
            keepSettings: keepAppSettings,
            stop: stop,
            progress: { feed.send($0) }
        )
        let pendingScan = scanTask
        pendingScan?.cancel()
        Task { [self] in
            await pendingScan?.value
            var work = request
            for app in work.apps where work.selectedApps.contains(app.id) && SafetyList.canUninstall(app.url) {
                if stop.isCancelled { break }
                cleanupProgress.name = "Waiting for " + app.name + " to quit"
                if !(await AppScanner.quitIfRunning(app.url)) { work.refusedApps.insert(app.id) }
            }
            let input = work
            let observer = feed.observe { [weak self] tick in
                guard let self, self.cleanupStop === stop else { return }
                self.cleanupProgress = tick
            }
            var result = await Task.detached(priority: .userInitiated) {
                CleanupWorker.run(input)
            }.value
            feed.finish()
            observer.cancel()
            switch target {
            case .applications:
                apps = result.apps
                selectedApps = selectedApps.intersection(Set(apps.map(\.id)))
                remainingAppFiles = result.groups
            case .spaceLens:
                // Sizes changed under every folder measured so far, including folders on
                // screen that held something marked further down, so the current folder is
                // measured again rather than patched.
                spaceMarked = [:]
                spaceCache = [:]
                loadSpaceFolder()
            default: currentGroups = result.groups
            }
            cleanupFailures = result.failures
            var extra: Int64 = 0
            if target == .applications && !stop.isCancelled && !result.uninstalledIDs.isEmpty {
                cleanupStop = nil
                cleanupProgress = CleanupProgress(name: "Removing system files")
                do {
                    let traces = try await PrivilegedHelper.appTraces(bundleIDs: result.uninstalledIDs, keepingSettings: request.keepSettings)
                    if !traces.isEmpty {
                        let entries = try await PrivilegedHelper.cleanAppTraces(bundleIDs: result.uninstalledIDs, keepingSettings: request.keepSettings)
                        extra = entries.filter { $0.status == .erased }.reduce(0) { $0 + $1.bytes }
                        result.entries += entries
                        let reported = Set(entries.map(\.originalPath))
                        result.entries += traces.filter { !reported.contains($0.path) }.map {
                            CleanupEntry(originalPath: $0.path, status: .skipped, message: "The helper did not confirm removal.")
                        }
                        let left = entries.filter { $0.status == .failed }.count + traces.filter { !reported.contains($0.path) }.count
                        if left > 0 {
                            cleanupFailures.append(CleanupFailure(reason: "Some system files could not be removed.", count: left))
                        }
                    }
                } catch PrivilegedHelper.Failure.cancelled {
                    cleanupFailures.append(CleanupFailure(reason: "The app was removed. Its system files were kept because the password prompt was cancelled.", count: 0))
                } catch {
                    cleanupFailures.append(CleanupFailure(reason: "System files could not be removed: " + String(describing: error), count: 0))
                }
            }
            if !systemKeys.isEmpty && !stop.isCancelled {
                // Last, so the password prompt comes after everything that needs none, and
                // cancelling it leaves the rest of the clean done rather than undone.
                cleanupStop = nil
                cleanupProgress = CleanupProgress(name: "Removing system junk")
                systemJunkStatus = .working
                do {
                    let entries = try await PrivilegedHelper.clean(keys: systemKeys)
                    let erased = entries.filter { $0.status == .erased }
                    extra += erased.reduce(0) { $0 + $1.bytes }
                    result.removed += erased.count
                    result.entries += entries
                    let left = entries.filter { $0.status == .failed }.count
                    if left > 0 {
                        cleanupFailures.append(CleanupFailure(reason: "Some system junk could not be removed.", count: left))
                        systemJunkStatus = .failed("Some system files were left in place. Check sizes again before retrying.")
                    } else {
                        systemJunk = []
                        systemSelection = SystemJunkSelection()
                        systemJunkStatus = .done
                    }
                } catch PrivilegedHelper.Failure.cancelled {
                    systemJunkStatus = .cancelled
                    cleanupFailures.append(CleanupFailure(reason: "System junk was left in place because the password prompt was cancelled.", advice: "Clean again and enter your password when asked.", count: 0))
                } catch {
                    systemJunkStatus = .failed(String(describing: error))
                    cleanupFailures.append(CleanupFailure(reason: "System junk could not be removed: " + String(describing: error), count: 0))
                }
            }
            refreshDiskNumbers()
            result.bytes += extra
            await activity.add(result, kind: kind)
            if let error = activity.persistenceError { cleanupFailures.append(CleanupFailure(reason: error, count: 0)) }
            if result.removed > 0 { Sound.cleanComplete() }
            let removedPaths = result.entries
                .filter { [.trashed, .erased, .disabled].contains($0.status) }
                .map(\.originalPath)
            pruneOtherSections(removed: ScanResults.Removed(removedPaths), except: target)
            completion = CleanupSummary(
                freed: result.bytes, itemCount: result.removed,
                verb: target == .applications ? "Uninstalled" : "Cleaned up",
                detail: (result.stopped ? "Stopped. " : "") + "\(result.removed) item\(result.removed == 1 ? "" : "s") removed."
                    + CleanupFailure.leftInPlace(cleanupFailures),
                pendingInTrash: result.trashed
            )
            undoEntries = result.entries.filter(\.canRestore)
            isCleaning = false
            cleaningSection = nil
            cleanupStop = nil
        }
    }

    var canStopCleanup: Bool { cleanupStop != nil }

    func stopCleanup() {
        cleanupStopRequested = true
        cleanupStop?.cancel()
    }

    func undoCleanup() {
        guard let first = undoEntries.first, restoringEntry == nil, !isCleaning,
              !isEmptyingTrash, !updater.isInstalling, !installingAppUpdate, scanningSection == nil else { return }
        restoringEntry = first.id
        let entries = undoEntries
        Task {
            let report = await Task.detached(priority: .userInitiated) {
                CleanupEntry.restoreBatch(entries)
            }.value
            await activity.recordRestore(report)
            if !report.restored.isEmpty {
                invalidateOtherSections(except: .activity)
                refreshDiskNumbers()
            }
            if undoEntries.first?.id == first.id {
                undoEntries.removeAll { report.restored.contains($0.id) || report.unavailable.contains($0.id) }
                let firstFailure = entries.first { report.failures[$0.id] != nil }
                let detail = firstFailure.flatMap { entry in
                    report.failures[entry.id].map { "\n\(entry.name) — \($0)" }
                } ?? ""
                undoNote = "Restored \(report.restored.count) of \(entries.count) items." + detail
                    + (report.failures.count > 1 ? "\nSee Cleanup History for all errors." : "")
                    + (activity.persistenceError.map { " " + $0 } ?? "")
            }
            restoringEntry = nil
        }
    }

    func restore(_ entry: CleanupEntry) {
        guard restoringEntry == nil, !isCleaning, !isEmptyingTrash, !updater.isInstalling, !installingAppUpdate else { return }
        restoringEntry = entry.id
        restoreMessage = nil
        Task {
            do {
                try await Task.detached(priority: .userInitiated) { try entry.restore() }.value
                await activity.markRestored(entry.id)
                restoreMessage = "\(entry.name) was restored."
                invalidateOtherSections(except: .activity)
                refreshDiskNumbers()
            } catch { restoreMessage = error.localizedDescription }
            restoringEntry = nil
        }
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

    /// Space Lens uses the same complete-uninstall pipeline instead of treating an app bundle
    /// like an ordinary folder. This avoids leaving preferences, caches and helpers behind.
    func openUninstaller(for appURL: URL) {
        guard !isCleaning, scanningSection == nil else { return }
        expireScans()
        section = .applications
        completion = nil
        if let match = apps.first(where: { $0.url.standardizedFileURL == appURL.standardizedFileURL }) {
            selectedApps = [match.id]
            states[.applications] = .done
            return
        }
        scan()
        let generation = scanGeneration[.applications]
        let pending = scanTask
        Task {
            await pending?.value
            guard scanGeneration[.applications] == generation, state(.applications) == .done else { return }
            if let match = apps.first(where: { $0.url.standardizedFileURL == appURL.standardizedFileURL }) {
                selectedApps = [match.id]
            }
        }
    }

    /// True when the selection would remove every copy in at least one duplicate set.
    ///
    /// Scoped by whether the group actually is a duplicate set, not by which section is on
    /// screen. Smart Care shows junk groups alongside duplicates, and a fully ticked cache
    /// group is the normal, safe case rather than something to warn about.
    var deletesEveryCopyOfDuplicate: Bool {
        currentGroups.contains { $0.duplicateKind != nil && $0.allSelected }
    }

    /// After a clean, other tools keep whatever the clean did not touch, so they do not all
    /// have to scan again. Space Lens is the exception: every folder above a removed item now
    /// measures smaller, and its sizes are cached per folder, so it is cleared.
    private func pruneOtherSections(removed: ScanResults.Removed, except kept: Section) {
        storage.updated = nil
        guard !removed.isEmpty else { return }

        if kept != .cleanup { junkGroups = ScanResults.pruning(junkGroups, removed: removed) }
        if kept != .performance { performanceGroups = ScanResults.pruning(performanceGroups, removed: removed) }
        if kept != .duplicates { duplicateGroups = ScanResults.pruning(duplicateGroups, removed: removed) }
        if kept != .largeFiles { clutterGroups = ScanResults.pruning(clutterGroups, removed: removed) }
        if kept != .smartCare { smartGroups = ScanResults.pruning(smartGroups, removed: removed) }

        // An app's size includes its leftovers, so an app whose bundle or leftovers were
        // touched is measured wrong now. The list is cheap to rebuild, so it is cleared.
        if kept != .applications,
           apps.contains(where: { app in removed.touches(app.url) || app.leftovers.contains(where: removed.touches) }) {
            scanGeneration[.applications] = UUID()
            states[.applications] = .idle
            apps = []
            selectedApps.removeAll()
        }

        if kept != .spaceLens {
            scanGeneration[.spaceLens] = UUID()
            states[.spaceLens] = .idle
            resetSpaceLens()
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
        storage.updated = nil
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
            // Marks and measured sizes too: whatever another tool removed is gone from both.
            resetSpaceLens()
        }
        selectedApps.removeAll()
    }

    /// Used by the finish screen so the reclaimed space becomes real.
    /// One line under the menu bar's Trash tile saying how the last empty went. The finish
    /// screen lives in the main window, which is usually closed when this button is used.
    var trashNote: String?

    func emptyTrash() {
        guard !isEmptyingTrash, !isCleaning, restoringEntry == nil, !updater.isInstalling, !installingAppUpdate, !activity.isLoading, activity.persistenceError == nil, scanningSection == nil else {
            trashNote = "Busy, try again shortly"
            return
        }
        trashNote = nil
        isEmptyingTrash = true
        isCleaning = true
        cleanupStopRequested = false
        cleanupFailures = []
        let stop = ScanWork.Cancellation()
        cleanupStop = stop
        cleanupProgress = CleanupProgress(name: "Reading the Trash")
        Task { [self] in
            let progress: @Sendable (CleanupProgress) -> Void = { [weak self] tick in
                Task { @MainActor in
                    guard let self, self.cleanupStop === stop else { return }
                    self.cleanupProgress = tick
                }
            }
            let result = await Task.detached(priority: .userInitiated) {
                let items: [ScanItem]
                do { items = try SafeFileOperations.trashItems() }
                catch {
                    var failed = CleanupWorker.Result()
                    failed.failures = [CleanupFailure(reason: "Could not read the Trash: " + error.localizedDescription,
                        advice: "Open the Trash in Finder and empty it there.")]
                    failed.entries = [CleanupEntry(originalPath: FileUtils.home.appending(path: ".Trash").path,
                        status: .failed, message: error.localizedDescription)]
                    return failed
                }
                return CleanupWorker.run(.init(groups: [ScanGroup(name: "Trash", icon: "trash", items: items)],
                    permanent: true, stop: stop, progress: progress))
            }.value
            await activity.add(result, kind: "Trash")
            cleanupFailures = result.failures
            if let error = activity.persistenceError { cleanupFailures.append(CleanupFailure(reason: error, count: 0)) }
            if result.removed > 0 { Sound.removed() }
            var detail = (result.stopped ? "Stopped. " : "") + "\(result.removed) item\(result.removed == 1 ? "" : "s") permanently removed."
            if result.failures.isEmpty {
                trashNote = nil
            } else if Self.shouldFinishInFinder(result, stopRequested: stop.isCancelled) {
                // Items installers put in the Trash are often owned by the system (an old Word.app,
                // say), and Sweep cannot erase those without a password. Finder can, and asks for
                // it itself. Sweep stays busy meanwhile: a clean started now would move files
                // into the Trash that this empty would then erase.
                trashNote = "Finder needs your password"
                let locked = result.entries.filter { $0.status == .failed }.map(\.originalPath)
                let remaining = await Task.detached(priority: .userInitiated) {
                    guard !stop.isCancelled else { return locked.count }
                    let finder = Process()
                    finder.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                    finder.arguments = ["-e", "tell application \"Finder\" to empty trash"]
                    finder.standardOutput = FileHandle.nullDevice
                    finder.standardError = FileHandle.nullDevice
                    if (try? finder.run()) != nil { finder.waitUntilExit() }
                    return locked.filter { FileSnapshot.read(URL(fileURLWithPath: $0)) != nil }.count
                }.value
                if remaining == 0 {
                    trashNote = nil
                    cleanupFailures = activity.persistenceError.map { [CleanupFailure(reason: $0, count: 0)] } ?? []
                    detail += " Finder removed \(locked.count) more."
                } else {
                    trashNote = "Still in the Trash: \(remaining)"
                    detail += " Some items could not be removed."
                }
            } else {
                trashNote = "Some items could not be removed"
                detail += " Some items could not be removed."
            }
            isEmptyingTrash = false
            isCleaning = false
            cleanupStop = nil
            refreshDiskNumbers()
            stats.sampleTrash()
            invalidateOtherSections()
            completion = CleanupSummary(freed: result.bytes, itemCount: result.removed,
                verb: "Emptied Trash", detail: detail)
        }
    }

    /// Finder empties the whole Trash, so it only finishes the job when every failure was
    /// plain lack of permission. A safety refusal means Sweep chose not to erase something,
    /// and pressing Stop means stop.
    nonisolated static func shouldFinishInFinder(_ result: CleanupWorker.Result, stopRequested: Bool = false,
                                                trashHome: URL = FileUtils.home) -> Bool {
        let failed = result.entries.filter { $0.status == .failed }
        let trash = trashHome.appendingPathComponent(".Trash").standardizedFileURL.path
        return !result.stopped && !stopRequested && !failed.isEmpty && failed.allSatisfy {
            // Failure to enumerate the Trash is not permission to empty uninspected contents.
            URL(fileURLWithPath: $0.originalPath).deletingLastPathComponent().standardizedFileURL.path == trash
                && ($0.message == String(cString: strerror(EACCES)) || $0.message == String(cString: strerror(EPERM)))
        }
    }

    func refreshDiskNumbers() {
        hasFullDiskAccess = FileUtils.hasFullDiskAccess()
        if readingFreeSpace {
            needsDiskRefresh = true
        } else {
            refreshFreeSpace(force: true)
        }
        stats.sample()
    }
}
