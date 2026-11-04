import Foundation
import Darwin

enum OldProjectFiles {
    static let proofFiles: [String: Set<String>] = [
        "node_modules": ["package.json"],
        ".build": ["Package.swift"],
        "target": ["Cargo.toml"],
        "Pods": ["Podfile"],
        ".venv": ["pyproject.toml", "requirements.txt"],
        "venv": ["pyproject.toml", "requirements.txt"]
    ]

    static func isRebuildable(_ name: String, beside files: Set<String>) -> Bool {
        proofFiles[name]?.isDisjoint(with: files) == false
    }

    static func isOld(_ lastChanged: Date?, now: Date) -> Bool {
        guard let lastChanged else { return false }
        return lastChanged <= now.addingTimeInterval(-90 * 86_400)
    }

    static func detail(_ lastChanged: Date, now: Date) -> String {
        let months = max(1, Int(now.timeIntervalSince(lastChanged) / (30 * 86_400)))
        return "Untouched for \(months) month\(months == 1 ? "" : "s") · rebuilds on its own"
    }

    // No persisted data. Keep at most 1,000 result rows and six candidates per project.
    static let itemLimit = 1_000

    static func scan(home: URL, deadline: Date, now: Date = Date()) -> [ScanItem] {
        var items: [ScanItem] = []
        func stopped() -> Bool {
            ScanWork.isCancelled || Date() >= deadline || items.count >= itemLimit
        }
        func inspect(_ project: URL) {
            guard !stopped() else { return }
            let candidates = proofFiles.keys.sorted().compactMap { name -> URL? in
                let folder = project.appendingPathComponent(name)
                guard FileSnapshot.read(folder)?.isDirectory == true,
                      hasProof(name, in: project), !SafetyList.isProtected(folder) else { return nil }
                return folder
            }
            guard !candidates.isEmpty,
                  let changed = lastChange(in: project, deadline: deadline, now: now) else { return }
            for folder in candidates {
                guard !stopped() else { break }
                let size = FileUtils.size(of: folder, deadline: deadline)
                guard size > 0, !ScanWork.isCancelled else { continue }
                items.append(ScanItem(name: "\(project.lastPathComponent) · \(folder.lastPathComponent)",
                    url: folder, size: size, detail: detail(changed, now: now), selected: false))
            }
        }

        for name in ["Developer", "Documents", "Desktop", "Projects"] {
            guard !stopped() else { break }
            let root = home.appendingPathComponent(name)
            guard FileSnapshot.read(root)?.isDirectory == true,
                  !SafetyList.blocksTraversal(root) else { continue }
            inspect(root)
            guard !stopped(), let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for case let project as URL in walker {
                if stopped() { break }
                guard let snapshot = FileSnapshot.read(project) else { walker.skipDescendants(); continue }
                guard snapshot.isDirectory else { walker.skipDescendants(); continue }
                if proofFiles[project.lastPathComponent] != nil || SafetyList.blocksTraversal(project) {
                    walker.skipDescendants()
                    continue
                }
                // A candidate folder is one level below its project, at most five below the root.
                if walker.level >= 4 { walker.skipDescendants() }
                inspect(project)
            }
        }
        return items
    }

    private static func hasProof(_ name: String, in project: URL) -> Bool {
        guard let proofs = proofFiles[name] else { return false }
        let files = Set(proofs.filter { file in
            FileSnapshot.read(project.appendingPathComponent(file)).map { $0.mode & S_IFMT == S_IFREG } == true
        })
        return isRebuildable(name, beside: files)
    }

    private static func modified(_ snapshot: FileSnapshot) -> Date {
        Date(timeIntervalSince1970: Double(snapshot.modifiedSeconds) + Double(snapshot.modifiedNanos) / 1_000_000_000)
    }

    private static func lastChange(in project: URL, deadline: Date, now: Date) -> Date? {
        let fm = FileManager.default
        guard let root = FileSnapshot.read(project), root.isDirectory,
              fm.isReadableFile(atPath: project.path) else { return nil }
        var newest = modified(root)
        guard isOld(newest, now: now) else { return nil }
        var complete = true
        // Hidden source files still count toward age; only discovery skips hidden folders.
        guard let walker = fm.enumerator(at: project, includingPropertiesForKeys: nil,
            errorHandler: { _, _ in complete = false; return false }) else { return nil }
        for case let url as URL in walker {
            if ScanWork.isCancelled || Date() >= deadline { return nil }
            guard let snapshot = FileSnapshot.read(url) else { return nil }
            let name = url.lastPathComponent
            if snapshot.isDirectory {
                if hasProof(name, in: url.deletingLastPathComponent()) {
                    walker.skipDescendants()
                    continue
                }
                if name == ".git" {
                    walker.skipDescendants()
                    for reference in ["HEAD", "index"] {
                        let file = url.appendingPathComponent(reference)
                        guard let ref = FileSnapshot.read(file) else {
                            if errno == ENOENT { continue }
                            return nil
                        }
                        guard ref.mode & S_IFMT == S_IFREG, fm.isReadableFile(atPath: file.path) else { return nil }
                        newest = max(newest, modified(ref))
                    }
                    if !isOld(newest, now: now) { return nil }
                    continue
                }
            }
            if snapshot.isSymlink { walker.skipDescendants() }
            else if !fm.isReadableFile(atPath: url.path) { return nil }
            newest = max(newest, modified(snapshot))
            if !isOld(newest, now: now) { return nil }
        }
        return complete && !ScanWork.isCancelled && Date() < deadline ? newest : nil
    }
}
