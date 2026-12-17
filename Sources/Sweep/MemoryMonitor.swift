import AppKit
import Observation

struct MemoryHog: Identifiable, Equatable {
    var id: pid_t
    var name: String
    var bytes: Int64
    var bundleURL: URL?
    var cpu: Double = 0
    var helpers = 0
    var launched: Date?
    var growth: MemoryGrowth.Change? = nil
}

/// Watches how much memory each visible app is holding and speaks up when one gets greedy.
@Observable
@MainActor
final class MemoryMonitor {
    private static let enabledKey = "sweep.memory.enabled"
    private static let thresholdKey = "sweep.memory.thresholdGB"
    private static let snoozeKey = "sweep.memory.snoozes"

    var hogs: [MemoryHog] = []

    /// Apps the user has told Sweep to stop nagging about, and when that expires.
    /// A far-future date means "always", which is how "never warn me about this again" is stored.
    private(set) var snoozes: [String: Date] = [:]

    /// How long an app can be muted for.
    enum SnoozeLength: CaseIterable {
        case fifteenMinutes, hour, fourHours, untilTomorrow, week, always

        var label: String {
            switch self {
            case .fifteenMinutes: return "For 15 minutes"
            case .hour:           return "For 1 hour"
            case .fourHours:      return "For 4 hours"
            case .untilTomorrow:  return "Until tomorrow"
            case .week:           return "For a week"
            case .always:         return "Always ignore"
            }
        }

        /// Separates the quick "leave me alone right now" options from the lasting ones.
        var isLasting: Bool {
            switch self {
            case .untilTomorrow, .week, .always: return true
            default: return false
            }
        }

        /// When the mute lifts. Nil-free: "always" is simply a date far enough away.
        func expiry(from now: Date = Date()) -> Date {
            let calendar = Calendar.current
            switch self {
            case .fifteenMinutes:
                return now.addingTimeInterval(15 * 60)
            case .hour:
                return now.addingTimeInterval(3600)
            case .fourHours:
                return now.addingTimeInterval(4 * 3600)
            case .untilTomorrow:
                let tomorrow = calendar.date(byAdding: .day, value: 1, to: now) ?? now
                return calendar.startOfDay(for: tomorrow)
            case .week:
                return calendar.date(byAdding: .day, value: 7, to: now) ?? now
            case .always:
                return .distantFuture
            }
        }
    }

    var enabled: Bool {
        didSet {
            UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
            updateTimer()
        }
    }

