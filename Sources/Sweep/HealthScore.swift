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
        let gb: Double = 1_073_741_824
        let ram = Double(ProcessInfo.processInfo.physicalMemory)

        // Storage. Full marks need a quarter of the drive free, which is roughly what macOS
        // wants for swap, updates and the caches it rebuilds on its own.
        let freeFraction = totalSpace > 0 ? Double(freeSpace) / Double(totalSpace) : 1
        let storageScore = ramp(freeFraction, bad: 0.05, good: 0.25)
        factors.append(HealthFactor(
            name: "Free Storage",
            explanation: "Space left on the drive. macOS uses free space for swap, updates and its own caches, so it needs headroom well before the disk is full. Under about 10%, updates fail and swap has nowhere to go.",
            icon: "internaldrive.fill",
            reading: "\(formatBytes(freeSpace)) free · \(Int(freeFraction * 100))%",
            score: storageScore,
            weight: 25,
            advice: freeFraction < 0.15 ? "Run Smart Care. macOS needs free space for swap and updates." : nil,
            fix: freeFraction < 0.12
                ? "Free up space now: run Smart Care, then go through My Clutter for big files you no longer need."
                : "Run Smart Care to clear caches and leftovers. Aim to keep a quarter of the drive free."
        ))

        // Memory, graded on macOS's own pressure signal rather than on how full RAM is.
        // A Mac at 80% used with no pressure is fine; the same Mac at warning is paging.
        let level = memoryPressureLevel()
        let pressure = assessment.warmingUp ? level.value : max(assessment.pressureAverage, level.value * 0.5)
        factors.append(HealthFactor(
            name: "Memory Pressure",
            explanation: "How hard macOS is working to find free memory, the same signal Activity Monitor graphs. Normal means apps fit in RAM. Warning means macOS is compressing memory and paging to disk to keep up. Critical means apps are being slowed to make room.",
            icon: "memorychip.fill",
            reading: "\(level.label) · \(Int(memoryPressure * 100))% used",
            score: max(0, 1 - pressure * 0.85),
            weight: 20,
            advice: pressure >= 0.5 ? "macOS is under memory pressure." : nil,
            fix: pressure >= 0.75
                ? "Memory is critical. Quit the biggest apps in Memory Watch, or save your work and restart."
                : "Close apps and browser tabs you are not using. Memory Watch shows which ones hold the most."
        ))

        // Swap, graded against installed RAM: a few hundred megabytes is normal housekeeping,
        // swap the size of RAM means the Mac has been short of memory for a while.
        let swap = swapUsed()
        factors.append(HealthFactor(
            name: "Swap Used",
            explanation: "Memory macOS moved onto the drive because RAM ran short. Reading it back is much slower than RAM, which is what makes switching apps feel sluggish. It drains when memory frees up or after a restart.",
            icon: "arrow.left.arrow.right",
            reading: swap == 0 ? "None" : "\(formatBytes(swap)) of \(Int((ram / gb).rounded())) GB RAM",
            score: ramp(Double(swap), bad: ram, good: 0.5 * gb, inverted: true),
            weight: 10,
            advice: nil,
            fix: Double(swap) > ram * 0.5
                ? "Swap is over half your RAM. Restart to clear it, then keep fewer heavy apps open at once."
                : "Keep fewer heavy apps open at once so macOS has less to page to disk."
        ))

        // CPU, judged on the last minute rather than the instant, so a build or an export
        // does not tank the score the moment it starts.
        factors.append(HealthFactor(
            name: "CPU Load",
            explanation: "Processor use across all cores, averaged over the last minute. Short spikes are normal. Load that stays high with nothing running on purpose usually means a stuck process or a background task.",
            icon: "cpu.fill",
            reading: "\(Int(cpuLoad * 100))%" + (assessment.warmingUp ? " · observing" : " · \(Int(assessment.cpuAverage * 100))% avg"),
            // Full marks up to 70%: video, busy tabs and indexing all sit around half load
            // for minutes at a time, and none of that is worth telling anyone to quit.
            score: assessment.warmingUp ? 1 : ramp(assessment.cpuAverage, bad: 0.95, good: 0.7, inverted: true),
            weight: 10,
            advice: assessment.sustainedCPU ? "CPU use has stayed high for a minute." : nil,
            fix: "Something has kept the CPU busy for the last minute. Check the top process in the menu bar; quit it if you did not start it."
        ))

        let thermal = thermalReading()
        factors.append(HealthFactor(
            name: "Thermals",
            explanation: "macOS's own thermal state. Nominal and Fair are normal. Serious and Critical mean the Mac is slowing itself down to cool off, which costs performance until it does.",
            icon: "thermometer.medium",
            reading: thermal.label,
            score: thermal.score,
            weight: 10,
            advice: thermal.score < 0.5 ? "Your Mac is throttling to cool down." : nil,
            fix: "Your Mac is running hot and slowing itself down. Close heavy apps and keep the vents and underside clear."
        ))

        // Uptime. Long stretches leave behind memory apps never returned and caches that only
        // rebuild on a restart; it is a small weight because it is a hint, not a fault.
        let days = daysSinceBoot()
        factors.append(HealthFactor(
            name: "Since Restart",
            explanation: "Time since the last restart, including sleep. Over days, apps leak memory and swap builds up, and only a restart fully clears both.",
            icon: "clock.arrow.circlepath",
            reading: uptimeText(days),
            score: ramp(days, bad: 21, good: 5, inverted: true),
            weight: 8,
            advice: days >= 14 ? "It has been \(Int(days)) days since a restart." : nil,
            fix: "Restart when it suits you. It has been \(Int(days.rounded())) days, and a restart clears leaked memory and swap."
        ))

        let smart = smartStatus()
        factors.append(HealthFactor(
            name: "Drive Health",
            explanation: "The drive's own SMART self-check. Verified means it has not reported internal faults. It is an early warning, not a guarantee: a drive can report Verified right up until it fails.",
            icon: "checkmark.shield.fill",
            reading: smart.label,
            score: smart.ok ? 1 : 0,
            weight: smart.label == "Verified" || !smart.ok ? 10 : 0,
            advice: smart.ok ? nil : "The drive is reporting problems. Back up now.",
            fix: smart.ok ? "" : "The drive is reporting problems. Back up now. This is hardware, and cleaning will not fix it."
        ))

        if let backgroundItems {
            factors.append(HealthFactor(
                name: "Startup Items",
                explanation: "Apps and helpers set to launch at login. Each one adds to boot time and keeps using memory afterwards, whether or not you use it.",
                icon: "power",
                reading: "\(backgroundItems) at login",
                score: ramp(Double(backgroundItems), bad: 25, good: 6, inverted: true),
                weight: 5,
                advice: backgroundItems > 15 ? "Trim these in Performance to speed up boot." : nil,
                fix: "Turn off login items you do not need in Performance."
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

    /// The kernel's memory pressure level, the same one Activity Monitor graphs.
    static func memoryPressureLevel() -> (value: Double, label: String) {
        var level: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 else {
            return (0, "Normal")
        }
        switch level {
        case 4:  return (1, "Critical")
        case 2:  return (0.5, "Warning")
        default: return (0, "Normal")
        }
    }

    static func thermalReading() -> (score: Double, label: String) {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal:  return (1, "Nominal")
        case .fair:     return (1, "Fair")
        case .serious:  return (0.35, "Serious · throttling")
        case .critical: return (0, "Critical · throttling")
        @unknown default: return (1, "Nominal")
        }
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
