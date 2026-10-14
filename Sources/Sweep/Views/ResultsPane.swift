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

            ActionBar()
        }
        .padding(.top, model.hasFullDiskAccess ? 46 : 18)
    }
}

// MARK: - Header

private struct ResultsHeader: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Button {
                model.returnToSectionHome()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.85))
                    .frame(width: 30, height: 30)
                    .background(.white.opacity(0.10))
                    .glassCard(9)
            }
            .buttonStyle(.plain)
            .help("Back to \(model.section.title)")

            VStack(alignment: .leading, spacing: 5) {
                Text(model.section.headline)
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)

                Text(subtitle)
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.68))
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
                    .background(.white.opacity(0.10))
                    .glassCard(9)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 34)
        .padding(.bottom, 20)
    }

    /// Says what the user gets, not what the scanner did.
    private var subtitle: String {
        switch model.section {
        case .applications:
            return "\(model.apps.count) apps taking up \(formatBytes(model.foundTotal)) between them"
        case .spaceLens:
            return "\(formatBytes(model.foundTotal)) in this folder"
        case .performance:
            // Startup items are about what runs, not what they weigh.
            let count = model.currentGroups.reduce(0) { $0 + $1.items.count }
            return count == 0
                ? "Nothing is set to launch behind your back"
                : "\(count) item\(count == 1 ? "" : "s") starting up without being asked"
        case .duplicates:
            return model.foundTotal > 0
                ? "\(formatBytes(model.selectedTotal)) of redundant copies, originals kept"
                : "No duplicate files found"
        default:
            guard model.foundTotal > 0 else { return "Nothing worth removing turned up" }
            return "You can get back \(formatBytes(model.foundTotal))\(shareOfDrive)"
        }
    }

    /// A gigabyte number means little on its own; a share of the drive means something.
    private var shareOfDrive: String {
        guard model.totalSpace > 0 else { return "" }
        let percent = Double(model.foundTotal) / Double(model.totalSpace) * 100
        guard percent >= 0.5 else { return "" }
        return String(format: ", about %.0f%% of your drive", percent)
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
                if model.section == .cleanup || model.section == .smartCare {
                    SystemJunkPanel()
                }

                if model.currentGroups.isEmpty && !(model.section == .cleanup || model.section == .smartCare) {
                    EmptyResult(text: "Nothing to clean here. Your Mac is already tidy.")
                }

                ForEach(model.currentGroups) { group in
                    GroupRow(group: group)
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
                Text(group.items.isEmpty ? "" : "\(group.items.count) items")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.45))

                Text(group.total > 0 ? formatBytes(group.total) : "")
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
                    ForEach(group.items.prefix(200)) { item in
                        ItemRow(groupID: group.id, item: item, ownerRemoved: group.name.contains("Removed Apps"))
                    }
                    if group.items.count > 200 {
                        Text("+ \(group.items.count - 200) smaller items included")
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

    var body: some View {
        HStack(spacing: 13) {
            Checkbox(state: item.selected ? .on : .off) {
                model.toggleItem(groupID, item.id)
            }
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
                Text(FileExplainer.explain(item.url).risk.label)
                    .font(.system(size: 10)).foregroundStyle(.white.opacity(0.5))
                if item.isKeeper {
                    Text("RECOMMENDED COPY")
                        .font(.system(size: 9, weight: .bold))
                        .tracking(0.55)
                        .foregroundStyle(model.section.accent.opacity(0.85))
                }
            }

            Spacer()

            if item.permanentDelete {
                Text("PERMANENT")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.6)
                    .foregroundStyle(.orange.opacity(0.95))
            }

            Text(item.size > 0 ? formatBytes(item.size) : "")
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
        .padding(.trailing, 16)
        .padding(.vertical, 8)
        .background(.white.opacity(hovering ? 0.05 : 0))
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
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
        .padding(.top, 6)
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
        .frame(maxWidth: .infinity, alignment: .leading)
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

            if case .ready = model.systemJunkStatus {
                ForEach(model.systemJunk) { entry in
                    HStack(spacing: 11) {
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
                ? "macOS's own caches and logs. Cleaned with everything else; Clean asks for your admin password."
                : "macOS's own caches and logs. Tick to include them when you press Clean."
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
                    .background(Capsule().fill(.white.opacity(0.14)))
            }
            .buttonStyle(.plain)
            .help("Needs your admin password")
        }
    }
}

/// One-click chores that need no admin password. Anything requiring sudo is left out
/// rather than shipped as a button that quietly fails.
private struct MaintenancePanel: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 9) {
                Image(systemName: "wrench.and.screwdriver.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                Text("Maintenance Tasks")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
            }

            ForEach(Array(model.maintenance.enumerated()), id: \.element.id) { index, task in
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
                        .background(Capsule().fill(.white.opacity(0.16)))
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
                Text("IF YOU REMOVE IT")
                    .font(.system(size: 9, weight: .bold))
                    .tracking(0.8)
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
    let text: String
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "checkmark.seal.fill")
                .font(.system(size: 34))
                .foregroundStyle(.white.opacity(0.7))
            Text(text)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.7))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 70)
    }
}

// MARK: - Bottom bar

