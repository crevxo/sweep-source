import Foundation

/// Sizes the immediate children of one folder so the user can walk down into the big ones.
enum SpaceLensScanner {
    /// Walking a whole home folder is unbounded work, so the pass gets a budget and reports
    /// whatever it managed to measure rather than spinning indefinitely.
    private static let budget: TimeInterval = 45

    static func scan(_ directory: URL, progress: @escaping ProgressReport) async -> [SpaceNode] {
        guard !Task.isCancelled else { return [] }
        let children = FileUtils.children(of: directory)
        let deadline = Date().addingTimeInterval(budget)
        var nodes: [SpaceNode] = []
        var completed = 0

        await withTaskGroup(of: SpaceNode?.self) { group in
            for child in children {
                if Task.isCancelled { break }
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let isDir = (try? child.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                    let size = FileUtils.size(of: child, deadline: deadline)
                    guard size > 0 else { return nil }
                    return SpaceNode(
                        name: child.lastPathComponent,
                        url: child,
                        size: size,
                        isDirectory: isDir
                    )
                }
            }
            for await node in group {
                completed += 1
                progress("\(completed) of \(children.count) folders",
                         Double(completed) / Double(max(1, children.count)))
                if let node { nodes.append(node) }
            }
        }

        nodes.sort { $0.size > $1.size }
        return nodes
    }
}
