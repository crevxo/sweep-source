import Foundation
import Darwin

/// One measured thing that feeds the overall score.
struct HealthFactor: Identifiable {
    let id = UUID()
    var name: String
    /// What the reading actually measures, for the info toggle on the health card. Written
    /// to say what the number is and when it matters, not to reassure.
    var explanation: String = ""
    var icon: String
    /// What the user sees, e.g. "12 days since restart".
    var reading: String
    /// 0...1, where 1 is perfectly healthy.
    var score: Double
    /// How much this factor counts toward the total.
    var weight: Double
    /// Shown when the factor is dragging the score down.
    var advice: String?
    /// What would raise this factor, written so it is actionable even when the factor is
    /// merely short of perfect. Unlike `advice` this is not gated on a threshold, so the
    /// card always has something concrete to offer instead of going blank.
    var fix: String = ""

    var isProblem: Bool { score < 0.6 }
}

/// A composite picture of how the Mac is doing — disk is only one part of it.
struct HealthReport {
    var factors: [HealthFactor]
    /// Exposed directly so callers do not have to find the factor by matching its name.
    var uptimeDays: Double = 0

    /// Tight enough for a menu bar tile: "3h", "9d".
    var uptimeCompact: String {
        if uptimeDays < 1 {
            let hours = Int(uptimeDays * 24)
            return hours < 1 ? "Just now" : "\(hours)h ago"
        }
        return "\(Int(uptimeDays.rounded()))d ago"
    }

    var score: Int {
        let totalWeight = factors.reduce(0) { $0 + $1.weight }
        guard totalWeight > 0 else { return 100 }
        let weighted = factors.reduce(0.0) { $0 + $1.score * $1.weight }
        return Int((weighted / totalWeight * 100).rounded())
    }

    var verdict: String {
        switch score {
        case 90...:   return "Excellent"
        case 75..<90: return "Good"
        case 55..<75: return "Fair"
        case 35..<55: return "Poor"
        default:      return "Critical"
        }
    }

    /// The factors actually hurting the score, worst first.
    var problems: [HealthFactor] {
        factors.filter(\.isProblem).sorted { $0.score < $1.score }
    }

    /// What the user can actually do, worst factor first. Capped at three so the card stays
    /// a short list of next steps rather than a chore chart. Factors with no real headroom
    /// are left out, so a genuinely healthy Mac returns nothing rather than busywork.
    var improvements: [HealthFactor] {
        Array(factors.filter { $0.score < 0.97 && !$0.fix.isEmpty }
                     .sorted { $0.score < $1.score }
                     .prefix(3))
    }
}

enum HealthMonitor {

    /// `backgroundItems` is nil until Performance has actually been scanned — reporting a
    /// confident zero for something never measured would be a lie dressed as a green bar.
    static func report(freeSpace: Int64, totalSpace: Int64,
                       memoryPressure: Double, cpuLoad: Double,
                       backgroundItems: Int?) -> HealthReport {
        var factors: [HealthFactor] = []

        // Storage — the heaviest single factor, since a full disk affects everything.
        let freeFraction = totalSpace > 0 ? Double(freeSpace) / Double(totalSpace) : 1
        factors.append(HealthFactor(
            name: "Free Storage",
            explanation: "Space left on the drive. macOS uses free space for swap and for installing updates, so it needs headroom long before the disk is actually full. Under about 10% things start failing rather than just slowing down.",
            icon: "internaldrive.fill",
            reading: "\(formatBytes(freeSpace)) free · \(Int(freeFraction * 100))%",
            score: ramp(freeFraction, bad: 0.05, good: 0.25),
            weight: 30,
            advice: freeFraction < 0.15 ? "Run Smart Care. macOS needs free space for swap and updates." : nil,
            fix: freeFraction < 0.15
                ? "Run Smart Care, then look through Large Files. macOS needs free space for swap and updates."
                : "Clear out junk with Smart Care to keep headroom for swap and updates."
        ))

        // Uptime — long stretches without a restart leak memory and pile up stale state.
        let days = daysSinceBoot()
        factors.append(HealthFactor(
            name: "Since Restart",
            explanation: "Time since the last restart, measured from boot, so sleeping the Mac does not reset it. Memory that apps never handed back and caches that never rebuilt only clear on a restart.",
            icon: "clock.arrow.circlepath",
            reading: uptimeText(days),
            score: ramp(days, bad: 30, good: 3, inverted: true),
            weight: 15,
            advice: days >= 10 ? "Restart your Mac. It has been running for \(Int(days)) days." : nil,
            fix: days >= 10
                ? "Restart your Mac. It has been running for \(Int(days)) days, and memory and caches never fully reset until it does."
                : "Restart when it is convenient. It clears leaked memory and stale caches."
        ))

        factors.append(HealthFactor(
            name: "Memory Pressure",
            explanation: "Active, wired and compressed memory as a share of installed RAM. Cached file data is left out, so this is memory genuinely spoken for, not macOS filling space it was not using anyway.",
            icon: "memorychip.fill",
            reading: "\(Int(memoryPressure * 100))% in use",
            score: ramp(memoryPressure, bad: 0.95, good: 0.60, inverted: true),
            weight: 20,
            advice: memoryPressure > 0.85 ? "Quit whatever is holding the most memory." : nil,
            fix: memoryPressure > 0.85
                ? "Quit whatever is holding the most memory — the Memory tile in the menu bar names it."
                : "Close apps and browser tabs you are done with to give memory room."
        ))

        // Swap is the clearest sign RAM has actually run out, rather than merely being busy.
        let swap = swapUsed()
        factors.append(HealthFactor(
            name: "Swap Used",
            explanation: "Memory macOS pushed out to the drive because RAM ran out. Reading it back is far slower than RAM, which is what makes a Mac feel sluggish rather than merely busy. It also writes to the SSD.",
            icon: "arrow.left.arrow.right",
            reading: swap == 0 ? "None" : formatBytes(swap),
            score: ramp(Double(swap), bad: 8_589_934_592, good: 0, inverted: true),
            weight: 10,
            advice: swap > 4_294_967_296 ? "Your Mac is paging to disk. A restart or fewer open apps will help." : nil,
            fix: swap > 2_147_483_648
                ? "Your Mac has run out of RAM and is paging to disk, which makes everything slower. Close some apps, or restart."
                : "Keep fewer heavy apps open at once so macOS does not need to page to disk."
        ))

        factors.append(HealthFactor(
            name: "CPU Load",
            explanation: "Share of processor capacity in use, across all cores. Brief spikes are normal. A number that stays high usually means something is running that you did not ask for.",
            icon: "cpu.fill",
            reading: "\(Int(cpuLoad * 100))%",
            score: ramp(cpuLoad, bad: 0.90, good: 0.30, inverted: true),
            weight: 10,
            advice: cpuLoad > 0.8 ? "CPU use is high. Check the top process." : nil,
            fix: cpuLoad > 0.8
                ? "Something is pinning the CPU. Check the top process in the menu bar and quit it if you do not need it."
                : "Quit background apps that are still working when you are not using them."
        ))

        let smart = smartStatus()
        factors.append(HealthFactor(
            name: "Drive Health",
            explanation: "The drive's own SMART self-check. Verified means it has not reported internal faults. It is an early warning system rather than a guarantee: a drive can report Verified right up until it fails.",
            icon: "checkmark.shield.fill",
            reading: smart.label,
            score: smart.ok ? 1 : 0,
            weight: 10,
            advice: smart.ok ? nil : "The drive is reporting problems. Back up now.",
            fix: smart.ok ? "" : "The drive is reporting problems. Back up now — this is hardware, and cleaning will not fix it."
        ))

        if let backgroundItems {
            factors.append(HealthFactor(
                name: "Startup Items",
                explanation: "Programs set to launch when you log in. Each one adds to how long booting takes and keeps running afterwards, whether or not you use it.",
                icon: "power",
                reading: "\(backgroundItems) running at login",
                score: ramp(Double(backgroundItems), bad: 25, good: 5, inverted: true),
                weight: 5,
                advice: backgroundItems > 12 ? "Trim these in Performance to speed up boot." : nil,
                fix: "Trim login items in Performance so fewer things start with your Mac."
            ))
        }

        return HealthReport(factors: factors, uptimeDays: days)
    }

