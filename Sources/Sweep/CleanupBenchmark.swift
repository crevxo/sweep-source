import Foundation
import Darwin

/// Scan-only entry point. No AppModel, cleanup worker, network updater or individual file names.
enum CleanupBenchmark {
    struct Category: Codable {
        let group: String
        let rows: Int
        let foundBytes: Int64
        let selectedBytes: Int64
    }

    struct Result: Codable {
        let seconds: Double
        let peakRSSBytes: Int64
        let foundBytes: Int64
        let selectedBytes: Int64
        let selectedRows: Int
        let protectedSelections: Int
        let scope: String
        let categories: [Category]
    }

    static func measure(includeOrphans: Bool) async -> Result {
        let start = ProcessInfo.processInfo.systemUptime
        let junk = await JunkScanner.scan { _, _ in }
        let orphans = includeOrphans ? await OrphanScanner.scan { _, _ in } : []
        let groups = SelectionMemory().applying(to: ScanResults.unique(junk + orphans))
        let seconds = ProcessInfo.processInfo.systemUptime - start
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        let selected = groups.flatMap(\.items).filter(\.selected)
        let protected = selected.filter { ([$0.url] + $0.extraURLs).contains(where: SafetyList.isProtected) }
        let categories = groups.map {
            Category(group: $0.name, rows: $0.items.count, foundBytes: $0.total, selectedBytes: $0.selectedTotal)
        }
        return Result(seconds: seconds, peakRSSBytes: Int64(usage.ru_maxrss),
                      foundBytes: groups.reduce(0) { $0 + $1.total },
                      selectedBytes: groups.reduce(0) { $0 + $1.selectedTotal },
                      selectedRows: selected.count, protectedSelections: protected.count,
                      scope: includeOrphans ? "cleanup" : "junk", categories: categories)
    }
}
