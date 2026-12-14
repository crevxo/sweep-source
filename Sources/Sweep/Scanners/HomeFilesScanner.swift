import Foundation

/// Smart Care needs both duplicates and large files, and both come from walking every file
/// in the home folder. This walks it once and hands each file to both scanners.
enum HomeFilesScanner {
    struct Result: Sendable {
        var duplicates: [ScanGroup]
        var clutter: [ScanGroup]
    }

    static func scan(progress: @escaping ProgressReport) async -> Result {
        await ScanWork.run {
            var duplicates = DuplicateScanner.Collector()
            var clutter = ClutterScanner.Collector()
            FileUtils.walkHome(extraSkips: ["Developer"]) { label in
                progress(label, -1)
            } onFile: { url, values in
                duplicates.add(url, values)
                clutter.add(url, values)
            }
            if ScanWork.isCancelled { return Result(duplicates: [], clutter: []) }
            return Result(duplicates: duplicates.groups(progress: progress), clutter: clutter.groups())
        }
    }
}
