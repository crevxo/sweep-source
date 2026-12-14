import Foundation

/// Combines progress from scans running side by side into the one bar on screen. Each
/// stream owns an equal share of the bar; a stream that cannot measure its progress yet
/// (it reports a negative fraction) holds its share where it last was.
final class SplitProgress: @unchecked Sendable {
    private let report: ProgressReport
    private let lock = NSLock()
    private var fractions: [Double]

    init(_ report: @escaping ProgressReport, streams: Int) {
        self.report = report
        fractions = Array(repeating: 0, count: streams)
    }

    func stream(_ index: Int) -> ProgressReport {
        { [self] label, fraction in
            let overall = lock.withLock {
                if fraction >= 0 { fractions[index] = min(1, max(fractions[index], fraction)) }
                return fractions.reduce(0, +) / Double(fractions.count)
            }
            report(label, overall)
        }
    }

    /// Maps a scan's own 0...1 onto part of a stream, so scans run one after another inside
    /// a stream each fill their own stretch of it.
    static func slice(_ report: @escaping ProgressReport, _ start: Double, _ span: Double) -> ProgressReport {
        { label, fraction in report(label, fraction < 0 ? -1 : start + fraction * span) }
    }
}
