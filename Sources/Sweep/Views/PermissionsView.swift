import SwiftUI

/// Shown once on first launch, and reachable afterwards from the access banner.
/// Sweep cannot grant any of this itself, so the job here is to make each step obvious
/// and to show honestly whether it worked.
struct PermissionsView: View {
    @Environment(AppModel.self) private var model
    var onFinish: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                Image(systemName: "lock.open.fill")
                    .font(.system(size: 30))
                    .foregroundStyle(Color(hex: 0xC65CFF))

                Text("Let Sweep see your Mac")
                    .font(.system(size: 24, weight: .semibold))
                    .foregroundStyle(.white)

                Text("macOS keeps these locked until you say otherwise. Sweep works without them, but it will miss most of what it is looking for.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.68))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 430)
            }
            .padding(.top, 34)
            .padding(.bottom, 22)

            VStack(spacing: 10) {
                ForEach(model.permissions.items) { item in
                    PermissionRow(item: item)
                }
            }
            .padding(.horizontal, 26)

            Spacer(minLength: 18)

            VStack(spacing: 10) {
                Button(action: onFinish) {
                    Text(model.permissions.allGranted ? "Start using Sweep" : "Continue anyway")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 34)
                        .padding(.vertical, 11)
                        .background(
                            Capsule().fill(
                                model.permissions.allGranted
                                    ? Color(hex: 0x39D96B)
                                    : Color.white.opacity(0.18)
                            )
                        )
                }
                .buttonStyle(.plain)

                Text("You can change any of this later in System Settings › Privacy & Security.")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.45))
            }
            .padding(.bottom, 26)
        }
        .frame(width: 520)
        .background(
            LinearGradient(colors: Section.smartCare.gradient,
                           startPoint: .topLeading, endPoint: .bottomTrailing)
        )
        .task {
            model.permissions.refresh()
        }
        .onReceive(Timer.publish(every: 2, on: .main, in: .common).autoconnect()) { _ in
            // Full Disk Access is granted in another app entirely, so poll while this is open.
            model.permissions.refresh()
        }
    }
}

private struct PermissionRow: View {
    @Environment(AppModel.self) private var model
    let item: Permissions.Item

    private var granted: Bool { item.state == .granted }

    var body: some View {
        HStack(alignment: .top, spacing: 13) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle.dashed")
                .font(.system(size: 17))
                .foregroundStyle(granted ? Color(hex: 0x39D96B) : .white.opacity(0.45))
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 3) {
                Text(item.title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Text(item.why)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.62))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if granted {
                Text("Granted")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(Color(hex: 0x39D96B))
            } else {
                Button {
                    if item.manualOnly {
                        model.permissions.openPrivacySettings(for: item.id)
                    } else {
                        model.permissions.request(item.id)
                    }
                } label: {
                    Text(item.manualOnly ? "Open Settings" : "Allow")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(.white.opacity(0.2)))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(13)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(12)
    }
}
