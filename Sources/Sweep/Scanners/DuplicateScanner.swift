import Foundation
import CryptoKit

/// Finds files that are byte-for-byte identical. Grouping by size first means only genuine
/// candidates ever get hashed, which keeps a whole-home scan tolerable.
enum DuplicateScanner {
    static let minimumSize: Int64 = 1024 * 1024   // ignore anything under 1 MB
    /// Photos worth grouping are usually well under the 1 MB duplicate threshold.
    static let imageMinimumSize: Int64 = 80 * 1024

    static func scan(progress: @escaping ProgressReport) async -> [ScanGroup] {
        await ScanWork.run { run(progress: progress) }
    }

    private static func run(progress: @escaping ProgressReport) -> [ScanGroup] {
        var bySize: [Int64: [URL]] = [:]
        var images: [(url: URL, size: Int64)] = []

        FileUtils.walkHome(extraSkips: ["Developer"]) { label in
            progress(label, -1)
        } onFile: { url, values in
            guard let size = values.fileSize else { return }

            // Images are collected separately and at a lower threshold: a re-exported photo
            // is rarely the same byte size, so the size-bucket trick cannot find it.
            if ImageHash.supportedExtensions.contains(url.pathExtension.lowercased()),
               size >= imageMinimumSize {
                images.append((url, Int64(size)))
            }

            guard Int64(size) >= minimumSize else { return }
            bySize[Int64(size), default: []].append(url)
        }

        // Only sizes with more than one file can possibly contain duplicates.
        let candidates = bySize.filter { $0.value.count > 1 }
        var groups: [ScanGroup] = []
        var processed = 0
        /// Exact duplicates are reported first; the image pass must not list them again.
        var matchedPaths = Set<String>()

        for (size, urls) in candidates {
            if ScanWork.isCancelled { return [] }
            processed += 1
            progress("Comparing \(urls.count) files of \(formatBytes(size))",
                     Double(processed) / Double(max(1, candidates.count)))

            for matches in confirmedDuplicates(urls) {
                matches.forEach { matchedPaths.insert($0.path) }
                // Keep the oldest copy — usually the original — and offer the rest.
                let sorted = matches.sorted {
                    (FileUtils.lastModified($0) ?? .distantPast) < (FileUtils.lastModified($1) ?? .distantPast)
                }
                guard let fingerprint = fingerprint(sorted[0]) else { continue }
                let items = sorted.enumerated().map { index, url in
                    ScanItem(
                        name: url.lastPathComponent,
                        url: url,
                        size: size,
                        detail: shortPath(url) + (index == 0 ? "  ·  keeping this one" : ""),
                        selected: index > 0,
                        isKeeper: index == 0,
                        duplicateFingerprint: fingerprint
                    )
                }
                groups.append(ScanGroup(
                    name: sorted[0].lastPathComponent,
                    icon: "doc.on.doc.fill",
                    note: "\(matches.count) identical copies · \(formatBytes(size)) each",
                    items: items,
                    expanded: true,
                    duplicateKind: .exact
                ))
            }
        }

        progress("Comparing images", 0.9)
        let imageGroups = similarImageGroups(images, alreadyMatched: matchedPaths)

        // Capped separately: image sets are far smaller in bytes than file duplicates, so a
        // single combined limit would sort them last and silently drop every one of them.
        groups.sort { $0.selectedTotal > $1.selectedTotal }
        var results = Array(groups.prefix(150))
        results += imageGroups.sorted { $0.selectedTotal > $1.selectedTotal }.prefix(100)
        return results
    }

    // MARK: - Visually similar images

