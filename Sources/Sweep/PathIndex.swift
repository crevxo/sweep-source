import Foundation

/// A scan-local index. Resolve each path once, then compare whole path components in memory.
struct PathIndex {
    private var paths: Set<String>
    private var parents: Set<String>

    static func canonical(_ url: URL) -> String {
        SafetyList.pathKey(url.standardizedFileURL.resolvingSymlinksInPath().path)
    }

    init(_ urls: [URL]) {
        self.init(canonicalPaths: urls.map(Self.canonical))
    }

    init(canonicalPaths: [String]) {
        paths = Set(canonicalPaths)
        var parents = Set<String>()
        for path in paths {
            var parent = (path as NSString).deletingLastPathComponent
            while !parent.isEmpty {
                parents.insert(parent)
                if parent == "/" { break }
                parent = (parent as NSString).deletingLastPathComponent
            }
        }
        self.parents = parents
    }

    func overlaps(_ url: URL) -> Bool { overlaps(canonicalPath: Self.canonical(url)) }

    mutating func insert(_ url: URL) {
        let path = Self.canonical(url)
        paths.insert(path)
        var parent = (path as NSString).deletingLastPathComponent
        while !parent.isEmpty {
            parents.insert(parent)
            if parent == "/" { break }
            parent = (parent as NSString).deletingLastPathComponent
        }
    }

    func overlaps(canonicalPath: String) -> Bool {
        if parents.contains(canonicalPath) { return true }
        var path = canonicalPath
        while !path.isEmpty {
            if paths.contains(path) { return true }
            if path == "/" { break }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }
}