    // MARK: - Readings

    /// Boot time, which unlike `systemUptime` is unaffected by how the machine slept.
    static func daysSinceBoot() -> Double {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var mib: [Int32] = [CTL_KERN, KERN_BOOTTIME]
        guard sysctl(&mib, 2, &boot, &size, nil, 0) == 0, boot.tv_sec > 0 else { return 0 }
        let bootDate = Date(timeIntervalSince1970: TimeInterval(boot.tv_sec))
        return Date().timeIntervalSince(bootDate) / 86_400
    }

    static func swapUsed() -> Int64 {
        var usage = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        var mib: [Int32] = [CTL_VM, VM_SWAPUSAGE]
        guard sysctl(&mib, 2, &usage, &size, nil, 0) == 0 else { return 0 }
        return Int64(usage.xsu_used)
    }

    private nonisolated(unsafe) static var cachedSmart: (ok: Bool, label: String)?

    /// SMART tells you whether the drive itself is failing, which no amount of cleaning fixes.
    /// Reading it spawns `diskutil`, and the answer cannot change while the app is running,
    /// so it is read once and reused — health refreshes every couple of seconds.
    static func smartStatus() -> (ok: Bool, label: String) {
        if let cachedSmart { return cachedSmart }
        let result = readSmartStatus()
        cachedSmart = result
        return result
    }

    private static func readSmartStatus() -> (ok: Bool, label: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["info", "/"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (true, "Unknown") }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let text = String(decoding: data, as: UTF8.self)
        for line in text.split(separator: "\n") where line.contains("SMART Status") {
            let value = line.split(separator: ":").last?.trimmingCharacters(in: .whitespaces) ?? ""
            if value.localizedCaseInsensitiveContains("verified") { return (true, "Verified") }
            if value.isEmpty || value.localizedCaseInsensitiveContains("not supported") {
                return (true, "Not reported")
            }
            return (false, value)
        }
        return (true, "Not reported")
    }

    private static func uptimeText(_ days: Double) -> String {
        if days < 1 {
            let hours = Int(days * 24)
            return hours <= 1 ? "Restarted within the hour" : "\(hours) hours ago"
        }
        let whole = Int(days.rounded())
        return "\(whole) day\(whole == 1 ? "" : "s") ago"
    }

    /// Maps a raw reading onto 0...1. `inverted` is for readings where higher means worse.
    private static func ramp(_ value: Double, bad: Double, good: Double, inverted: Bool = false) -> Double {
        if inverted {
            guard bad > good else { return 1 }
            return max(0, min(1, (bad - value) / (bad - good)))
        }
        guard good > bad else { return 1 }
        return max(0, min(1, (value - bad) / (good - bad)))
    }
}
