import Foundation

/// One removable thing found by a scan.
struct ScanItem: Identifiable, Hashable {
    var agent: LaunchAgentInfo?
    let id = UUID()
    var name: String
    var url: URL
    var size: Int64
    var detail: String? = nil
    var selected: Bool
    /// True when the Trash cannot hold it (emptying the Trash itself).
    var permanentDelete: Bool = false
    /// The copy Sweep recommends keeping. This is guidance, not a lock: the user may
    /// deliberately select every copy after seeing the all-copies warning.
    var isKeeper: Bool = false
    /// Additional paths this row stands for. A curated leftover set is several folders shown
    /// as one app, so `size` covers all of them and all of them must go together.
    var extraURLs: [URL] = []
    var snapshots: [URL: FileSnapshot] = [:]
    var duplicateFingerprint: String? = nil

    init(name: String, url: URL, size: Int64, detail: String? = nil, selected: Bool,
         permanentDelete: Bool = false, isKeeper: Bool = false, extraURLs: [URL] = [],
         snapshot: FileSnapshot? = nil, duplicateFingerprint: String? = nil) {
        self.name = name
        self.url = url
        self.size = size
        self.detail = detail
        self.selected = selected
        self.permanentDelete = permanentDelete
        self.isKeeper = isKeeper
        self.extraURLs = extraURLs
        self.duplicateFingerprint = duplicateFingerprint
        for path in [url] + extraURLs { snapshots[path] = path == url ? snapshot ?? FileSnapshot.read(path) : FileSnapshot.read(path) }
    }

    var sizeIsEstimated: Bool { snapshots.values.contains { $0.isDirectory } }
}

/// A group of items shown as one collapsible row.
struct ScanGroup: Identifiable {
    let id = UUID()
    var name: String
    var icon: String
    var note: String?
    var items: [ScanItem]
    var expanded: Bool = false
    var duplicateKind: DuplicateKind? = nil
    var isAppCache = false
    var isBackgroundHelpers = false

    var total: Int64 { items.reduce(0) { $0 + $1.size } }
    var selectedTotal: Int64 { items.lazy.filter(\.selected).reduce(0) { $0 + $1.size } }
    var allSelected: Bool {
        !items.isEmpty && items.allSatisfy(\.selected)
    }
    var noneSelected: Bool { items.allSatisfy { !$0.selected } }
}

enum DuplicateKind: String { case exact = "Exact copies", similar = "Similar pictures" }

/// An installed app plus everything it left lying around.
struct AppEntry: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var url: URL
    var bundleID: String?
    var version: String?
    /// A plain-language summary supplied by the app or Spotlight, if either has one.
    var summary: String?
    var size: Int64
    var lastUsed: Date?
    var leftovers: [URL] = [] {
        didSet { leftoverSnapshots = Dictionary(leftovers.compactMap { url in FileSnapshot.read(url).map { (url, $0) } }, uniquingKeysWith: { first, _ in first }) }
    }
    var leftoverSize: Int64 = 0
    var sharedFiles: [URL] = []
    var ownershipVerified = true
    var settingsSize: Int64 = 0
    var snapshot: FileSnapshot?
    var leftoverSnapshots: [URL: FileSnapshot] = [:]

    init(name: String, url: URL, bundleID: String?, version: String?, summary: String?, size: Int64, lastUsed: Date?) {
        self.name = name
        self.url = url
        self.bundleID = bundleID
        self.version = version
        self.summary = summary
        self.size = size
        self.lastUsed = lastUsed
        snapshot = FileSnapshot.read(url)
    }

    var totalSize: Int64 { size + leftoverSize }

    var lastUsedText: String {
        // Unknown, not never: macOS keeps no reliable record of a first open.
        guard let lastUsed else { return "Last use unknown" }
        let days = Calendar.current.dateComponents([.day], from: lastUsed, to: Date()).day ?? 0
        switch days {
        case ..<1:   return "Opened today"
        case 1:      return "Opened yesterday"
        case 2..<30: return "Opened \(days) days ago"
        case 30..<365:
            let m = days / 30
            return "Opened \(m) month\(m == 1 ? "" : "s") ago"
        default:
            let y = days / 365
            return "Opened \(y) year\(y == 1 ? "" : "s") ago"
        }
    }

    var isStale: Bool {
        guard let lastUsed else { return false }
        return Date().timeIntervalSince(lastUsed) > 60 * 60 * 24 * 180
    }
}

/// One row in the Space Lens drill-down.
struct SpaceNode: Identifiable, Hashable {
    let id = UUID()
    var name: String
    var url: URL
    var size: Int64
    var isDirectory: Bool
    var selected: Bool = false
    var snapshot: FileSnapshot?

    init(name: String, url: URL, size: Int64, isDirectory: Bool, selected: Bool = false) {
        self.name = name
        self.url = url
        self.size = size
        self.isDirectory = isDirectory
        self.selected = selected
        snapshot = FileSnapshot.read(url)
    }
}

/// What a scan reports back while it runs. `fraction` is -1 when the work cannot be counted ahead of time.
struct ScanTick: Equatable {
    var label: String
    var fraction: Double = -1
    var isDeterminate: Bool { fraction >= 0 }
}

typealias ProgressReport = @Sendable (String, Double) -> Void

enum ScanState: Equatable {
    case idle
    case scanning(ScanTick)
    case done
}

/// What the finish screen reports back to the user, in outcomes rather than operations.
struct CleanupSummary: Equatable {
    var freed: Int64
    var itemCount: Int
    var verb: String            // "Cleaned up" or "Uninstalled"
    var detail: String          // plain-language line about what actually went
    /// Bytes sitting in the Trash as a result. Disk space is not actually reclaimed
    /// until the Trash is emptied, and the finish screen must not pretend otherwise.
    var pendingInTrash: Int64 = 0
}
