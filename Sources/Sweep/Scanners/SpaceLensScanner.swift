import Foundation

/// Measures a folder and everything under it in one pass, keeping the listing of each folder
/// worth opening so walking down the map afterwards needs no more measuring.
enum SpaceLensScanner {
    /// Walking a whole home folder is unbounded work, so the pass gets a budget and reports
    /// whatever it managed to measure rather than spinning indefinitely. Folders it did not
    /// finish are left out of the index and measured when opened.
    private static let budget: TimeInterval = 45
    /// Smaller folders measure instantly when opened, so they are not worth holding in memory.
    private static let smallestIndexedFolder: Int64 = 5 * 1024 * 1024
    private static let largestIndexedListing = 5_000
    private static let largestReturnedListing = 20_000
    /// About 20 MB of listings. On 8 GB of RAM the map must not cost more than it shows.
    static let indexedNodeLimit = 60_000

    struct Tree: Sendable {
        var nodes: [SpaceNode]
        var index: [URL: [SpaceNode]]
        var complete: Bool
        var folders: [String: Int64]
    }

    /// Keeps the listings of the biggest folders once the limit is passed. A walk finishes the
    /// smallest, deepest folders first, so stopping at the limit would keep the wrong ones.
    private final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var folders: [(url: URL, nodes: [SpaceNode], size: Int64)] = []
        private var count = 0
        private let limit: Int
        private var sizes: [String: Int64] = [:]

        init(limit: Int) { self.limit = limit }

        func addSize(_ url: URL, size: Int64) {
            lock.withLock {
                sizes[url.path] = size
                // At most 4,000 sizes during the walk, trimmed to the biggest 2,000 on return.
                if sizes.count >= SpaceGrowth.folderLimit * 2 { sizes = SpaceGrowth.biggest(sizes) }
            }
        }

        func folderSizes() -> [String: Int64] {
            lock.withLock { SpaceGrowth.biggest(sizes) }
        }

        func add(_ url: URL, nodes: [SpaceNode], size: Int64) {
            lock.withLock {
                folders.append((url, nodes, size))
                count += nodes.count
                if count > limit * 2 { trim() }
            }
        }

        private func trim() {
            folders.sort { $0.size > $1.size }
            var kept = 0
            folders = Array(folders.prefix { folder in
                kept += folder.nodes.count
                return kept <= limit
            })
            count = folders.reduce(0) { $0 + $1.nodes.count }
        }

        func index() -> [URL: [SpaceNode]] {
            lock.withLock {
                trim()
                return Dictionary(uniqueKeysWithValues: folders.map { ($0.url, $0.nodes) })
            }
        }
    }

    private static let keys: [URLResourceKey] = [
        .isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey
    ]
    private static let keySet = Set(keys)

    static func scan(_ directory: URL, smallestIndexedFolder: Int64 = smallestIndexedFolder,
                     progress: @escaping ProgressReport) async -> Tree {
        await ScanWork.run {
            let deadline = Date().addingTimeInterval(budget)
            let collector = Collector(limit: indexedNodeLimit)
            let measured = measure(directory, depth: 0, smallest: smallestIndexedFolder,
                                   deadline: deadline, collector: collector, progress: progress)
            return Tree(nodes: measured.nodes, index: collector.index(),
                        complete: measured.complete && !ScanWork.isCancelled && Date() < deadline,
                        folders: collector.folderSizes())
        }
    }

    /// `nodes` is this folder's listing, biggest first. `complete` is false if the walk under it
    /// was cancelled or ran out of time, so its sizes cannot be trusted for the index.
    private static func measure(_ folder: URL, depth: Int, smallest: Int64, deadline: Date,
                                collector: Collector, progress: ProgressReport?)
        -> (nodes: [SpaceNode], size: Int64, complete: Bool) {
        guard !ScanWork.isCancelled, Date() < deadline else { return ([], 0, false) }
        // A folder macOS will not let us read looks the same however often it is asked, so it
        // counts as finished rather than making every folder above it look unfinished.
        guard let children = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        else { return ([], 0, true) }

        var nodes = [SpaceNode?](repeating: nil, count: children.count)
        var incomplete = false
        let lock = NSLock()
        let cancellation = ScanWork.cancellation
        var finished = 0

        func visit(_ index: Int) {
            guard !ScanWork.isCancelled, Date() < deadline else {
                lock.withLock { incomplete = true }
                return
            }
            let child = children[index]
            guard let values = try? child.resourceValues(forKeys: keySet) else { return }
            var size: Int64 = 0
            let isFolder = values.isDirectory == true && values.isSymbolicLink != true
            if isFolder {
                // The pool matters: without it every URL in the walk stays alive until the end,
                // and the scan peaked over 700 MB.
                let inner = autoreleasepool {
                    measure(child, depth: depth + 1, smallest: smallest, deadline: deadline,
                            collector: collector, progress: nil)
                }
                size = inner.size
                if !inner.complete { lock.withLock { incomplete = true } }
            } else if values.isRegularFile == true {
                size = Int64(values.totalFileAllocatedSize ?? values.fileSize ?? 0)
            }
            lock.withLock {
                if size > 0 {
                    nodes[index] = SpaceNode(name: child.lastPathComponent, url: child, size: size, isDirectory: isFolder)
                }
                finished += 1
                progress?("\(finished) of \(children.count) folders", Double(finished) / Double(max(1, children.count)))
            }
        }

        // Only the top levels fan out: that is where the big, independent folders are.
        if depth < 2 {
            DispatchQueue.concurrentPerform(iterations: children.count) { index in
                ScanWork.$cancellation.withValue(cancellation) { visit(index) }
            }
        } else {
            children.indices.forEach(visit)
        }

        let listing = nodes.compactMap { $0 }.sorted { $0.size > $1.size }
        let total = listing.reduce(0) { $0 + $1.size }
        if !incomplete, depth > 0 { collector.addSize(folder, size: total) }
        if !incomplete, depth > 0, total >= smallest, listing.count <= largestIndexedListing {
            collector.add(folder, nodes: listing, size: total)
        }
        // One enormous folder should not hold every entry in memory; its total still counts them.
        return (Array(listing.prefix(largestReturnedListing)), total, !incomplete)
    }
}
