import SwiftUI

/// The dropdown behind the menu bar icon: how the Mac is doing right now, with the
/// one or two actions actually worth taking from here.
struct MenuBarView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    /// Same seven-factor score the My Activity page shows, so the two can never disagree.
    private var healthColor: Color {
        switch model.health.score {
        case 90...:   return Color(hex: 0x39D96B)
        case 75..<90: return Color(hex: 0x8FD64B)
        case 55..<75: return Color(hex: 0xFFC24B)
        case 35..<55: return Color(hex: 0xFF9F45)
        default:      return Color(hex: 0xFF6B6B)
        }
    }

    /// Latency and its verdict share the Network tile rather than claiming one of their own.
    private var pingReading: String {
        guard model.stats.pingChecked else { return "Checking…" }
        guard let ping = model.stats.pingMs, let quality = model.stats.connectionQuality else {
            return "No response"
        }
        return "\(Int(ping)) ms · \(quality.label)"
    }

    private var storageColor: Color {
        guard model.totalSpace > 0 else { return .white.opacity(0.75) }
        let free = Double(model.freeSpace) / Double(model.totalSpace)
        if free < 0.10 { return Color(hex: 0xFF6B6B) }
        if free < 0.25 { return Color(hex: 0xFFC24B) }
        return Color(hex: 0x39D96B)
    }

    /// How tall the popover is allowed to get. `visibleFrame` already excludes the menu bar,
    /// and the small margin keeps the panel off the very bottom of the screen.
    private var maxPanelHeight: CGFloat {
        max(320, (NSScreen.main?.visibleFrame.height ?? 800) - 24)
    }

    /// Rounder than the system's own popover corner.
    private static let cornerRadius: CGFloat = 18
    /// Sized to hold every row at once, including the two that come and go.
    private static let panelHeight: CGFloat = 520
    /// The advice line runs to two lines at its longest; the memory row is always one.
    private static let adviceHeight: CGFloat = 46
    private static let memoryRowHeight: CGFloat = 37

    var body: some View {
        // One window, one height, no scrolling. The height is fixed rather than measured
        // because resizing the host window after its first layout leaves exposed system
        // glass above and below the content. Everything inside is kept to a known height —
        // the two optional rows always occupy their space — so the panel never outgrows it.
        content
            .padding(14)
            .frame(width: 350, height: min(Self.panelHeight, maxPanelHeight), alignment: .top)
            .background {
                LinearGradient(colors: Section.activity.gradient,
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
            // The panel's own corners come from the host window, not from anything SwiftUI
            // draws, so rounding them further means taking the window's background away and
            // masking its frame view instead.
            .clipShape(RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous))
            .background(PanelChrome(radius: Self.cornerRadius))
            .preferredColorScheme(.dark)
            .onAppear { model.surfaceAppeared() }
            .onDisappear { model.surfaceDisappeared() }
            .task { model.refreshDiskNumbers() }
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text("Mac Health:")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(model.health.verdict)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(healthColor)
                    }
                    Text(model.machineName)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()

                ZStack {
                    Circle()
                        .stroke(.white.opacity(0.14), lineWidth: 5)
                        .frame(width: 44, height: 44)
                    Circle()
                        .trim(from: 0, to: max(0.02, Double(model.health.score) / 100))
                        .stroke(healthColor, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .frame(width: 44, height: 44)
                        .rotationEffect(.degrees(-90))
                    Text("\(model.health.score)")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                }
            }
            .padding(.bottom, 2)

            // The single best next step, on the same footing as the score itself. Gating this
            // on a threshold left the tile showing a middling number and no way to act on it.
            // Always present, even with nothing to suggest: the panel is one fixed window,
            // and a row that comes and go would resize it.
            HStack(spacing: 8) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xFFC24B))
                Text(model.health.improvements.first?.fix ?? "Every reading is where it should be.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.75))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: Self.adviceHeight, alignment: .center)
            .background(.white.opacity(0.07))
            .glassCard(9)

            TileRow {
                StatTile(
                    icon: "internaldrive.fill",
                    title: "Macintosh HD",
                    value: "Available: \(formatBytes(model.freeSpace))",
                    valueColor: storageColor,
                    action: ("Free Up", { openMain(.cleanup) })
                )
                StatTile(
                    icon: "memorychip.fill",
                    title: "Memory",
                    value: "Pressure: \(Int(model.stats.memoryPressure * 100))%",
                    valueColor: model.stats.memoryPressure > 0.85 ? Color(hex: 0xFF6B6B) : .white.opacity(0.75),
                    action: ("Free Up", { model.reviewBiggestMemoryUser() })
                )
            }

            TileRow {
                StatTile(
                    icon: "cpu.fill",
                    title: "CPU",
                    value: "Load: \(Int(model.stats.cpuLoad * 100))%",
                    valueColor: model.stats.cpuLoad > 0.8 ? Color(hex: 0xFFC24B) : .white.opacity(0.75),
                    trailing: model.stats.topProcessName
                )
                StatTile(
                    icon: "clock.arrow.circlepath",
                    title: "Uptime",
                    value: model.health.uptimeCompact,
                    valueColor: .white.opacity(0.75)
                )
            }

            TileRow {
                StatTile(
                    icon: "wifi",
                    title: "Network",
                    value: "↑ \(formatRate(model.stats.uploadRate))",
                    secondValue: "↓ \(formatRate(model.stats.downloadRate))",
                    valueColor: .white.opacity(0.75),
                    trailing: pingReading
                )
                TrashTile()
            }

            // Also always present. It names the biggest app whatever it is holding; the Quit
            // button only appears once that is worth acting on.
            HStack(spacing: 9) {
                let hog = model.memory.hogs.first
                if let url = hog?.bundleURL {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                        .resizable().frame(width: 17, height: 17)
                } else {
                    Image(systemName: "memorychip.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 17, height: 17)
                }
                Text(hog.map { "\($0.name) is holding \(formatBytes($0.bytes))" } ?? "Reading memory use…")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(1)
                Spacer(minLength: 6)
                if let hog, hog.bytes > 1_073_741_824 {
                    Button {
                        model.memory.quit(hog)
                    } label: {
                        Text("Quit")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 9).padding(.vertical, 3)
                            .background(Capsule().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: Self.memoryRowHeight)
            .background(.white.opacity(0.07))
            .glassCard(10)

            Spacer(minLength: 0)

            Divider().overlay(.white.opacity(0.12))

            HStack(spacing: 8) {
                MenuAction(title: "Open Sweep", icon: "sparkles") { openMain(.smartCare) }
                MenuAction(title: "Smart Scan", icon: "bolt.fill") {
                    openMain(.smartCare)
                    model.scan()
                }
                Spacer()
                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
                .help("Quit Sweep")
            }
        }
    }

    private func openMain(_ section: Section) {
        // Close the popover first — leaving it hanging over the window it just opened
        // looks like the click did not register.
        dismiss()

        model.select(section)
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "main")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// Side-by-side tiles that all take the height of the tallest one in the row.
private struct TileRow<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        HStack(spacing: 8) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// The Trash is space already condemned but not yet reclaimed, so it earns a tile
/// and an action rather than just a number.
private struct TrashTile: View {
    @Environment(AppModel.self) private var model
    @State private var confirming = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: "trash.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text("Trash")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer(minLength: 0)
            }

            Text(model.stats.trashSize > 0 ? formatBytes(model.stats.trashSize) : "Empty")
                .font(.system(size: 11.5))
                .foregroundStyle(model.stats.trashSize > 1_073_741_824
                                 ? Color(hex: 0xFFC24B) : .white.opacity(0.75))

            Text(model.trashNote ?? (model.stats.trashSize > 0 ? "waiting to be reclaimed" : "nothing to reclaim"))
                .font(.system(size: 10.5))
                .foregroundStyle(model.trashNote == nil ? .white.opacity(0.45) : Color(hex: 0xFFC24B))
                // One line: the panel is a fixed height, so the tile must not grow.
                .lineLimit(1)
                .help(model.trashNote ?? "")

            Spacer(minLength: 0)

            if model.stats.trashSize > 0 {
                // Two taps rather than a dialog — sheets from a menu bar popover are unreliable,
                // and this is irreversible.
                Button {
                    guard !model.isEmptyingTrash else { return }
                    if confirming {
                        model.emptyTrash()
                        confirming = false
                    } else {
                        confirming = true
                    }
                } label: {
                    HStack(spacing: 6) {
                        if model.isEmptyingTrash {
                            ProgressView().controlSize(.mini)
                        }
                        Text(model.isEmptyingTrash
                             ? "Emptying…"
                             : (confirming ? "Tap again to confirm" : "Empty"))
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(confirming ? Color(hex: 0xFF9F45) : Color(hex: 0x8BB8FF))
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.isEmptyingTrash)
                .onChange(of: confirming) { _, isConfirming in
                    guard isConfirming else { return }
                    Task {
                        try? await Task.sleep(for: .seconds(4))
                        confirming = false
                    }
                }
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.07))
        .glassCard(10)
    }
}

