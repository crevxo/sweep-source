import SwiftUI

struct ResultsPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            ResultsHeader()

            Group {
                switch model.section {
                case .applications: AppsList()
                case .spaceLens:    SpaceLensView()
                default:            GroupsList()
                }
            }
            .frame(maxHeight: .infinity)

            if model.offersSystemJunk || (model.section == .performance ? model.selectedCount > 0 : !model.currentGroups.isEmpty) ||
                (model.section == .applications && !model.apps.isEmpty) ||
                (model.section == .spaceLens && (!model.spaceNodes.isEmpty || !model.spaceMarked.isEmpty)) {
                ActionBar()
            }
        }
        .padding(.top, model.hasBanner ? 18 : 46)
        .task(id: model.pendingCacheReview?.id) {
            if let review = model.pendingCacheReview { await model.reviewCaches(review) }
        }
        .onDisappear { model.cancelCacheReview() }
    }
}

// MARK: - Header

private struct ResultsHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let total = model.foundTotal
        let showAmount = total > 0 && [.smartCare, .cleanup, .largeFiles].contains(model.section)
        HStack(alignment: .firstTextBaseline) {
            Button {
                model.returnToSectionHome()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .glassPill()
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.cancelAction)
            .help("Back to \(model.section.title)")

            VStack(alignment: .leading, spacing: 5) {
                Text(model.section.headline)
                    .font(.system(size: showAmount ? 20 : 30, weight: .semibold))
                    .foregroundStyle(.white)

                if showAmount {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Text("≈ \(formatBytes(total))")
                            .font(.system(size: 36, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(.white)
                        Text("found\(shareOfDrive(total))")
                            .font(.system(size: 16, weight: .medium))
                            .foregroundStyle(.white.opacity(0.78))
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text(subtitle(total))
                        .font(.system(size: 13.5))
                        .foregroundStyle(.white.opacity(0.68))
                }
            }

            Spacer()

            Button {
                model.rescanCurrentSection()
            } label: {
                Label("Rescan", systemImage: "arrow.clockwise")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassPill()
            }
            .buttonStyle(.plain)
            .keyboardShortcut("r", modifiers: .command)
        }
        .padding(.horizontal, 34)
        .padding(.bottom, 20)
    }

    /// Says what the user gets, not what the scanner did.
    private func subtitle(_ total: Int64) -> String {
        switch model.section {
        case .applications:
            return "\(model.apps.count) apps taking up about \(formatBytes(total)) between them"
        case .spaceLens:
            return "About \(formatBytes(total)) in this folder"
        case .performance:
            // Startup items are about what runs, not what they weigh.
            let count = model.currentGroups.reduce(0) { $0 + $1.items.count }
            return count == 0
                ? "Scan complete"
                : "\(count) startup item\(count == 1 ? "" : "s")"
        case .duplicates:
            return total > 0
                ? "\(formatBytes(model.selectedTotal)) selected · similar pictures checked in a batch of up to 2,000"
                : "Scan complete"
        default:
            return "Scan complete"
        }
    }

    /// A gigabyte number means little on its own; a share of the drive means something.
    private func shareOfDrive(_ total: Int64) -> String {
        guard model.totalSpace > 0 else { return "" }
        let percent = Double(total) / Double(model.totalSpace) * 100
        guard percent >= 0.5 else { return "" }
        return String(format: " · about %.0f%% of your drive", percent)
    }
}

// MARK: - Junk / clutter groups

private struct GroupsList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 9) {
                // First, because it is the one part of a clean that asks for a password, and
                // the user should see it before pressing Clean rather than after scrolling.
                if model.section == .smartCare { OpenCacheApps() }
                if model.offersSystemJunk {
                    SystemJunkPanel()
                }

