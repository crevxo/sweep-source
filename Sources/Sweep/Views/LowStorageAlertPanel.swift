import AppKit
import SwiftUI

@MainActor
final class LowStorageAlertPanel {
    static let shared = LowStorageAlertPanel()

    private(set) var panel: NSPanel?
    var onReview: (() -> Void)?

    func show(freeSpace: Int64) -> Bool {
        guard onReview != nil, let screen = NSScreen.main else { return false }
        close()
        let view = LowStorageAlertView(
            freeSpace: freeSpace,
            onReview: { [weak self] in
                self?.close()
                self?.onReview?()
            },
            onDismiss: { [weak self] in self?.close() }
        )
        let hosting = NSHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: 380, height: 1)
        hosting.layoutSubtreeIfNeeded()
        let height = ceil(hosting.fittingSize.height)
        hosting.frame.size.height = height > 20 ? height : 120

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
        panel.setFrameOrigin(NSPoint(
            x: screen.visibleFrame.maxX - hosting.frame.width - 20,
            y: screen.visibleFrame.maxY - hosting.frame.height - 20
        ))
        // Visibility notifications must already recognise this as an alert, not a main window.
        self.panel = panel
        panel.orderFrontRegardless()
        return true
    }

    func close() {
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct LowStorageAlertView: View {
    let freeSpace: Int64
    var onReview: () -> Void
    var onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 11) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 20))
                .foregroundStyle(Section.cleanup.accent)
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 8) {
                Text("Only \(formatBytes(freeSpace)) left on your Mac")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 8) {
                    Button(action: onReview) {
                        Text("Review")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Section.activity.accent))
                    }
                    .buttonStyle(.plain)

                    Button(action: onDismiss) {
                        Text("Not now")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(13)
        .frame(width: 380, alignment: .leading)
        .background(Color(hex: 0x1E1B3A))
        .glassCard(16)
        .preferredColorScheme(.dark)
    }
}