    /// The low-memory suggestion, separate from the per-app threshold so either can be
    /// turned off without losing the other.
    var suggestsWhenLow: Bool = UserDefaults.standard.object(forKey: "sweep.memory.suggestWhenLow") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(suggestsWhenLow, forKey: "sweep.memory.suggestWhenLow")
            updateTimer()
        }
    }

    /// Off by default: a browser is usually where everything else happens.
    var suggestsBrowsers: Bool = UserDefaults.standard.bool(forKey: "sweep.memory.suggestBrowsers") {
        didSet { UserDefaults.standard.set(suggestsBrowsers, forKey: "sweep.memory.suggestBrowsers") }
    }

    /// The app list feeds both warnings, so it keeps refreshing while either is on.
    /// The list on screen needs it too, even with both warnings off.
    private func updateTimer() {
        enabled || suggestsWhenLow || isForeground ? start() : stop()
    }

    /// Alert threshold in gigabytes.
    var thresholdGB: Int {
        didSet { UserDefaults.standard.set(thresholdGB, forKey: Self.thresholdKey) }
    }

    /// Clamped because this comes from UserDefaults, where a stale or hand-edited value
    /// would otherwise overflow the multiplication.
    var threshold: Int64 { Int64(min(max(thresholdGB, 1), 1024)) * 1024 * 1024 * 1024 }

    private var timer: Timer?
    private var pendingRefresh: Task<Void, Never>?
    /// The first refresh happens while the app is still launching, when a panel cannot be shown.
    /// Treating it as a baseline avoids marking an app as warned for an alert nobody ever saw.
    private var hasBaseline = false
    /// When each app was last complained about, so one hungry app cannot nag every cycle.
    private var lastWarned: [pid_t: Date] = [:]
    private let quietPeriod: TimeInterval = 30 * 60

    init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Self.enabledKey)

        let stored = defaults.object(forKey: Self.thresholdKey) as? Int
        // Default to a fifth of the machine's RAM, never below 2 GB.
        let suggested = max(2, Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824) / 5)
        thresholdGB = min(max(stored ?? suggested, 1), 1024)

        if let raw = defaults.dictionary(forKey: Self.snoozeKey) as? [String: Date] {
            snoozes = raw
        }

        if enabled || suggestsWhenLow { start() }

        // When each app was last brought to the front. Only apps left alone for a while are
        // worth suggesting; "not frontmost this second" also matched the browser you switch
        // to every few minutes.
        // Unknown history counts as recent: right after launch, an app Sweep has not seen
        // activated yet may well be the one you were just using.
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            lastActive[app.processIdentifier] = Date()
        }
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.lastActive[pid] = Date() }
        }
        // Leaving counts as use too: 40 minutes in an app ends now, not when it was opened.
        deactivationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            let pid = app.processIdentifier
            MainActor.assumeIsolated { self?.lastActive[pid] = Date() }
        }
    }

    @ObservationIgnored private var activationObserver: NSObjectProtocol?
    @ObservationIgnored private var deactivationObserver: NSObjectProtocol?
    @ObservationIgnored private var lastActive: [pid_t: Date] = [:]
    /// How long an app must have gone unused before Sweep will suggest quitting it.
    private let idleBeforeSuggesting: TimeInterval = 30 * 60

    /// Every app that can open web pages. Browsers are where everything else happens, so
    /// suggesting one be quit is never useful advice, however much memory it holds.
    private static let browserURLs: Set<URL> = Set(
        NSWorkspace.shared.urlsForApplications(toOpen: URL(string: "https://example.com")!)
            .map(\.standardizedFileURL)
    )

    private func isBrowser(_ hog: MemoryHog) -> Bool {
        guard let url = hog.bundleURL?.standardizedFileURL else { return false }
        return Self.browserURLs.contains(url)
    }

    private func isIdle(_ hog: MemoryHog) -> Bool {
        // Never seen in front, so it just launched in the background: its half hour starts now.
        guard let last = lastActive[hog.id] else {
            lastActive[hog.id] = Date()
            return false
        }
        return Date().timeIntervalSince(last) >= idleBeforeSuggesting
    }

    // MARK: - Ignoring

    func snooze(_ hog: MemoryHog, _ length: SnoozeLength) {
        snoozes[hog.name] = length.expiry()
        saveSnoozes()
    }

    func clearSnooze(_ name: String) {
        snoozes.removeValue(forKey: name)
        saveSnoozes()
    }

    /// Expired entries are dropped as they are read, so the list never accumulates stale rows.
    func isSnoozed(_ name: String) -> Bool {
        guard let until = snoozes[name] else { return false }
        if until <= Date() {
            snoozes.removeValue(forKey: name)
            saveSnoozes()
            return false
        }
        return true
    }

    /// What to show in the "currently ignored" list, newest expiry last.
    var ignoredApps: [(name: String, until: Date)] {
        snoozes
            .filter { $0.value > Date() }
            .map { (name: $0.key, until: $0.value) }
            .sorted { $0.name < $1.name }
    }

    func snoozeDescription(_ until: Date) -> String {
        if until == .distantFuture { return "always" }

        let calendar = Calendar.current
        if calendar.isDateInToday(until) {
            return "until " + until.formatted(date: .omitted, time: .shortened)
        }
        if calendar.isDateInTomorrow(until) {
            return "until tomorrow"
        }
        return "until " + until.formatted(date: .abbreviated, time: .omitted)
    }

    private func saveSnoozes() {
        UserDefaults.standard.set(snoozes, forKey: Self.snoozeKey)
    }

    func start() {
        stop()
        refresh()
        let t = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        t.tolerance = 3
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    /// Set by the model when a window or the menu bar panel is showing. The alert check runs
    /// either way; the published list is only updated when there is something to show it on,
    /// since publishing invalidates views that stay alive behind closed windows.
    @ObservationIgnored var isForeground = false {
        // start() refreshes immediately, so opening a window also gives fresh numbers.
        didSet { if isForeground != oldValue { updateTimer() } }
    }
    @ObservationIgnored private var latestHogs: [MemoryHog] = []
    @ObservationIgnored private var growthSamples: [pid_t: [MemoryGrowth.Sample]] = [:]
    /// Only growth alerts from the last two hours, keyed by app so relaunching cannot nag again.
    @ObservationIgnored private var lastGrowthWarning: [String: Date] = [:]

    func refresh() {
        guard pendingRefresh == nil else { return }
        let visible = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isTerminated }
            .map { MemoryHog(id: $0.processIdentifier, name: $0.localizedName ?? "Unknown",
                bytes: 0, bundleURL: $0.bundleURL, launched: $0.launchDate) }
        pendingRefresh = Task {
            var latest = await Task.detached(priority: .utility) { Self.currentHogs(visible) }.value
            let now = Date()
            growthSamples = MemoryGrowth.recording(growthSamples, readings: latest,
                running: Set(visible.map(\.id)), now: now)
            for index in latest.indices {
                let hog = latest[index]
                latest[index].growth = MemoryGrowth.detect(growthSamples[hog.id] ?? [],
                    latest: .init(date: now, bytes: hog.bytes))
            }
            lastGrowthWarning = lastGrowthWarning.filter { now.timeIntervalSince($0.value) < MemoryGrowth.window }
            latestHogs = latest
            if isForeground, hogs != latest { hogs = latest }
            pendingRefresh = nil
            considerWarning()
        }
    }

    func refreshNow() async {
        refresh()
        await pendingRefresh?.value
    }

    /// When the warning for low memory last went out, across all apps. Pressure on an 8 GB
    /// Mac can sit at warning for an hour; one nudge per stretch is useful, one a minute is not.
    @ObservationIgnored private var lastPressureWarning: Date?
    private let pressureQuietPeriod: TimeInterval = 20 * 60

    /// Called while macOS has reported memory pressure for a sustained minute. The per-app
    /// threshold rarely fires on a small Mac, where the trouble is several medium apps
    /// adding up rather than one giant, so this names the biggest app you are not using right
    /// now and offers to quit it.
    func considerPressureWarning() {
        guard suggestsWhenLow, hasBaseline else { return }
        if let last = lastPressureWarning, Date().timeIntervalSince(last) < pressureQuietPeriod { return }
        // Nothing qualifying means no card: silence beats suggesting the app you live in.
        guard let target = idleCandidate() else { return }
        lastPressureWarning = Date()
        lastWarned[target.id] = Date()
        MemoryAlertPanel.shared.show(hog: target, reason: .pressure)
    }

    /// The biggest app worth suggesting you quit: not in front, not Sweep, a real amount of
    /// memory, not muted, not a browser unless allowed, and unused for half an hour. The one
    /// rule behind every "quit this" suggestion, so none of them can disagree.
    func idleCandidate() -> MemoryHog? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let me = ProcessInfo.processInfo.processIdentifier
        return latestHogs.first {
            $0.id != front && $0.id != me && $0.bytes >= 400 * 1024 * 1024 && !isSnoozed($0.name)
                && (suggestsBrowsers || !isBrowser($0)) && isIdle($0)
        }
    }

    private func considerWarning() {

        guard hasBaseline else { hasBaseline = true; return }
        if considerGrowthWarning() { return }
        guard enabled else { return }
        // Warn about the biggest app that is over the line and not currently muted, rather
        // than giving up entirely just because the very biggest one is ignored.
        guard let worst = latestHogs.first(where: { $0.bytes >= threshold && !isSnoozed($0.name) }) else { return }
        if let last = lastWarned[worst.id], Date().timeIntervalSince(last) < quietPeriod { return }

        lastWarned[worst.id] = Date()
        // One card at a time: a threshold warning counts as the low-memory nudge too.
        lastPressureWarning = Date()
        MemoryAlertPanel.shared.show(hog: worst)
    }

    private func considerGrowthWarning() -> Bool {
        guard suggestsWhenLow else { return false }
        let now = Date()
        // Same as every other quit suggestion: never the app in use, never Sweep itself.
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let me = ProcessInfo.processInfo.processIdentifier
        for hog in latestHogs where hog.growth != nil && hog.id != front && hog.id != me {
            let key = hog.bundleURL?.standardizedFileURL.path ?? hog.name
            guard MemoryGrowth.warningAllowed(suggestsWhenLow: suggestsWhenLow,
                suggestsBrowsers: suggestsBrowsers, isBrowser: isBrowser(hog),
                isSnoozed: isSnoozed(hog.name), lastWarning: lastGrowthWarning[key], now: now) else { continue }
            lastGrowthWarning[key] = now
            lastWarned[hog.id] = now
            lastPressureWarning = now
            MemoryAlertPanel.shared.show(hog: hog, reason: .growth)
            return true
        }
        return false
    }

    func runningApp(_ hog: MemoryHog) -> NSRunningApplication? {
        guard hog.id != getpid(), let app = NSRunningApplication(processIdentifier: hog.id),
              app.activationPolicy == .regular, !app.isTerminated, app.bundleURL == hog.bundleURL,
              app.launchDate == hog.launched, app.bundleIdentifier != "com.apple.finder" else { return nil }
        return app
    }

    func quit(_ hog: MemoryHog) {
        guard let app = runningApp(hog) else { return }
        app.terminate()
        lastWarned[hog.id] = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.refresh()
        }
    }

    // MARK: - Reading the system

    /// Memory per visible app, biggest first. Browsers and Electron apps spread themselves across
    /// dozens of helper processes, so an app is only measured honestly by summing its whole tree.
    private nonisolated static func currentHogs(_ visible: [MemoryHog]) -> [MemoryHog] {
        let table = processTable()
        let roots = Set(visible.map(\.id))
        return visible.compactMap { app in
            let (bytes, cpu, helpers) = table.usage(app.id, excluding: roots)
            guard bytes > 0 else { return nil }
            var result = app
            result.bytes = bytes
            result.cpu = cpu
            result.helpers = helpers
            return result
        }.sorted { $0.bytes > $1.bytes }
    }

    struct ProcessTable {
        var cpu: [pid_t: Double] = [:]
        var rss: [pid_t: Int64] = [:]
        var children: [pid_t: [pid_t]] = [:]
    }

    /// One `ps` call for the whole process table beats one call per app.
    private nonisolated static func processTable() -> ProcessTable {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Ao", "pid=,ppid=,rss=,pcpu="]
        process.environment = ["LC_ALL": "C"]

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice

        guard (try? process.run()) != nil else { return ProcessTable() }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        return ProcessTable(data)
    }
}

extension MemoryMonitor.ProcessTable {
    init(_ data: Data) {
        self.init()
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let parts = line.split(whereSeparator: { $0.isWhitespace })
            guard parts.count == 4, let pid = pid_t(parts[0]), let ppid = pid_t(parts[1]),
                  let kb = Int64(parts[2]), kb >= 0, kb <= Int64.max / 1024 else { continue }
            rss[pid] = kb * 1024
            cpu[pid] = Double(parts[3]) ?? 0
            children[ppid, default: []].append(pid)
        }
    }

    // A separately visible child app owns its own helpers. Count each process once.
    func usage(_ root: pid_t, excluding roots: Set<pid_t>) -> (Int64, Double, Int) {
        var bytes: Int64 = 0
        var load = 0.0
        var seen = Set<pid_t>()
        var stack = [root]
        while let pid = stack.popLast() {
            guard pid == root || !roots.contains(pid), seen.insert(pid).inserted else { continue }
            bytes += rss[pid] ?? 0
            load += cpu[pid] ?? 0
            stack.append(contentsOf: children[pid] ?? [])
        }
        return (bytes, load, seen.count - 1)
    }
}
