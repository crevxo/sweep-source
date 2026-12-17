import Foundation
import Darwin

enum OldProjectFiles {
    static let proofFiles: [String: Set<String>] = [
        "node_modules": ["package.json"],
        ".build": ["Package.swift"],
        "target": ["Cargo.toml"],
        "Pods": ["Podfile"],
        "deps": ["mix.lock"],
        ".dart_tool": ["pubspec.yaml"],
        ".next": ["next.config.js", "next.config.mjs", "next.config.ts"],
        ".nuxt": ["nuxt.config.ts", "nuxt.config.js"],
        ".svelte-kit": ["svelte.config.js", "svelte.config.ts"],
        ".pytest_cache": ["pytest.ini", "pyproject.toml", "setup.cfg"],
        ".mypy_cache": ["mypy.ini", "pyproject.toml"],
        ".ruff_cache": ["ruff.toml", "pyproject.toml"],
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

    /// What brings the folder back. Nothing rebuilds these by itself, so say what does.
    static let restoreCommand: [String: String] = [
        "node_modules": "npm install", ".build": "swift build", "target": "cargo build",
        "deps": "mix deps.get", ".dart_tool": "dart pub get", ".next": "next build", ".nuxt": "nuxt build",
        ".svelte-kit": "svelte-kit sync", ".pytest_cache": "pytest", ".mypy_cache": "mypy", ".ruff_cache": "ruff",
        "Pods": "pod install", ".venv": "pip install", "venv": "pip install"
    ]

    static func detail(_ lastChanged: Date, folder: String, now: Date) -> String {
        let months = max(1, Int(now.timeIntervalSince(lastChanged) / (30 * 86_400)))
        return "Untouched for \(months) month\(months == 1 ? "" : "s") · \(restoreCommand[folder] ?? "a rebuild") brings it back"
    }

    // No persisted data. Keep at most 1,000 result rows.
    static let itemLimit = 1_000

    static func scan(home: URL, deadline: Date, now: Date = Date()) -> [ScanItem] {
        var items: [ScanItem] = []
        func stopped() -> Bool {
            ScanWork.isCancelled || Date() >= deadline || items.count >= itemLimit
        }
        // A folder inside a git repository is only as old as the whole repository.
        var ages: [String: Date?] = [:]
        func inspect(_ project: URL, within root: URL) {
            guard !stopped() else { return }
            let candidates = proofFiles.keys.sorted().compactMap { name -> URL? in
                let folder = project.appendingPathComponent(name)
                guard FileSnapshot.read(folder)?.isDirectory == true,
                      hasProof(name, in: project), !SafetyList.isProtected(folder) else { return nil }
                return folder
            }
            guard !candidates.isEmpty else { return }
            let measured = repositoryRoot(of: project, within: root)
            if ages[measured.path] == nil { ages[measured.path] = lastChange(in: measured, deadline: deadline, now: now) }
            guard let changed = ages[measured.path] ?? nil else { return }
            for folder in candidates {
                guard !stopped() else { break }
                let size = FileUtils.size(of: folder, deadline: deadline)
                guard size > 0, !ScanWork.isCancelled else { continue }
                items.append(ScanItem(name: "\(project.lastPathComponent) · \(folder.lastPathComponent)",
                    url: folder, size: size, detail: detail(changed, folder: folder.lastPathComponent, now: now), selected: false))
            }
        }

        for name in ["Developer", "Documents", "Desktop", "Projects", "Code", "Repos", "src"] {
            guard !stopped() else { break }
            let root = home.appendingPathComponent(name)
            guard FileSnapshot.read(root)?.isDirectory == true,
                  !SafetyList.blocksTraversal(root) else { continue }
            inspect(root, within: root)
            guard !stopped(), let walker = FileManager.default.enumerator(
                at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
            ) else { continue }
            for case let project as URL in walker {
                if stopped() { break }
                guard let snapshot = FileSnapshot.read(project) else { walker.skipDescendants(); continue }
                guard snapshot.isDirectory else { walker.skipDescendants(); continue }
                if (proofFiles[project.lastPathComponent] != nil && hasProof(project.lastPathComponent, in: project.deletingLastPathComponent())) || SafetyList.blocksTraversal(project) {
                    walker.skipDescendants()
                    continue
                }
                // A candidate folder is one level below its project, at most five below the root.
                if walker.level >= 4 { walker.skipDescendants() }
                inspect(project, within: root)
            }
        }
        return items
    }

    /// The outermost folder between the search root and the project that holds a .git.
    private static func repositoryRoot(of project: URL, within root: URL) -> URL {
        var found = project, folder = project
        while folder.path.hasPrefix(root.path + "/") {
            if FileSnapshot.read(folder.appendingPathComponent(".git")) != nil { found = folder }
            folder = folder.deletingLastPathComponent()
        }
        return found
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
                    // A build or install rewrites the folder's top level, and that counts as use.
                    newest = max(newest, modified(snapshot))
                    for child in (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? [] {
                        if let top = FileSnapshot.read(child) { newest = max(newest, modified(top)) }
                    }
                    if !isOld(newest, now: now) { return nil }
                    continue
                }
                // Git's object store is rewritten by background fetches and packing, not by work.
                // Everything else in .git counts: refs and logs move with every commit, including
                // commits made from a separate worktree.
                if name == "objects", url.deletingLastPathComponent().lastPathComponent == ".git" {
                    walker.skipDescendants()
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
