import SwiftUI

/// Without Full Disk Access every scan silently under-reports, so say so rather than
/// letting the user think their Mac is already clean.
struct AccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Sweep can only see part of your disk")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("macOS hides most of your Library until you allow Full Disk Access. Results will look far smaller than they are.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.65))
            }

            Spacer()

            Button {
                model.reopenPermissions()
            } label: {
                Text("Fix This")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassPill()
            }
            .buttonStyle(.plain)

            Button {
                model.refreshDiskNumbers()
            } label: {
                Text("Recheck")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .glassPill()
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 13)
        .glassCard(12, tint: .orange.opacity(0.28))
    }
}