    /// Groups images whose appearance matches, even though their bytes do not.
    static func similarImageGroups(
        _ images: [(url: URL, size: Int64)],
        alreadyMatched: Set<String>
    ) -> [ScanGroup] {
        // Keep this pass bounded on large photo libraries; the UI discloses the limit.
        let candidates = Array(images.filter { !alreadyMatched.contains($0.url.path) }.prefix(2_000))
        guard candidates.count > 1 else { return [] }

        // Hashing decodes a thumbnail per file, so it is worth doing in parallel.
        let cancellation = ScanWork.cancellation
        var hashes = [UInt64?](repeating: nil, count: candidates.count)
        hashes.withUnsafeMutableBufferPointer { buffer in
            DispatchQueue.concurrentPerform(iterations: candidates.count) { index in
                if cancellation?.isCancelled != true {
                    buffer[index] = autoreleasepool { ImageHash.hash(of: candidates[index].url) }
                }
            }
        }

        var used = Set<Int>()
        var groups: [ScanGroup] = []

        for i in candidates.indices {
            if ScanWork.isCancelled { return [] }
            guard !used.contains(i), hashes[i] != nil else { continue }
            var cluster = [i]

            for j in (i + 1)..<candidates.count {
                if ScanWork.isCancelled { return [] }
                guard !used.contains(j), let other = hashes[j] else { continue }
                // Checked against every member, not just the first. Comparing only to the
                // seed lets two images sit twice the threshold apart in the same group.
                let matchesAll = cluster.allSatisfy { member in
                    guard let existing = hashes[member] else { return false }
                    return ImageHash.distance(existing, other) <= ImageHash.similarThreshold
                }
                if matchesAll { cluster.append(j) }
            }
            guard cluster.count > 1 else { continue }
            cluster.forEach { used.insert($0) }

            // Keep the largest copy, which is normally the highest quality original.
            let sorted = cluster.sorted { candidates[$0].size > candidates[$1].size }
            let items = sorted.enumerated().map { position, index -> ScanItem in
                let entry = candidates[index]
                return ScanItem(
                    name: entry.url.lastPathComponent,
                    url: entry.url,
                    size: entry.size,
                    detail: shortPath(entry.url) + (position == 0 ? "  ·  keeping this one (largest)" : ""),
                    selected: false,
                    isKeeper: position == 0
                )
            }

            groups.append(ScanGroup(
                name: candidates[sorted[0]].url.lastPathComponent,
                icon: "photo.stack.fill",
                note: "\(cluster.count) similar pictures · compared up to 2,000 images · review before removing",
                items: items,
                duplicateKind: .similar
            ))
        }
        return groups
    }

    /// A short prefix rejects obvious mismatches; only full-file hashes establish equality.
    static func confirmedDuplicates(_ urls: [URL]) -> [[URL]] {
        var prefixes: [SHA256.Digest: [URL]] = [:]
        for url in urls {
            if ScanWork.isCancelled { return [] }
            guard let handle = try? FileHandle(forReadingFrom: url) else { continue }
            defer { try? handle.close() }
            guard let data = try? handle.read(upToCount: 64 * 1024), !data.isEmpty else { continue }
            prefixes[SHA256.hash(data: data), default: []].append(url)
        }
        var result: [[URL]] = []
        for candidates in prefixes.values where candidates.count > 1 {
            var hashes: [String: [URL]] = [:]
            for url in candidates {
                if ScanWork.isCancelled { return [] }
                guard let hash = fingerprint(url) else { continue }
                hashes[hash, default: []].append(url)
            }
            result += hashes.values.filter { $0.count > 1 }
        }
        return result
    }

    /// Hash every byte. A read failure or a file changing during hashing invalidates the result.
    static func fingerprint(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        guard let before = try? url.resourceValues(forKeys: keys), let size = before.fileSize else { return nil }
        var hasher = SHA256()
        var bytesRead = 0
        do {
            while true {
                if ScanWork.isCancelled { return nil }
                guard let data = try handle.read(upToCount: 1024 * 1024), !data.isEmpty else { break }
                bytesRead += data.count
                hasher.update(data: data)
            }
            let after = try url.resourceValues(forKeys: keys)
            guard bytesRead == size, after.fileSize == size,
                  before.contentModificationDate == after.contentModificationDate else { return nil }
        } catch { return nil }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func shortPath(_ url: URL) -> String {
        FileUtils.displayPath(url.deletingLastPathComponent())
    }
}
