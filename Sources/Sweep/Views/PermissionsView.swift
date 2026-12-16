import SwiftUI

struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var requesting: Permissions?
    @State private var results: [Permissions: Bool] = [:]

    private var finishLabel: String {
        guard model.isFirstLaunch else { return "Done" }
        if model.hasFullDiskAccess && Permissions.allCases.allSatisfy({ results[$0] == true }) {
            return "Continue"
        }
        return model.hasFullDiskAccess || results.values.contains(true) ? "Skip Remaining" : "Skip for Now"
    }

    var body: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                if model.isFirstLaunch {
                    Image(nsImage: NSApplication.shared.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: 68, height: 68)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: "lock.shield")
                        .font(.system(size: 30))
                        .foregroundStyle(Section.smartCare.accent)
                }
                Text(model.isFirstLaunch ? "Welcome to Sweep" : "Mac permissions")
                    .font(.system(size: 24, weight: .semibold))
                Text(model.isFirstLaunch
                     ? "Start with Smart Care to see what’s taking up space. You’ll review the results before anything is removed."
                     : "Choose what Sweep can check. You can change access in System Settings › Privacy & Security.")
                    .multilineTextAlignment(.center)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.75))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 408)
            }

            VStack(spacing: 10) {
                row("Full Disk Access", detail: "Include protected caches and app leftovers in scans.",
                    granted: model.hasFullDiskAccess) {
                    Button("Open Settings") { FileUtils.openFullDiskAccessSettings() }
                }
                ForEach(Permissions.allCases) { permission in
                    row(permission.title, detail: permission.detail, granted: results[permission] == true) {
                        if results[permission] == false {
                            Button("Open Settings") { permission.openSettings() }
                        } else {
                            Button(requesting == permission ? "Checking…" : (model.isFirstLaunch ? "Allow" : "Check Access")) {
                                requesting = permission
                            }
                            .disabled(requesting != nil)
                        }
                    }
                }
            }
            if model.isFirstLaunch {
                Text("All permissions are optional. You can set them up later in My Activity → Settings.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button { dismiss() } label: {
                Text(finishLabel)
                    .font(.system(size: 14, weight: .semibold))
                    .padding(.horizontal, 32)
                    .padding(.vertical, 10)
                    .glassPill(Section.smartCare.accent.opacity(0.55))
            }
            .buttonStyle(.plain)
            .keyboardShortcut(.defaultAction)
        }
        .foregroundStyle(.white)
        .padding(22)
        .frame(width: 520)
        .background(BackgroundGradient(section: .smartCare))
        .task(id: requesting) {
            guard let permission = requesting else { return }
            let granted = await permission.request()
            guard !Task.isCancelled else { return }
            results[permission] = granted
            requesting = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.hasFullDiskAccess = FileUtils.hasFullDiskAccess()
            // Recheck a denied permission after the user visits Settings.
            if requesting == nil { results = results.filter { $0.value } }
        }
    }

    private func row(_ title: String, detail: String, granted: Bool,
                     @ViewBuilder action: () -> some View) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 13.5, weight: .semibold))
                Text(detail)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            if granted {
                Label("Granted", systemImage: "checkmark.circle.fill")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(Color(hex: 0x39D96B))
            } else {
                action().buttonStyle(GlassButton())
            }
        }
        .padding(12)
        .glassCard(12)
    }
}