                if model.section == .performance {
                    RunningAppsPanel()
                    HStack {
                        Text("Startup").font(.headline)
                        Spacer()
                        Button("Open Login Items ↗") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.LoginItems-Settings.extension") {
                                NSWorkspace.shared.open(url)
                            }
                        }.buttonStyle(GlassButton())
                    }
                    .padding(.top, 8)
                }
                if model.currentGroups.isEmpty {
                    switch model.section {
                    case .duplicates: EmptyResult(text: "No duplicates found")
                    case .largeFiles: EmptyResult(text: "No files over 100 MB found")
                    case .performance: EmptyResult(text: "No startup items found")
                    default: EmptyResult(text: "No cleanup items found in your home folder")
                    }
                }

                if model.currentGroups.contains(where: { group in
                    !group.isBackgroundHelpers && group.items.contains { !$0.url.path.hasPrefix("/loginitem/") }
                }) {
                    Label("Right-click a file for Quick Look or to keep it unchecked on future scans.",
                          systemImage: "cursorarrow.click")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.76))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                }

                ForEach(model.currentGroups) { group in
                    if group.isBackgroundHelpers {
                        BackgroundHelpersPanel(items: group.items)
                    } else if model.section == .performance && group.items.isEmpty {
                        Text(group.note ?? "No login items found").font(.callout)
                            .foregroundStyle(.white.opacity(0.74)).frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        GroupRow(group: group)
                            .disabled(group.isAppCache && model.pendingCacheReview != nil)
                    }
                }

                if model.section == .smartCare {
                    SmartCareExtras()
                }

                if model.section == .performance {
                    MaintenancePanel()
                }
            }
            .glassGroup()
            .padding(.horizontal, 30)
            .padding(.bottom, 18)
        }
    }
}

private struct GroupRow: View {
    @Environment(AppModel.self) private var model
    let group: ScanGroup
    @State private var comparing = false
    @State private var limit = 200

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 13) {
                Checkbox(state: group.allSelected ? .on : (group.noneSelected ? .off : .mixed)) {
                    model.toggleGroup(group.id, on: !group.allSelected)
                }

                Image(systemName: group.icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                    .frame(width: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(group.name)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                    if let note = group.note {
                        Text(note)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }

                Spacer()

                if group.duplicateKind != nil {
                    Button("Compare") { comparing = true }.buttonStyle(.plain)
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(model.section.accent)
                }
                Text(group.items.isEmpty ? "" : group.items.count == 1 ? "1 item" : "\(group.items.count) items")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))

                Text(group.total > 0 ? (group.items.contains(where: \.sizeIsEstimated) ? "≈ " : "") + formatBytes(group.total) : "")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 86, alignment: .trailing)
                    .monospacedDigit()

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.4))
                    .rotationEffect(.degrees(group.expanded ? 90 : 0))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .contentShape(Rectangle())
            .onTapGesture { model.toggleExpanded(group.id) }

            if group.expanded {
                Divider().overlay(.white.opacity(0.10))

                VStack(spacing: 0) {
                    ForEach(group.items.prefix(limit)) { item in
                        ItemRow(groupID: group.id, item: item, ownerRemoved: group.name.contains("Removed Apps"))
                    }
                    if group.items.count > limit {
                        Button("Show more · \(group.items.count - limit) remaining") { limit += 200 }
                            .buttonStyle(.plain)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.45))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 54)
                            .padding(.vertical, 10)
                    }
                }
            }
        }
        .glassCard(13)
        .animation(.easeInOut(duration: 0.2), value: group.expanded)
        .sheet(isPresented: $comparing) { DuplicateCompareView(groupID: group.id) }
    }
}

private struct ItemRow: View {
    @Environment(AppModel.self) private var model
    let groupID: UUID
    let item: ScanItem
    var ownerRemoved: Bool = false
    @State private var hovering = false
    @State private var explaining = false
    @State private var previewing = false

