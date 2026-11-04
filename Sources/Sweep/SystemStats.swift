import Foundation
import Darwin

/// Live CPU, memory and network readings for the menu bar.
@Observable
@MainActor
final class SystemStats {
    var cpuLoad: Double = 0          // 0...1
    var memoryPressure: Double = 0   // 0...1
    var memoryUsed: Int64 = 0
    var memoryTotal: Int64 = Int64(ProcessInfo.processInfo.physicalMemory)
    var uploadRate: Int64 = 0        // bytes/sec
    var downloadRate: Int64 = 0
    var topProcessName: String = ""

    /// What is sitting in the Trash, i.e. space already condemned but not yet reclaimed.
    var trashSize: Int64 = 0

    /// Round-trip time to a public resolver, or nil when nothing came back.
    var pingMs: Double?
    /// Distinguishes "not measured yet" from "measured, and the network is down".
    var pingChecked = false

    /// Called after every sample so dependent readings (health) can stay in step.
    var onSample: (() -> Void)?

    /// Plain-word verdict for the latency, since a millisecond figure means little on its own.
    var connectionQuality: (label: String, isGood: Bool)? {
        guard let pingMs else { return nil }
        switch pingMs {
        case ..<30:  return ("Excellent", true)
        case ..<60:  return ("Good", true)
        case ..<120: return ("Fair", false)
        case ..<250: return ("Slow", false)
        default:     return ("Very slow", false)
        }
    }

    /// Each mach_host_self() call adds a reference that is never given back, so take one.
    private static let hostPort = mach_host_self()
    private var timer: Timer?
    private var samplingTrash = false
    private var samplingPing = false
    private var samplingTopProcess = false
    /// Pinging every two seconds would be rude and pointless; every tenth tick is plenty.
    private var tickCount = 0
    private var previousCPU: (idle: Double, total: Double, at: TimeInterval)?
    private var previousNet: (inBytes: UInt64, outBytes: UInt64, at: Date)?

    /// Whether anything is on screen to show the readings. Health scoring needs an unbroken
    /// minute of CPU and memory history, so those keep being read while Sweep is hidden, but
    /// only those: they are a couple of kernel calls. Network, the top process, ping and the
    /// Trash spawn processes or crawl the disk, and exist only to be looked at.
    private(set) var isForeground = false

    /// The latest CPU and memory readings, taken in either mode. Deliberately not observed:
    /// publishing `cpuLoad` every few seconds while hidden invalidated the views reading it,
    /// and those views stay alive with their windows closed, so each background tick re-ran
    /// their whole layout for nothing on screen. Health scoring reads these directly; the
    /// published values below are only updated while something is showing.
    @ObservationIgnored private(set) var liveCPU: Double = 0
    @ObservationIgnored private(set) var liveMemory: Double = 0
    @ObservationIgnored private var liveMemoryUsed: Int64 = 0

    /// Well inside HealthTrend's ten-second gap allowance, so the history never resets just
    /// because the window is closed.
    private static let backgroundInterval: TimeInterval = 5
    private static let foregroundInterval: TimeInterval = 2

    func start() {
        stop()
        sample()
        schedule()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    func setForeground(_ foreground: Bool) {
        guard foreground != isForeground else { return }
        isForeground = foreground
        guard timer != nil else { return }
        // Fresh full readings the moment something opens, rather than up to five seconds of
        // blanks; going back to the background just slows the clock.
        if foreground {
            // Network isn't read in the background, so the old counters would turn the first
            // rate into an average over however long the window was closed.
            previousNet = nil
            sample()
        }
        schedule()
    }

    private func schedule() {
        timer?.invalidate()
        let interval = isForeground ? Self.foregroundInterval : Self.backgroundInterval
        let t = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.sample() }
        }
        t.tolerance = interval * 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func sample() {
        sampleCPU()
        sampleMemory()

        if isForeground {
            if cpuLoad != liveCPU { cpuLoad = liveCPU }
            if memoryPressure != liveMemory { memoryPressure = liveMemory }
            if memoryUsed != liveMemoryUsed { memoryUsed = liveMemoryUsed }
            sampleNetwork()
            sampleTopProcess()
            if tickCount % 10 == 0 {
                samplePing()
                sampleTrash()
            }
            tickCount += 1
        }

        onSample?()
    }

    /// Walking the Trash is a disk crawl, so it runs off the main thread on the slow cadence.
    func sampleTrash() {
        guard !samplingTrash else { return }
        samplingTrash = true
        Task {
            let size = await Task.detached(priority: .utility) {
                FileUtils.size(of: FileUtils.home.appending(path: ".Trash"))
            }.value
            if trashSize != size { trashSize = size }
            samplingTrash = false
        }
    }

