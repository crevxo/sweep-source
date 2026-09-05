import SwiftUI

/// A storage card in My Activity. Smart Care keeps its original hero.
struct StorageOverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("What’s taking up space").font(.system(size: 15, weight: .semibold))
                Spacer()
                if model.storage.measuring { ProgressView().controlSize(.small) }
                else {
                    Button("Refresh") { model.storage.updated = nil; Task { await model.storage.refresh() } }
                        .buttonStyle(.plain).foregroundStyle(model.section.accent)
                }
            }
            if model.storage.entries.isEmpty {
                Text("Measuring your biggest folders…")
                    .font(.system(size: 13)).foregroundStyle(.white.opacity(0.6))
                    .frame(height: 150)
            }
            ForEach(model.storage.entries) { entry in
                Button { model.openStorage(entry) } label: {
                    HStack(spacing: 12) {
                        Image(systemName: entry.icon).frame(width: 22).foregroundStyle(model.section.accent)
                        Text(entry.title).font(.system(size: 13, weight: .medium))
                        Spacer()
                        Text(formatBytes(entry.bytes)).monospacedDigit().font(.system(size: 13))
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                    }
                    .padding(12).background(.white.opacity(0.05)).glassCard(9)
                }
                .buttonStyle(.plain)
            }
            Text("Quick estimates for these folders, not a full disk breakdown. Videos covers your Movies folder. Restricted or large folders may be undercounted.")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(0.5))
        }
        .padding(18).glassCard(15)
        .foregroundStyle(.white)
        .task { await model.storage.refresh() }
    }
}