    var body: some View {
        HStack(spacing: 13) {
            Checkbox(state: item.selected ? .on : .off) {
                model.toggleItem(groupID, item.id)
            }
            .accessibilityLabel("Select \(item.name)")
            .padding(.leading, 28)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
                if let detail = item.detail {
                    Text(detail)
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
                if !item.url.path.hasPrefix("/loginitem/") {
                    Text(FileExplainer.explain(item.url).risk.label)
                        .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                }
                if !item.selected && model.selectionMemory.remembers(item) {
                    Text("Remembered · select to forget").font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.72))
                }
                if item.isKeeper && !item.selected {
                    Text("Suggested to keep")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(model.section.accent.opacity(0.85))
                }
            }

            Spacer()

            if item.permanentDelete {
                Text("Permanent")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(.orange.opacity(0.95))
            }

            if !item.url.path.hasPrefix("/loginitem/") {
                Text(item.size > 0 ? (item.sizeIsEstimated ? "≈ " : "") + formatBytes(item.size) : "")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .frame(width: 86, alignment: .trailing)
                    .monospacedDigit()

                Button {
                    explaining = true
                } label: {
                    Image(systemName: "questionmark.circle")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(hovering ? 0.8 : 0.28))
                }
                .buttonStyle(.plain)
                .help("What is this?")
                .popover(isPresented: $explaining, arrowEdge: .bottom) {
                    ExplanationPopover(
                        explanation: FileExplainer.explain(
                            item.url,
                            isOwnerInstalled: ownerRemoved ? false : nil,
                            permanent: item.permanentDelete || model.deletePermanently
                        )
                    )
                }

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([item.url])
                } label: {
                    Image(systemName: "arrow.up.forward.app")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(hovering ? 0.8 : 0.28))
                }
                .buttonStyle(.plain)
                .help("Reveal in Finder")
            }
        }
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(.white.opacity(hovering ? 0.05 : 0))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .focusable()
        .onKeyPress(.space) {
            guard !item.url.path.hasPrefix("/loginitem/") else { return .ignored }
            previewing = true
            return .handled
        }
        .contextMenu {
            if !item.url.path.hasPrefix("/loginitem/") {
                Button("Quick Look") { previewing = true }
                Button("Leave unchecked on future scans") { model.rememberUnchecked(groupID, item.id) }
            }
        }
        .sheet(isPresented: $previewing) {
            VStack(alignment: .trailing) {
                Button("Done") { previewing = false }.buttonStyle(GlassButton()).keyboardShortcut(.cancelAction)
                FileComparisonPreview(url: item.url, bytes: item.size)
            }
            .padding(22).frame(width: 580).foregroundStyle(.white)
            .background(BackgroundGradient(section: model.section))
        }
    }
}

// MARK: - Smart Care summary cards

private struct SmartCareExtras: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 9) {
            SummaryCard(
                title: "Biggest Apps",
                icon: "square.grid.2x2.fill",
                lines: model.apps.prefix(4).map { ($0.name, formatBytes($0.totalSize)) },
                jumpTo: .applications
            )
            SummaryCard(
                title: "Biggest Files",
                icon: "doc.fill",
                lines: (model.clutterGroups.first?.items.prefix(4) ?? []).map { ($0.name, formatBytes($0.size)) },
                jumpTo: .largeFiles
            )
        }
        // Both cards take the height of the taller one.
        .fixedSize(horizontal: false, vertical: true)
    }
}

private struct SummaryCard: View {
    @Environment(AppModel.self) private var model
    let title: String
    let icon: String
    let lines: [(String, String)]
    let jumpTo: Section

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    model.select(jumpTo)
                } label: {
                    Text("See all")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            }

            if lines.isEmpty {
                Text("Nothing notable found.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.45))
            }

            ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                HStack {
                    Text(line.0)
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineLimit(1)
                    Spacer()
                    Text(line.1)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                        .monospacedDigit()
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassCard(13)
    }
}

/// System-level junk lives outside your home folder and is owned by root, so it needs an
/// admin password. It is measured on demand rather than during every scan, so normal
/// scanning never interrupts you with a password box.
private struct SystemJunkPanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 11) {
                Checkbox(state: model.includeSystemJunk ? .on : .off) {
                    model.includeSystemJunk.toggle()
                }
                Image(systemName: "lock.shield.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text("System Junk")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                trailing
            }