private struct StatTile: View {
    var icon: String
    var title: String
    var value: String
    var secondValue: String? = nil
    var valueColor: Color = .white
    var trailing: String? = nil
    var action: (String, () -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            Text(value)
                .font(.system(size: 11.5))
                .foregroundStyle(valueColor)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)

            if let secondValue {
                Text(secondValue)
                    .font(.system(size: 11.5))
                    .foregroundStyle(valueColor)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }

            if let trailing {
                Text(trailing)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.white.opacity(0.45))
                    .lineLimit(1)
            }

            Spacer(minLength: 0)

            if let action {
                Button(action: action.1) {
                    Text(action.0)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Color(hex: 0x8BB8FF))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(.white.opacity(0.07))
        .glassCard(10)
    }
}

private struct MenuAction: View {
    var title: String
    var icon: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon).font(.system(size: 11, weight: .semibold))
                Text(title).font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 11).padding(.vertical, 6)
            .background(Capsule().fill(.white.opacity(0.14)))
        }
        .buttonStyle(.plain)
    }
}

/// Clears the host window's own background and masks its frame view, so the panel's corners
/// are the ones drawn above rather than the system's. Without clearing the background, the
/// system's square-ish glass keeps showing in the gap outside the rounder mask.
private struct PanelChrome: NSViewRepresentable {
    let radius: CGFloat

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async { apply(to: view.window) }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        DispatchQueue.main.async { apply(to: view.window) }
    }

    private func apply(to window: NSWindow?) {
        guard let window else { return }
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true

        guard let frame = window.contentView?.superview else { return }
        frame.wantsLayer = true
        frame.layer?.backgroundColor = NSColor.clear.cgColor
        frame.layer?.cornerRadius = radius
        frame.layer?.cornerCurve = .continuous
        frame.layer?.masksToBounds = true
        // The shadow is cast from the window's opaque area, which has just changed shape.
        window.invalidateShadow()
    }
}
