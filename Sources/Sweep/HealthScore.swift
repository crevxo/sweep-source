import Foundation
import Darwin

/// One measured thing that feeds the overall score.
struct HealthFactor: Identifiable {
    let id = UUID()
    var name: String
    var icon: String
    /// What the user sees, e.g. "12 days since restart".
    var reading: String
    /// 0...1, where 1 is perfectly healthy.
    var score: Double
    /// How much this factor counts toward the total.
    var weight: Double
    /// Shown when the factor is dragging the score down.
    var advice: String?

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
            icon: "internaldrive.fill",
            reading: "\(formatBytes(freeSpace)) free · \(Int(freeFraction * 100))%",
            score: ramp(freeFraction, bad: 0.05, good: 0.25),
            weight: 30,
            advice: freeFraction < 0.15 ? "Run Smart Care — macOS needs headroom for swap and updates." : nil
        ))

        // Uptime — long stretches without a restart leak memory and pile up stale state.
        let days = daysSinceBoot()
        factors.append(HealthFactor(
            name: "Since Restart",
            icon: "clock.arrow.circlepath",
            reading: uptimeText(days),
            score: ramp(days, bad: 30, good: 3, inverted: true),
            weight: 15,
            advice: days >= 10 ? "Restart your Mac — \(Int(days)) days of uptime is where things get sluggish." : nil
        ))

        factors.append(HealthFactor(
            name: "Memory Pressure",
            icon: "memorychip.fill",
            reading: "\(Int(memoryPressure * 100))% in use",
            score: ramp(memoryPressure, bad: 0.95, good: 0.60, inverted: true),
            weight: 20,
            advice: memoryPressure > 0.85 ? "Quit whatever is holding the most memory." : nil
        ))

        // Swap is the clearest sign RAM has actually run out, rather than merely being busy.
        let swap = swapUsed()
        factors.append(HealthFactor(
            name: "Swap Used",
            icon: "arrow.left.arrow.right",
            reading: swap == 0 ? "None" : formatBytes(swap),
            score: ramp(Double(swap), bad: 8_589_934_592, good: 0, inverted: true),
            weight: 10,
            advice: swap > 4_294_967_296 ? "Your Mac is paging to disk. A restart or fewer open apps will help." : nil
        ))

        factors.append(HealthFactor(
            name: "CPU Load",
            icon: "cpu.fill",
            reading: "\(Int(cpuLoad * 100))%",
            score: ramp(cpuLoad, bad: 0.90, good: 0.30, inverted: true),
            weight: 10,
            advice: cpuLoad > 0.8 ? "Something is working hard — check the top process." : nil
        ))

        let smart = smartStatus()
        factors.append(HealthFactor(
            name: "Drive Health",
            icon: "checkmark.shield.fill",
            reading: smart.label,
            score: smart.ok ? 1 : 0,
            weight: 10,
            advice: smart.ok ? nil : "The drive is reporting problems. Back up now."
        ))

        if let backgroundItems {
            factors.append(HealthFactor(
                name: "Startup Items",
                icon: "power",
                reading: "\(backgroundItems) running at login",
                score: ramp(Double(backgroundItems), bad: 25, good: 5, inverted: true),
                weight: 5,
                advice: backgroundItems > 12 ? "Trim these in Performance to speed up boot." : nil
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