            if model.systemSelection.measured != nil && model.systemJunkStatus != .working {
                ForEach(model.systemJunk) { entry in
                    HStack(spacing: 11) {
                        Checkbox(state: model.systemSelection.keys.contains(entry.key) ? .on : .off) {
                            model.systemSelection.toggle(entry.key)
                        }
                        .disabled(!model.includeSystemJunk)
                        Image(systemName: entry.bytes > 0 ? "doc.on.doc.fill" : "clock.arrow.circlepath")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(entry.label)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(entry.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.55))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer()
                        if entry.bytes > 0 {
                            Text(formatBytes(entry.bytes))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.75))
                                .monospacedDigit()
                        }
                    }
                    .padding(.leading, 29)
                    .padding(.vertical, 4)
                    .opacity(model.includeSystemJunk ? 1 : 0.45)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(13)
    }

    private var subtitle: String {
        switch model.systemJunkStatus {
        case .done:
            return "Removed. Clean again later to clear what macOS has built up since."
        case .cancelled:
            return "Password cancelled, so nothing here was touched."
        case .failed(let message):
            return "Could not reach it: \(message)"
        default:
            return model.includeSystemJunk
                ? "System files are permanently erased with admin approval."
                : "Optional. Include system caches and logs with admin approval."
        }
    }

    @ViewBuilder private var trailing: some View {
        switch model.systemJunkStatus {
        case .ready:
            if model.systemJunkTotal > 0 {
                Text(formatBytes(model.systemJunkTotal))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
            }
        case .working:
            ProgressView().controlSize(.small)
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(Color(hex: 0x39D96B))
        default:
            // Sizes are optional: seeing them costs a password of its own, so it is offered,
            // not required.
            Button { model.measureSystemJunk() } label: {
                Text("Check size")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 12).padding(.vertical, 6)
                    .glassPill()
            }
            .buttonStyle(.plain)
            .help("Needs your admin password")
        }
    }
}

/// One-click chores that need no admin password. Anything requiring sudo is left out
/// rather than shipped as a button that quietly fails.
private struct MaintenancePanel: View {
    @State private var expanded = false
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            Button { expanded.toggle() } label: {
                HStack {
                    Label("Maintenance Tasks", systemImage: "wrench.and.screwdriver.fill")
                        .font(.headline)
                    Spacer()
                    if model.maintenance.contains(where: { $0.running }) { ProgressView().controlSize(.small) }
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                }
                .contentShape(Rectangle())
            }.buttonStyle(.plain)
            ForEach(Array((expanded ? model.maintenance : []).enumerated()), id: \.element.id) { index, task in
                HStack(spacing: 12) {
                    Image(systemName: task.icon)
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.75))
                        .frame(width: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(task.name)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(task.detail)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.55))
                    }

                    Spacer()

                    Button {
                        model.runMaintenance(at: index)
                    } label: {
                        Group {
                            if task.running {
                                ProgressView().controlSize(.small)
                            } else if task.finished {
                                Label("Done", systemImage: "checkmark")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(Color(hex: 0x39D96B))
                            } else {
                                Text("Run")
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 58, height: 26)
                        .glassPill()
                    }
                    .buttonStyle(.plain)
                    .disabled(task.running)
                }
                .padding(.vertical, 6)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(13)
        .padding(.top, 6)
    }
}

/// The "what is this?" panel. Everything in it is worked out locally from the path and
/// what Sweep already knows about the file.
struct ExplanationPopover: View {
    let explanation: FileExplainer.Explanation

