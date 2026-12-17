import Foundation
import Darwin

/// Curated per-app leftover paths, taken from Homebrew's cask definitions.
///
/// Guessing an app's support folders from its name and bundle ID catches the well-behaved
/// apps and misses the rest. Homebrew's `zap` stanzas are hand-maintained lists of exactly
/// what each app leaves behind — around 16,500 paths across 3,800 apps — so Sweep ships a
/// distilled copy and looks the app up instead of guessing.
enum CaskCatalog {

    /// App bundle file name ("Spotify.app") to the paths it is known to leave behind.
    private static let catalog: [String: [String]] = {
        guard let url = Bundle.main.url(forResource: "cask-leftovers", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let parsed = try? JSONDecoder().decode([String: [String]].self, from: data)
        else { return [:] }
        return parsed
    }()

    static var appCount: Int { catalog.count }

    static var isLoaded: Bool { !catalog.isEmpty }

    /// Known leftover locations for an app, resolved against the real filesystem.
    /// Only paths that actually exist are returned.
    static func leftovers(forAppNamed appFileName: String) -> [URL] {
        guard let patterns = catalog[appFileName] else { return [] }
        return patterns.flatMap(resolve)
    }

    // Sweeping every app's wildcard parents opens unrelated protected folders.
    // Only the explicit uninstaller needs those broad vendor-specific patterns.
    static func orphanCandidates(forAppNamed name: String) -> [URL] {
        (catalog[name] ?? []).filter(hasFixedParent).flatMap(resolve)
    }

    static func hasFixedParent(_ pattern: String) -> Bool {
        let parent = (pattern as NSString).deletingLastPathComponent
        return !parent.contains("*") && !parent.contains("?")
    }

    static func overlaps(_ first: URL, _ second: URL) -> Bool {
        let a = first.standardizedFileURL.resolvingSymlinksInPath().path
        let b = second.standardizedFileURL.resolvingSymlinksInPath().path
        return a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/")
    }

    /// Every app in the catalog, for spotting leftovers whose app is long gone.
    static var allAppNames: [String] { Array(catalog.keys) }

    // MARK: - Path resolution

    /// Cask paths use "~" and may contain shell globs, which have to be expanded before use.
    private static func resolve(_ pattern: String) -> [URL] {
        var path = pattern
        guard path.hasPrefix("~/") else { return [] }   // user-scoped paths only
        path = FileUtils.home.path(percentEncoded: false)
            + String(path.dropFirst(2)).addingPrefixSlashIfNeeded()

        guard path.contains("*") || path.contains("?") else {
            let url = URL(fileURLWithPath: path)
            return FileUtils.exists(url) ? [url] : []
        }
        return expandGlob(path)
    }

    private static func expandGlob(_ pattern: String) -> [URL] {
        var results = glob_t()
        defer { globfree(&results) }

        guard glob(pattern, 0, nil, &results) == 0 else { return [] }
        var urls: [URL] = []
        for index in 0..<Int(results.gl_pathc) {
            guard let raw = results.gl_pathv[index] else { continue }
            urls.append(URL(fileURLWithPath: String(cString: raw)))
        }
        return urls
    }
}

private extension String {
    func addingPrefixSlashIfNeeded() -> String {
        hasPrefix("/") ? self : "/" + self
    }
}
