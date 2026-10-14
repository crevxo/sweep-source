import Foundation

struct HealthAssessment: Equatable {
    var sustainedCPU = false
    var memoryStrained = false
    var cpuAverage: Double = 0
    /// macOS's own memory pressure over the window: 0 normal, 0.5 warning, 1 critical.
    var pressureAverage: Double = 0
    var warmingUp = true
}

/// Uses a minute of continuous observations. A wake or a sampling gap starts a new window.
struct HealthTrend {
    private struct Sample { var at: TimeInterval; var cpu: Double; var memory: Double; var pressure: Double; var swap: Int64 }
    private var samples: [Sample] = []

    mutating func record(cpu: Double, memory: Double, pressure: Double, swap: Int64,
                         at: TimeInterval = ProcessInfo.processInfo.systemUptime) -> HealthAssessment {
        if let last = samples.last, at - last.at > 10 || at < last.at { samples = [] }
        samples.append(Sample(at: at, cpu: cpu, memory: memory, pressure: pressure, swap: swap))
        samples.removeAll { at - $0.at > 65 }
        let count = Double(samples.count)
        let cpuAverage = samples.reduce(0) { $0 + $1.cpu } / count
        let pressureAverage = samples.reduce(0) { $0 + $1.pressure } / count
        guard let first = samples.first, at - first.at >= 60 else {
            return HealthAssessment(cpuAverage: cpuAverage, pressureAverage: pressureAverage)
        }
        let busy = samples.filter { $0.cpu > 0.8 }.count
        let highMemory = samples.filter { $0.memory > 0.85 || $0.pressure >= 0.5 }.count
        return HealthAssessment(sustainedCPU: Double(busy) / count >= 0.9,
            memoryStrained: Double(highMemory) / count >= 0.9 && swap - first.swap > 64 * 1024 * 1024,
            cpuAverage: cpuAverage, pressureAverage: pressureAverage, warmingUp: false)
    }
}