    private var riskColor: Color {
        switch explanation.risk {
        case .safe:     return Color(hex: 0x39D96B)
        case .rebuilds: return Color(hex: 0x4FA3FF)
        case .caution:  return Color(hex: 0xFFC24B)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(explanation.title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.primary)

            Text(explanation.summary)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 4) {
                Text("If you remove it")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
                Text(explanation.consequence)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 7) {
                Image(systemName: explanation.risk.icon)
                    .font(.system(size: 12))
                    .foregroundStyle(riskColor)
                Text(explanation.risk.label)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(riskColor)
            }

            Text(explanation.location)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
                .lineLimit(2)
                .truncationMode(.middle)
                .textSelection(.enabled)
        }
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }
}

struct EmptyResult: View {
    @Environment(AppModel.self) private var model
    let text: String
    var icon: String? = nil

    var body: some View {
        VStack(spacing: 14) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .accessibilityHidden(true)
            } else {
                GlassCheckmark(accent: model.section.accent, size: 64)
            }
            Text(text)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 48)
    }
}

// MARK: - Bottom bar

private struct ActionBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false
    @State private var preview: CleanupPlan?
    @State private var jobCheck: UUID?
    /// "job uses app" lines for the apps about to be uninstalled; read when the button is pressed.
    @State private var breakingJobs: [String] = []

    var body: some View {
        let selection = selectionLabel
        let enabled = canClean
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selection)
                    .contentTransition(.numericText())
                    .animation(.easeOut(duration: 0.18), value: selection)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(hint)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
            }

            Spacer()

            Button("Preview") { preview = CleanupPlan.make(model) }
                .buttonStyle(GlassButton())
                .disabled(!enabled || jobCheck != nil)
                .sheet(item: $preview) { CleanupPreview(plan: $0) }

            Button {
                Sound.clickDown()
                guard model.section == .applications else {
                    model.excludeOpenCaches()
                    guard canClean else { return }
                    breakingJobs = []
                    confirming = true
                    return
                }
                // Reading every job and its scripts takes a moment, so it stays off the main thread.
                let check = UUID()
                jobCheck = check
                let selection = model.selectedApps
                let apps = model.apps.filter { selection.contains($0.id) }
                Task {
                    let warnings = await Task.detached(priority: .userInitiated) {
                        let jobs = OrphanScanner.scheduledJobs()
                        return apps.flatMap { app in
                            OrphanScanner.jobsDepending(on: app.url, bundleID: app.bundleID, name: app.name,
                                                        own: app.leftovers, jobs: jobs).map { "\($0) uses \(app.name)" }
                        }
                    }.value
                    guard jobCheck == check else { return }
                    jobCheck = nil
                    guard model.section == .applications, model.selectedApps == selection else { return }
                    breakingJobs = warnings
                    confirming = true
                }
            } label: {
                Text(buttonLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 12)
                        .glassPill(enabled ? model.section.accent : nil)
                        .shadow(color: enabled ? model.section.accent.opacity(0.5) : .clear,
                                radius: 14, y: 5)
            }
            .buttonStyle(.plain)
            .disabled(!enabled || jobCheck != nil)
            .onDisappear { jobCheck = nil }
            .onChange(of: model.selectedApps) { jobCheck = nil }
        }
        .padding(.leading, 24)
        .padding(.trailing, 14)
        .padding(.vertical, 12)
        .glassCard(32)
        .padding(.horizontal, 24)
        .padding(.top, 10)
        .padding(.bottom, 18)
        .confirmationDialog(
            confirmTitle,
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            Button(confirmButton, role: .destructive) { model.clean() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(confirmMessage)
        }
    }

    /// System junk alone is enough to clean, even with nothing ticked in the list.
    private var canClean: Bool {
        model.pendingCacheReview == nil && (!model.offersSystemJunk || model.systemJunkStatus != .working)
            && (model.selectedCount > 0 || model.cleansSystemJunk)
    }

    private var confirmTitle: String {
        if model.cleansSystemJunk { return systemConfirmation.title }
        let size = "\(model.selectedCount) selected item\(model.selectedCount == 1 ? "" : "s")"
        if model.deletePermanently && model.removalKind != .disable { return "Permanently erase \(size)?" }
        switch model.removalKind {
        case .disable:
            return "Disable \(model.selectedCount) item\(model.selectedCount == 1 ? "" : "s")?"
        case .permanent:
            return "Permanently erase \(size)?"
        case .mixed:
            return "Clean \(size)?"
        case .trash:
            if model.deletesEveryCopyOfDuplicate {
                return "Delete every copy in this set?"
            }
            return "Move \(size) to the Trash?"
        }
    }

    private var systemConfirmation: (title: String, button: String) {
        CleanupWording.systemConfirmation(count: model.selectedCount, permanent: model.deletePermanently,
                                          kind: model.removalKind)
    }

    private var confirmButton: String {
        if model.section == .applications { return "Uninstall" }
        if model.cleansSystemJunk { return systemConfirmation.button }
        switch model.removalKind {
        case .disable:   return "Disable"
        case .permanent: return "Erase Permanently"
        case .mixed:     return "Clean"
        case .trash:     return model.deletePermanently ? "Delete Permanently" : "Move to Trash"
        }
    }

    private var confirmMessage: String {
        guard model.cleansSystemJunk else { return listMessage }
        let system = "System junk is permanently erased with administrator approval. It cannot be restored from Trash."
        return model.selectedCount == 0 ? system : listMessage + "\n\n" + system
    }

    private var listMessage: String {
        let extra = breakingJobs.count > 6 ? ["and \(breakingJobs.count - 6) more"] : []
        let jobs = breakingJobs.isEmpty ? "" : "Scheduled jobs that may stop working:\n"
            + (breakingJobs.prefix(6) + extra).joined(separator: "\n") + "\n\n"
        let names = model.section == .applications
            ? model.apps.filter { model.selectedApps.contains($0.id) }.map(\.name) : []
        let summary = names.prefix(5).joined(separator: ", ") + (names.count > 5 ? " and \(names.count - 5) more" : "")
        return (names.isEmpty ? "" : "Uninstall \(summary)?\n\n") + jobs + CleanupWording.message(kind: model.removalKind, permanent: model.deletePermanently,
            permanentBytes: model.permanentSelectedTotal, everyCopy: model.deletesEveryCopyOfDuplicate,
            applications: model.section == .applications)
    }

    private var buttonLabel: String {
        switch model.section {
        case .applications: return jobCheck == nil ? "Uninstall" : "Checking…"
        case .performance:  return "Disable"
        default:            return "Clean"
        }
    }

    private var selectionLabel: String {
        let system = model.cleansSystemJunk
        let count = model.selectedCount
        guard count > 0 else { return system ? "System junk" : "Nothing selected" }
        let bytes = model.selectedTotal
        let base = bytes > 0 ? "≈\(formatBytes(bytes)) selected" : "\(count) selected"
        return system ? base + " + system junk" : base
    }

    /// Mirrors the confirmation, so the bar never promises something the dialog contradicts.
    private var hint: String {
        if model.deletesEveryCopyOfDuplicate { return "Every copy in at least one set is selected." }
        if model.cleansSystemJunk && model.selectedCount == 0 { return "System files are erased permanently with administrator approval." }
        if model.deletePermanently { return "Selected files and folders skip the Trash." }
        switch model.removalKind {
        case .permanent:
            return "These are already in the Trash. Cleaning erases them for good."
        case .mixed:
            return "\(formatBytes(model.permanentSelectedTotal)) in the Trash will be erased for good."
        case .disable:
            return "Login items are disabled. Agent files go to Trash."
        case .trash:
            switch model.section {
            case .applications: return "Removes the app plus its leftover support files."
            case .duplicates:   return "Keep at least one copy of each file."
            case .spaceLens:    return "Selected folders include everything inside."
            default:            return model.cleansSystemJunk
                ? "Selected files go to Trash. System junk is erased permanently."
                : "You can restore items until you empty the Trash."
            }
        }
    }
}
