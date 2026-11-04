import AppKit
import SwiftUI

/// A small floating card in the corner of the screen. Sweep draws its own rather than using a
/// system notification so the Quit button is guaranteed to be there and to work immediately.
@MainActor
final class MemoryAlertPanel {
    static let shared = MemoryAlertPanel()

    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?

    /// Set by the app at launch so the Quit button can act.
    weak var monitor: MemoryMonitor?

    /// `manual` is for the Free Up button, where the user asked for this rather than being
    /// interrupted by it: the card asks before quitting anything, drops the snooze options
    /// that only make sense for an unprompted warning, and waits instead of timing out.
    enum Reason { case threshold, manual, pressure, growth }

    func show(hog: MemoryHog, manual: Bool = false) {
        show(hog: hog, reason: manual ? .manual : .threshold)
    }

    func show(hog: MemoryHog, reason: Reason) {
        let manual = reason == .manual
        close()

        let view = MemoryAlertView(
            hog: hog,
            isManual: manual,
            isPressure: reason == .pressure,
            growth: reason == .growth ? hog.growth : nil,
            onQuit: { [weak self] in
                if reason == .growth {
                    self?.show(hog: hog, manual: true)
                    return
                }
                self?.monitor?.quit(hog)
                self?.close()
            },
            onSnooze: { [weak self] length in
                self?.monitor?.snooze(hog, length)
                self?.close()
            },
            onDismiss: { [weak self] in self?.close() }
        )

        // Let the view state its own height instead of forcing one; a short message in a
        // fixed-height box just reads as wasted space. The width has to be applied and laid
        // out first, or SwiftUI has nothing to measure against and reports a height of zero.
        let width: CGFloat = 380
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: 1)
        hosting.layoutSubtreeIfNeeded()

        let measured = ceil(hosting.fittingSize.height)
        let height = measured > 20 ? measured : 120   // floor, so a bad measure never hides the alert
        hosting.frame = NSRect(x: 0, y: 0, width: width, height: height)

        let panel = NSPanel(
            contentRect: hosting.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isMovableByWindowBackground = true

        if let screen = NSScreen.main {
            let frame = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: frame.maxX - hosting.frame.width - 20,
                y: frame.maxY - hosting.frame.height - 20
            ))
        }

        panel.orderFrontRegardless()
        self.panel = panel

        // An unprompted warning goes away on its own, like a notification would. A card the
        // user opened waits for an answer.
        guard !manual else { return }
        let work = DispatchWorkItem { [weak self] in self?.close() }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 20, execute: work)
    }

    func close() {
        dismissWork?.cancel()
        dismissWork = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct MemoryAlertView: View {
    let hog: MemoryHog
    var isManual: Bool = false
    var isPressure: Bool = false
    var growth: MemoryGrowth.Change? = nil
    var onQuit: () -> Void
    var onSnooze: (MemoryMonitor.SnoozeLength) -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            if let url = hog.bundleURL {
                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                    .resizable()
                    .frame(width: 32, height: 32)
            } else {
                Image(systemName: "memorychip.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(isManual ? "Quit \(hog.name)?"
                     : growth != nil ? hog.name
                     : isPressure ? "Your Mac is short on memory"
                     : "\(hog.name) is using a lot of memory")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)

                Text(growth?.detail ?? (isManual
                     ? "It is holding \(formatBytes(hog.bytes))\(hog.growth == nil ? ", more than anything else open" : ""). It will ask you to save any unsaved work first."
                     : isPressure
                     ? "\(hog.name) is holding \(formatBytes(hog.bytes)) and has not been used in over half an hour. Quitting it is the fastest way to get memory back."
                     : "\(formatBytes(hog.bytes)) right now. Quitting it will free that up."))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button(action: onQuit) {
                        Text("Quit \(hog.name)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color(hex: 0x8B7BFF)))
                    }
                    .buttonStyle(.plain)
                    .layoutPriority(1)

                    Button(action: onDismiss) {
                        Text(isManual ? "Cancel" : "Not now")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)

                    // Muting for a while is the common case, so the durations are one tap away.
                    // Nothing to mute when the user opened this card themselves.
                    if !isManual {
                    Menu {
                        ForEach(MemoryMonitor.SnoozeLength.allCases.filter { !$0.isLasting }, id: \.self) { length in
                            Button(length.label) { onSnooze(length) }
                        }
                        Divider()
                        ForEach(MemoryMonitor.SnoozeLength.allCases.filter(\.isLasting), id: \.self) { length in
                            Button(length.label) { onSnooze(length) }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text("Ignore")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .bold))
                        }
                        .foregroundStyle(.white.opacity(0.7))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.white.opacity(0.12)))
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(13)
        .frame(width: 380, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(hex: 0x1E1B3A))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(.white.opacity(0.14), lineWidth: 1)
                }
        }
        .preferredColorScheme(.dark)
    }
}
