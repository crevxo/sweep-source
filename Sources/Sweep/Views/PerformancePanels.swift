import SwiftUI

struct RunningAppsPanel: View {
    @Environment(AppModel.self) private var model
    @State private var byCPU = true
    @State private var expanded = false
    @State private var pending: MemoryHog?
    @State private var busy: pid_t?
    @State private var feedback: String?
    @State private var slow = Set<pid_t>()

    private var apps: [MemoryHog] {
        let list = model.memory.hogs.filter { $0.id != getpid() }
        return byCPU ? list.sorted { $0.cpu > $1.cpu } : list
    }

    var body: some View {
        let rows = apps
        VStack(spacing: 12) {
            HStack {
                Label("Running Apps", systemImage: "app.dashed").font(.headline)
                Spacer()
                sortButton("CPU", cpu: true)
                sortButton("Memory", cpu: false)
                Button { model.memory.refresh() } label: {
                    Image(systemName: "arrow.clockwise").frame(width: 26, height: 24)
                }
                .buttonStyle(.plain)
                .help("Refresh app usage")
            }
            if rows.isEmpty { Text("No other apps to show").foregroundStyle(.secondary) }
            ForEach(rows.prefix(expanded ? rows.count : 3)) { app in
                HStack(spacing: 9) {
                    if let url = app.bundleURL {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                            .resizable().frame(width: 24, height: 24)
                    }
                    Text(app.name).lineLimit(1)
                    if slow.contains(app.id) {
                        Text("Slow to respond").foregroundStyle(.yellow).font(.caption)
                    } else if app.helpers > 0 {
                        Text(app.helpers == 1 ? "1 helper" : "\(app.helpers) helpers")
                            .foregroundStyle(.secondary).font(.caption).lineLimit(1)
                            .help("Includes \(app.helpers) helper processes")
                    }
                    Spacer()
                    Text(String(format: "%.1f%%", app.cpu)).frame(width: 72, alignment: .trailing)
                        .help("100% uses one CPU core. Includes child processes.")
                    Text(formatBytes(app.bytes)).frame(width: 88, alignment: .trailing)
                        .help("Estimated resident memory including helper processes")
                    Menu {
                        Button("Show App") { model.memory.runningApp(app)?.activate() }
                        Button("Relaunch…") { pending = app }.disabled(app.bundleURL == nil)
                        Button("Quit") { perform(app, relaunch: false) }
                    } label: {
                        Image(systemName: busy == app.id ? "hourglass" : "ellipsis.circle")
                            .frame(width: 25, height: 23)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .accessibilityLabel("Actions for \(app.name)")
                    .disabled(busy != nil || model.memory.runningApp(app) == nil)
                }
                .monospacedDigit()
            }
            if let feedback { Text(feedback).font(.callout).foregroundStyle(.secondary) }
            if rows.count > 3 {
                Button(expanded ? "Show Less" : "Show All \(rows.count) Apps") { expanded.toggle() }
                    .buttonStyle(GlassButton())
            }
        }
        .foregroundStyle(.white)
        .padding(16).glassCard(13)
        .task { await model.memory.refreshNow() }
        .task(id: model.memory.hogs) {
            let ids = model.memory.hogs.map(\.id).filter { $0 != getpid() }
            slow = []
            guard AXIsProcessTrusted() else { return }
            let result = await ScanWork.run { Self.slowApps(ids) }
            if !Task.isCancelled { slow = result }
        }
        .alert("Relaunch \(pending?.name ?? "app")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { app in
            Button("Cancel", role: .cancel) {}
            Button("Relaunch") { perform(app, relaunch: true) }
        } message: { _ in
            Text("Save your work first. Sweep will wait for the app to quit normally before reopening it.")
        }
    }

    // Only check when already authorized. One slow reply is not enough to flag an app.
    private nonisolated static func slowApps(_ ids: [pid_t]) -> Set<pid_t> {
        func timedOut(_ pid: pid_t) -> Bool {
            guard !ScanWork.isCancelled else { return false }
            let app = AXUIElementCreateApplication(pid)
            guard AXUIElementSetMessagingTimeout(app, 0.6) == .success else { return false }
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(app, kAXRoleAttribute as CFString, &value) == .cannotComplete
        }
        return Set(ids.filter { timedOut($0) && timedOut($0) })
    }

    private func sortButton(_ name: String, cpu: Bool) -> some View {
        Button { byCPU = cpu } label: {
            HStack(spacing: 4) {
                if byCPU == cpu { Image(systemName: "arrow.down") }
                Text(name)
            }
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.white.opacity(byCPU == cpu ? 1 : 0.64))
            .frame(width: cpu ? 72 : 88, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort by \(name)")
    }

    private func perform(_ hog: MemoryHog, relaunch: Bool) {
        guard busy == nil else { return }
        guard let app = model.memory.runningApp(hog), app.terminate() else {
            feedback = "Couldn’t quit \(hog.name). Refresh and try again."
            model.memory.refresh()
            return
        }
        busy = hog.id
        feedback = nil
        let memory = model.memory
        Task { @MainActor in
            defer { busy = nil; memory.refresh() }
            for _ in 0..<100 {
                if app.isTerminated { break }
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard app.isTerminated else {
                feedback = "\(hog.name) is still open. Check for a save dialog."
                return
            }
            if relaunch, let url = hog.bundleURL {
                do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                catch { feedback = "Couldn’t reopen \(hog.name). \(error.localizedDescription)" }
            }
        }
    }
}

struct BackgroundHelpersPanel: View {
    let items: [ScanItem]
    @State private var overrides: [String: Bool]?
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Background Helpers", systemImage: "gearshape.2.fill").font(.headline)
            Text("Changes take effect at your next login. You can turn helpers back on here.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(items) { item in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).lineLimit(1)
                        Text(item.detail ?? "").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button { NSWorkspace.shared.activateFileViewerSelecting([item.url]) } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(.plain).help("Reveal \(item.url.lastPathComponent) in Finder")
                    if let agent = item.agent, let label = agent.label, let overrides, agent.canManage(item.url) {
                        Toggle(item.name, isOn: Binding(
                            get: { overrides[label] ?? !agent.disabledByDefault },
                            set: { change(item, enabled: $0) }
                        ))
                        .labelsHidden().toggleStyle(.switch).controlSize(.small).disabled(busy)
                    } else {
                        Text("View only").foregroundStyle(.secondary).font(.caption)
                    }
                }
            }
            if let error { Text(error).font(.callout) }
        }
        .foregroundStyle(.white)
        .padding(16).glassCard(13)
        .task(id: items.map(\.id)) {
            overrides = await ScanWork.run { AgentSettings.overrides() }
        }
    }

    private func change(_ item: ScanItem, enabled: Bool) {
        busy = true
        error = nil
        Task {
            defer { busy = false }
            if let result = await ScanWork.run({ AgentSettings.change(item, enabled: enabled) }) {
                overrides = result
            } else {
                error = "Couldn’t verify the change to \(item.name). Rescan to check its status."
                overrides = await ScanWork.run { AgentSettings.overrides() }
            }
        }
    }
}