    /// One ping to Cloudflare's resolver, on a short timeout so a dead connection
    /// reports as offline quickly rather than stalling the sample.
    private func samplePing() {
        guard !samplingPing else { return }
        samplingPing = true
        Task {
            defer { samplingPing = false }
            let result = await Task.detached(priority: .utility) {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/sbin/ping")
                process.arguments = ["-c", "1", "-W", "1500", "-t", "2", "1.1.1.1"]
                let pipe = Pipe()
                process.standardOutput = pipe
                process.standardError = FileHandle.nullDevice

                guard (try? process.run()) != nil else { return Optional<Double>.none }
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()

                let output = String(decoding: data, as: UTF8.self)
                // Computed up front rather than mutated, so nothing is captured across the hop.
                let result: Double? = {
                    guard process.terminationStatus == 0,
                          let range = output.range(of: "time=") else { return nil }
                    return Double(output[range.upperBound...].prefix { $0.isNumber || $0 == "." })
                }()

                return result
            }.value
            pingMs = result
            pingChecked = true
        }
    }

    /// Whichever process is burning the most CPU right now, for context under the load figure.
    private func sampleTopProcess() {
        guard !samplingTopProcess else { return }
        samplingTopProcess = true
        Task {
            let name = await Task.detached(priority: .utility) { Self.readTopProcess() }.value
            if let name, topProcessName != name { topProcessName = name }
            samplingTopProcess = false
        }
    }

    private nonisolated static func readTopProcess() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/ps")
        process.arguments = ["-Aceo", "pcpu,comm", "-r"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()

        let lines = String(decoding: data, as: UTF8.self).split(separator: "\n")
        guard lines.count > 1 else { return nil }
        let parts = lines[1].split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard parts.count == 2, let percent = Double(parts[0]), percent >= 1 else {
            return ""
        }
        return "\(parts[1].trimmingCharacters(in: .whitespaces)) · \(Int(percent))%"
    }

    // MARK: - CPU

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(Self.hostPort, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let user = Double(info.cpu_ticks.0)
        let system = Double(info.cpu_ticks.1)
        let idle = Double(info.cpu_ticks.2)
        let nice = Double(info.cpu_ticks.3)
        let total = user + system + idle + nice

        // Ticks are cumulative since boot, so only the delta between samples means anything.
        // Two samples milliseconds apart (opening the panel fires one, and so does its disk
        // refresh) span a tick or two, which reads as 0% or 100%. Those keep the last reading
        // and leave the baseline alone so the next real interval is measured in full.
        let now = ProcessInfo.processInfo.systemUptime
        if let previous = previousCPU {
            guard now - previous.at >= 0.5 else { return }
            let idleDelta = idle - previous.idle
            let totalDelta = total - previous.total
            if totalDelta > 0 {
                liveCPU = max(0, min(1, 1 - idleDelta / totalDelta))
            }
        }
        previousCPU = (idle, total, now)
    }

    // MARK: - Memory

    private func sampleMemory() {
        var stats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(Self.hostPort, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }

        let pageSize = Int64(vm_kernel_page_size)
        let used = (Int64(stats.active_count) + Int64(stats.wire_count)
                    + Int64(stats.compressor_page_count)) * pageSize
        liveMemoryUsed = used
        liveMemory = memoryTotal > 0 ? min(1, Double(used) / Double(memoryTotal)) : 0
    }

    // MARK: - Network

    private func sampleNetwork() {
        var inBytes: UInt64 = 0
        var outBytes: UInt64 = 0

        var addresses: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&addresses) == 0, let first = addresses else { return }
        defer { freeifaddrs(addresses) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let name = String(cString: current.pointee.ifa_name)
            // Physical interfaces only — loopback and virtual ones would double-count.
            if current.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK),
               name.hasPrefix("en") || name.hasPrefix("bridge"),
               let data = current.pointee.ifa_data?.assumingMemoryBound(to: if_data.self) {
                inBytes += UInt64(data.pointee.ifi_ibytes)
                outBytes += UInt64(data.pointee.ifi_obytes)
            }
            pointer = current.pointee.ifa_next
        }

        let now = Date()
        if let previous = previousNet {
            let seconds = now.timeIntervalSince(previous.at)
            if seconds > 0.2 {
                // These counters reset when the machine wakes or an interface disappears, so
                // the new total can be lower than the old one. Wrapping subtraction would turn
                // that into a number near UInt64.max rather than something negative, which is
                // why clamping the result afterwards never caught it.
                downloadRate = rate(from: previous.inBytes, to: inBytes, over: seconds)
                uploadRate = rate(from: previous.outBytes, to: outBytes, over: seconds)
            }
        }
        previousNet = (inBytes, outBytes, now)
    }

    /// Bytes per second between two counter readings, or zero if the counter went backwards.
    private func rate(from previous: UInt64, to current: UInt64, over seconds: TimeInterval) -> Int64 {
        guard current >= previous, seconds > 0 else { return 0 }
        let value = Double(current - previous) / seconds
        guard value.isFinite, value > 0 else { return 0 }
        // Converting a Double larger than Int64.max is a runtime trap, not an overflow.
        return Int64(min(value, Double(Int64.max / 2)))
    }
}

func formatRate(_ bytesPerSecond: Int64) -> String {
    formatBytes(bytesPerSecond) + "/s"
}