private struct ActionBar: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(selectionLabel)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                Text(hint)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer()

            Button {
                Sound.clickDown()
                confirming = true
            } label: {
                Text(buttonLabel)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 30)
                        .padding(.vertical, 12)
                        .background {
                            Capsule().fill(
                                canClean
                                ? LinearGradient(colors: [model.section.accent, model.section.accent.opacity(0.72)],
                                                 startPoint: .top, endPoint: .bottom)
                                : LinearGradient(colors: [.white.opacity(0.12), .white.opacity(0.12)],
                                                 startPoint: .top, endPoint: .bottom)
                            )
                        }
                        .shadow(color: canClean ? model.section.accent.opacity(0.5) : .clear,
                                radius: 14, y: 5)
            }
            .buttonStyle(.plain)
            .disabled(!canClean)
        }
        .padding(.horizontal, 34)
        .padding(.vertical, 18)
        .background(.black.opacity(0.28))
        .overlay(alignment: .top) { Divider().overlay(.white.opacity(0.10)) }
        .confirmationDialog(
            confirmTitle,
            isPresented: $confirming,
            titleVisibility: .visible
        ) {
            if model.section == .applications {
                Button("Uninstall", role: .destructive) {
                    model.uninstallApps(includingSystemFiles: false)
                }
                Button("Uninstall + System Files…", role: .destructive) {
                    model.uninstallApps(includingSystemFiles: true)
                }
            } else {
                Button(confirmButton, role: .destructive) { model.clean() }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text(confirmMessage)
        }
    }

    /// System junk alone is enough to clean, even with nothing ticked in the list.
    private var canClean: Bool { model.selectedCount > 0 || model.cleansSystemJunk }

    private var confirmTitle: String {
        if model.selectedCount == 0 && model.cleansSystemJunk { return "Clean system junk?" }
        let size = formatBytes(model.selectedTotal)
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
            // The dialog must describe what the setting actually does, not the default.
            return model.deletePermanently
                ? "Permanently delete \(size)?"
                : "Move \(size) to the Trash?"
        }
    }

    private var confirmButton: String {
        switch model.removalKind {
        case .disable:   return "Disable"
        case .permanent: return "Erase Permanently"
        case .mixed:     return "Clean"
        case .trash:     return model.deletePermanently ? "Delete Permanently" : "Move to Trash"
        }
    }

    private var confirmMessage: String {
        guard model.cleansSystemJunk else { return listMessage }
        let system = "System junk is deleted outright, since the Trash cannot hold files owned by macOS, and needs your admin password. macOS rebuilds it as needed."
        return model.selectedCount == 0 ? system : listMessage + "\n\n" + system
    }

    private var listMessage: String {
        switch model.removalKind {
        case .disable:
            return "Login items are unregistered and background agents go to the Trash. Nothing else is touched."
        case .permanent:
            return "These are already in your Trash, so there is nowhere further for them to go. This cannot be undone."
        case .mixed:
            return "\(formatBytes(model.permanentSelectedTotal)) of this is already in your Trash and will be erased permanently. Everything else moves to the Trash and stays recoverable."
        case .trash:
            if model.deletePermanently {
                if model.deletesEveryCopyOfDuplicate {
                    return "Every copy in at least one duplicate set is selected, and permanent deletion is turned on. Nothing will remain and none of it can be recovered."
                }
                return "Permanent deletion is turned on, so this skips the Trash entirely. None of it can be recovered."
            }
            if model.section == .applications {
                return "The app and its support files go to the Trash. System-level files include launch daemons, privileged helpers and install receipts. They need your admin password."
            }
            if model.deletesEveryCopyOfDuplicate {
                return "Every copy in at least one duplicate set is selected. No copy will remain, but everything goes to the Trash and can be restored until you empty it."
            }
            return "Nothing is erased. You can restore it until you empty the Trash."
        }
    }

    private var buttonLabel: String {
        switch model.section {
        case .applications: return "Uninstall"
        case .performance:  return "Disable"
        default:            return "Clean"
        }
    }

    private var selectionLabel: String {
        let system = model.cleansSystemJunk
        guard model.selectedCount > 0 else { return system ? "System junk" : "Nothing selected" }
        let base = model.selectedTotal > 0 ? "\(formatBytes(model.selectedTotal)) selected" : "\(model.selectedCount) selected"
        return system ? base + " + system junk" : base
    }

    /// Mirrors the confirmation, so the bar never promises something the dialog contradicts.
    private var hint: String {
        switch model.removalKind {
        case .permanent:
            return "These are already in the Trash. Cleaning erases them for good."
        case .mixed:
            return "Mostly recoverable, but \(formatBytes(model.permanentSelectedTotal)) in the Trash will be erased for good."
        case .disable:
            return "Stops these from launching. Login items are unregistered; agents go to the Trash."
        case .trash:
            switch model.section {
            case .applications: return "Removes the app plus its leftover support files."
            case .duplicates:   return model.deletesEveryCopyOfDuplicate
                ? "Every copy in a set is selected. None will remain."
                : "Sweep recommends one copy, but you can select and remove any or all copies."
            case .spaceLens:    return model.deletePermanently
                ? "Tick a folder to remove it. Permanent deletion is on, so it will not be recoverable."
                : "Tick a folder to remove it. It goes to the Trash like everything else."
            default:            return model.deletePermanently
                ? "Permanent deletion is on. Removed items skip the Trash and cannot be recovered."
                : "Items stay recoverable in the Trash until you empty it."
            }
        }
    }
}
