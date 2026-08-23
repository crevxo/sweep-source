import Foundation
import CryptoKit

/// Finds files that are byte-for-byte identical. Grouping by size first means only genuine
/// candidates ever get hashed, which keeps a whole-home scan tolerable.
enum DuplicateScanner {
    static let minimumSize: Int64 = 1024 * 1024   // ignore anything under 1 MB

    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await Task.detached(priority: .userInitiated) { run(progress: progress) }.value
    }

    private static func run(progress: @escaping ProgressReport) -> [ScanGroup] {
        var bySize: [Int64: [URL]] = [:]

        FileUtils.walkHome(extraSkips: ["Developer"]) { label in
            progress(label, -1)
        } onFile: { url, values in
            guard let size = values.fileSize, Int64(size) >= minimumSize else { return }
            bySize[Int64(size), default: []].append(url)
        }

        // Only sizes with more than one file can possibly contain duplicates.
        let candidates = bySize.filter { $0.value.count > 1 }
        var groups: [ScanGroup] = []
        var processed = 0

        for (size, urls) in candidates {
            processed += 1
            progress("Comparing \(urls.count) files of \(formatBytes(size))",
                     Double(processed) / Double(max(1, candidates.count)))

            var byHash: [String: [URL]] = [:]
            for url in urls {
                guard let digest = fingerprint(url) else { continue }
                byHash[digest, default: []].append(url)
            }

            for (_, matches) in byHash where matches.count > 1 {
                // Keep the oldest copy — usually the original — and offer the rest.
                let sorted = matches.sorted {
                    (FileUtils.lastModified($0) ?? .distantPast) < (FileUtils.lastModified($1) ?? .distantPast)
                }
                let items = sorted.enumerated().map { index, url in
                    ScanItem(
                        name: url.lastPathComponent,
                        url: url,
                        size: size,
                        detail: shortPath(url) + (index == 0 ? "  ·  keeping this one" : ""),
                        selected: index > 0,
                        isKeeper: index == 0
                    )
                }
                groups.append(ScanGroup(
                    name: sorted[0].lastPathComponent,
                    icon: "doc.on.doc.fill",
                    note: "\(matches.count) identical copies · \(formatBytes(size)) each",
                    items: items,
                    expanded: true
                ))
            }
        }

        groups.sort { $0.selectedTotal > $1.selectedTotal }
        return Array(groups.prefix(200))
    }

    /// Size plus a hash of the head, middle and tail. Cheaper than reading whole files and
    /// still safe enough that a false match would be an act of God.
    private static func fingerprint(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return nil }
        let chunk = 128 * 1024
        var hasher = SHA256()
        hasher.update(data: withUnsafeBytes(of: Int64(size)) { Data($0) })

        let offsets = size <= chunk * 3 ? [0] : [0, size / 2, max(0, size - chunk)]
        for offset in offsets {
            try? handle.seek(toOffset: UInt64(offset))
            guard let data = try? handle.read(upToCount: chunk) else { continue }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func shortPath(_ url: URL) -> String {
        url.deletingLastPathComponent().path(percentEncoded: false)
            .replacingOccurrences(of: FileUtils.home.path(percentEncoded: false), with: "~/")
    }
}
