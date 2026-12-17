import SwiftUI

struct AppsList: View {
    @Environment(AppModel.self) private var model
    @State private var showUpdates = false
    @State private var changedApps = false
    @State private var search = ""
    @State private var staleOnly = false

    private var visible: [AppEntry] {
        model.apps.filter { app in
            (!staleOnly || app.isStale) &&
            (search.isEmpty || app.name.localizedCaseInsensitiveContains(search))
        }
    }

    var body: some View {
        let results = visible
        let hiddenCount = model.selectedApps.subtracting(results.map(\.id)).count
        VStack(spacing: 12) {
            @Bindable var model = model
            Toggle("Keep settings and personal app data for reinstalling", isOn: $model.keepAppSettings)
                .toggleStyle(GlassCheckboxToggle()).font(.system(size: 12.5)).foregroundStyle(.white.opacity(0.85))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30)
            Text("Uninstall includes app leftovers. Shared files stay.")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 30)
            HStack(spacing: 12) {
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                    TextField("Search apps", text: $search, prompt: Text("Search apps").foregroundColor(.white.opacity(0.6)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 13))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .modifier(GlassSurface(shape: Capsule(), interactive: true))
                .frame(width: 260)

                Toggle(isOn: $staleOnly) {
                    Text("Unused for 6+ months")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.switch)
                .tint(model.section.accent)

                Spacer()
                Button("App Updates") { showUpdates = true }
                    .buttonStyle(GlassButton())
                    .disabled(!model.selectedApps.isEmpty)
                    .help(model.selectedApps.isEmpty ? "Check for updates" : "Clear uninstall selections first")
            }
            .sheet(isPresented: $showUpdates, onDismiss: {
                if changedApps { changedApps = false; model.finishAppUpdates() }
            }) {
                AppUpdatesView(changedApps: $changedApps)
            }
            .padding(.horizontal, 30)

            if hiddenCount > 0 {
                HStack {
                    Text("\(hiddenCount) selected \(hiddenCount == 1 ? "app is" : "apps are") hidden by filters.")
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button("Clear filters") {
                        search = ""
                        staleOnly = false
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .glassPill()
                }
                .font(.system(size: 12.5))
                .padding(.horizontal, 30)
            }

            ScrollView {
                LazyVStack(spacing: 7) {
                    if results.isEmpty {
                        if model.apps.isEmpty {
                            EmptyResult(text: "No removable apps found", icon: "app.dashed")
                        } else {
                            EmptyResult(text: "No matching apps", icon: "magnifyingglass")
                            if hiddenCount == 0 {
                                Button("Clear filters") {
                                    search = ""
                                    staleOnly = false
                                }.buttonStyle(GlassButton())
                            }
                        }
                    }
                    ForEach(results) { app in
                        AppRow(app: app, biggest: model.apps.first?.totalSize ?? 1)
                    }
                }
                .glassGroup()
                .padding(.horizontal, 30)
                .padding(.bottom, 18)
            }
        }
    }
}

private struct AppRow: View {
    // Two stacked rows when the trace list is open, so the group is declared as a VStack.
    @Environment(AppModel.self) private var model
    let app: AppEntry
    let biggest: Int64
    @State private var hovering = false
    @State private var showingTraces = false

    private var isSelected: Bool { model.selectedApps.contains(app.id) }

    var body: some View {
        VStack(spacing: 4) {
        HStack(spacing: 13) {
            Checkbox(state: isSelected ? .on : .off) {
                if isSelected { model.selectedApps.remove(app.id) }
                else { model.selectedApps.insert(app.id) }
            }
            .accessibilityLabel("Select \(app.name) for uninstall")

            AppIcon(url: app.url)
                .frame(width: 30, height: 30)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(app.name)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    if let v = app.version {
                        Text(v)
                            .font(.system(size: 10.5))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                }
                if let summary = app.summary {
                    Text(summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.66))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Text(app.lastUsedText + leftoverText)
                    .font(.system(size: 11.5))
                    .foregroundStyle(app.isStale ? .orange.opacity(0.85) : .white.opacity(0.5))
            }

            Spacer(minLength: 20)

            // A quick visual sense of how this app compares to the biggest one.
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.10))
                    Capsule()
                        .fill(model.section.accent.opacity(0.75))
                        .frame(width: max(3, geo.size.width * barFraction))
                }
                .frame(height: 5)
                .frame(maxHeight: .infinity, alignment: .center)
            }
            .frame(width: 150)

            Text("≈ " + formatBytes(app.totalSize))
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 90, alignment: .trailing)
                .monospacedDigit()

            if !app.leftovers.isEmpty {
                Button {
                    showingTraces.toggle()
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(hovering || showingTraces ? 0.8 : 0.28))
                }
                .buttonStyle(.plain)
                .help("Show everything that would be removed")
            }

            Button {
                showingTraces.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(hovering || showingTraces ? 0.8 : 0.28))
            }
            .buttonStyle(.plain)
            .help("Show app details")

            Button {
                NSWorkspace.shared.activateFileViewerSelecting([app.url])
            } label: {
                Image(systemName: "arrow.up.forward.app")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(hovering ? 0.8 : 0.28))
            }
            .buttonStyle(.plain)
            .help("Reveal in Finder")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.white.opacity(hovering ? 0.05 : 0))
        .overlay(alignment: .bottom) { Color.clear.frame(height: 0) }
        .glassCard(12)
        .onHover { hovering = $0 }

        if showingTraces {
            // Uninstalling is irreversible enough that the exact list should be visible
            // beforehand, not summarised as a byte count.
            VStack(alignment: .leading, spacing: 5) {

                Text(app.summary ?? "This app did not provide a description. Check its bundle ID and location before uninstalling.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)

                if let bundleID = app.bundleID {
                    DetailLine(label: "Bundle ID", value: bundleID)
                }
                DetailLine(label: "Location", value: FileUtils.displayPath(app.url))

                let kept = app.leftovers.filter { model.keepAppSettings && AppScanner.keepForReinstall($0) }
                let removed = app.leftovers.filter { !kept.contains($0) }
                ForEach([("Also removes", removed), ("Kept for reinstalling", kept)], id: \.0) { heading, urls in
                    if !urls.isEmpty {
                        Text(heading)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.55))
                            .padding(.top, 5)
                    }
                    ForEach(urls, id: \.self) { url in
                        VStack(alignment: .leading, spacing: 4) {
                        Text(FileUtils.displayPath(url))
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        FileExplanationButton(url: url)
                        }
                    }
                }
                if !app.sharedFiles.isEmpty {
                    Text(app.ownershipVerified ? "Kept, shared with other apps" : "Kept, could not confirm which app owns them")
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.55))
                        .padding(.top, 5)
                    ForEach(app.sharedFiles, id: \.self) { url in
                        Text(FileUtils.displayPath(url)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.white.opacity(0.6))
                    }
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .glassCard(12)
        }
        }
    }

    private var barFraction: Double {
        guard biggest > 0 else { return 0 }
        return min(1, Double(app.totalSize) / Double(biggest))
    }

    private var leftoverText: String {
        guard app.leftoverSize > 0 else { return "" }
        return "  ·  \(formatBytes(app.leftoverSize)) in support files"
    }
}

private struct DetailLine: View {
    let label: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(label)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.45))
            Text(value)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.white.opacity(0.65))
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
    }
}

/// Pulls the real icon straight out of the app bundle.
struct AppIcon: View {
    let url: URL

    var body: some View {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
    }
}
