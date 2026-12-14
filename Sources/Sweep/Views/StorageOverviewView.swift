import SwiftUI

/// The biggest folders, as a card in My Activity. Each row opens where Sweep can clean it.
struct StorageOverviewView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "What’s taking up space", icon: "internaldrive.fill", accessory: AnyView(refresh)) {
            if model.storage.entries.isEmpty {
                Text("Measuring your biggest folders…")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.65))
                    .frame(minHeight: 150, alignment: .top)
            }
            VStack(spacing: 0) {
                ForEach(model.storage.entries) { entry in
                    if entry.id != model.storage.entries.first?.id { Divider().overlay(.white.opacity(0.07)) }
                    Button { model.openStorage(entry) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: entry.icon)
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.72))
                                .frame(width: 18)
                            Text(entry.title)
                                .foregroundStyle(.white.opacity(0.85))
                            Spacer(minLength: 8)
                            Text(formatBytes(entry.bytes))
                                .fontWeight(.medium)
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.5))
                        }
                        .font(.system(size: 13))
                        .padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .help("Estimates. Restricted or very large folders may be undercounted.")
        .task { await model.storage.refresh() }
    }

    @ViewBuilder private var refresh: some View {
        if model.storage.measuring {
            ProgressView().controlSize(.small)
        } else {
            Button {
                model.storage.updated = nil
                Task { await model.storage.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.72))
            }
            .buttonStyle(.plain)
            .help("Measure again")
            .accessibilityLabel("Measure again")
        }
    }
}
