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
        let score = Int((weighted / totalWeight * 100).rounded())
        return factors.contains { $0.name == "Drive Health" && $0.score == 0 } ? min(score, 25) : score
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
    @MainActor
    static func report(freeSpace: Int64, totalSpace: Int64,
                       memoryPressure: Double, cpuLoad: Double,
                       assessment: HealthAssessment = HealthAssessment(), backgroundItems: Int?) -> HealthReport {
        var factors: [HealthFactor] = []

        // Storage — the heaviest single factor, since a full disk affects everything.
        let freeFraction = totalSpace > 0 ? Double(freeSpace) / Double(totalSpace) : 1
        factors.append(HealthFactor(
            name: "Free Storage",
            explanation: "Space left on the drive. macOS uses free space for swap and for installing updates, so it needs headroom long before the disk is actually full. Under about 10% things start failing rather than just slowing down.",
            icon: "internaldrive.fill",
            reading: "\(formatBytes(freeSpace)) free · \(Int(freeFraction * 100))%",
            score: ramp(freeFraction, bad: 0.03, good: 0.15),
            weight: 30,
            advice: freeFraction < 0.15 ? "Run Smart Care. macOS needs free space for swap and updates." : nil,
            fix: freeFraction < 0.15
                ? "Run Smart Care, then look through Large Files. macOS needs free space for swap and updates."
                : ""
        ))

        let days = daysSinceBoot()
        factors.append(HealthFactor(
            name: "Since Restart",
            explanation: "Time since boot, including sleep. Uptime alone does not mean something is wrong; a restart is suggested only when memory strain persists.",
            icon: "clock.arrow.circlepath", reading: uptimeText(days),
            score: days >= 10 && assessment.memoryStrained ? 0.7 : 1, weight: 5,
            advice: nil,
            fix: days >= 10 && assessment.memoryStrained ? "If closing unused apps does not help, save your work and restart." : ""
        ))
        factors.append(HealthFactor(
            name: "RAM Usage",
            explanation: "Active, wired and compressed RAM. High usage by itself is normal. Sweep looks for sustained high usage together with growing swap before recommending action.",
            icon: "memorychip.fill", reading: "\(Int(memoryPressure * 100))% in use",
            score: assessment.memoryStrained ? 0.5 : 1, weight: 20,
            advice: assessment.memoryStrained ? "High RAM usage and growing swap have persisted for a minute." : nil,
            fix: assessment.memoryStrained ? "Close unused heavy apps or tabs. High RAM use and growing swap have persisted for a minute." : ""
        ))
        let swap = swapUsed()
        factors.append(HealthFactor(
            name: "Swap Used",
            explanation: "RAM contents stored on disk. Existing swap can remain after a busy period, so its size alone does not prove the Mac is currently struggling.",
            icon: "arrow.left.arrow.right", reading: swap == 0 ? "None" : formatBytes(swap),
            score: assessment.memoryStrained ? 0.6 : 1, weight: 10, advice: nil, fix: ""
        ))
        factors.append(HealthFactor(
            name: "CPU Load",
            explanation: "Current use across all cores. The health score changes only after high CPU use persists for a minute. Rendering, builds and games can cause expected high load.",
            icon: "cpu.fill",
            reading: "\(Int(cpuLoad * 100))%" + (assessment.warmingUp ? " · observing" : ""),
            score: assessment.sustainedCPU ? ramp(assessment.cpuAverage, bad: 1, good: 0.5, inverted: true) : 1,
            weight: 10,
            advice: assessment.sustainedCPU ? "CPU use has stayed high for a minute." : nil,
            fix: assessment.sustainedCPU ? "CPU use has stayed high for a minute. Check the top process; let it finish if you expect it to be busy." : ""
        ))

        let smart = smartStatus()
        factors.append(HealthFactor(
            name: "Drive Health",
            explanation: "The drive's own SMART self-check. Verified means it has not reported internal faults. It is an early warning system rather than a guarantee: a drive can report Verified right up until it fails.",
            icon: "checkmark.shield.fill",
            reading: smart.label,
            score: smart.ok ? 1 : 0,
            weight: smart.label == "Verified" || !smart.ok ? 10 : 0,
            advice: smart.ok ? nil : "The drive is reporting problems. Back up now.",
            fix: smart.ok ? "" : "The drive is reporting problems. Back up now — this is hardware, and cleaning will not fix it."
        ))

        if let backgroundItems {
            factors.append(HealthFactor(
                name: "Startup Items",
                explanation: "Programs set to launch when you log in. Each one adds to how long booting takes and keeps running afterwards, whether or not you use it.",
                icon: "power",
                reading: "\(backgroundItems) running at login",
                score: 1,
                weight: 0,
                advice: backgroundItems > 12 ? "Trim these in Performance to speed up boot." : nil,
                fix: ""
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

    @MainActor private static var readingSmart = false
    @MainActor private static var cachedSmart: (ok: Bool, label: String)?

    /// SMART tells you whether the drive itself is failing, which no amount of cleaning fixes.
    /// Reading it spawns `diskutil`, and the answer cannot change while the app is running,
    /// so it is read once and reused — health refreshes every couple of seconds.
    @MainActor
    static func smartStatus() -> (ok: Bool, label: String) {
        if let cachedSmart { return cachedSmart }
        if !readingSmart {
            readingSmart = true
            Task {
                cachedSmart = await Task.detached(priority: .utility) { readSmartStatus() }.value
                readingSmart = false
            }
        }
        return (true, "Checking…")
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
