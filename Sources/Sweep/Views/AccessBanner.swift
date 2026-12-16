import SwiftUI

struct AccessBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 2) {
                Text("Some files may be missing from scans")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                Text("Full Disk Access lets Sweep check protected caches and app leftovers.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.65))
            }

            Spacer()

            Button {
                model.reopenPermissions()
            } label: {
                Text("Review Access")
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
