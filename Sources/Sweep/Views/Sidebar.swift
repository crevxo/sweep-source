import SwiftUI

struct Sidebar: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Room for the traffic lights.
            Spacer().frame(height: 84)

            ForEach(Section.scanSections) { section in
                SidebarRow(
                    section: section,
                    isActive: model.section == section
                ) {
                    model.section = section
                }
            }

            Spacer(minLength: 20)

            // Sits apart from the scanning sections, the way a dashboard should.
            SidebarRow(
                section: .activity,
                isActive: model.section == .activity
            ) {
                model.section = .activity
            }
            .padding(.bottom, 16)

            DiskGauge()
                .padding(.horizontal, 16)

            Text(versionLabel)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.32))
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 16)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .overlay(alignment: .trailing) {
            // Barely-there seam, the only thing separating sidebar from content.
            Rectangle()
                .fill(.white.opacity(0.07))
                .frame(width: 1)
        }
    }

    private var versionLabel: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "Sweep v\(version ?? "0")"
    }
}

private struct SidebarRow: View {
    let section: Section
    let isActive: Bool
    var action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 13) {
                Image(systemName: section.icon)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isActive ? section.accent : .white.opacity(0.75))
                    .frame(width: 22)

                Text(section.title)
                    .font(.system(size: 15, weight: isActive ? .semibold : .regular))
                    .foregroundStyle(.white.opacity(isActive ? 1 : 0.82))

                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 15)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.white.opacity(isActive ? 0.14 : (hovering ? 0.07 : 0)))
                    .overlay {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(.white.opacity(isActive ? 0.18 : 0), lineWidth: 1)
                    }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.easeOut(duration: 0.2), value: isActive)
    }
}

/// The "how full is this Mac" bar at the bottom of the sidebar.
private struct DiskGauge: View {
    @Environment(AppModel.self) private var model

    private var used: Int64 { max(0, model.totalSpace - model.freeSpace) }
    private var fraction: Double {
        guard model.totalSpace > 0 else { return 0 }
        return Double(used) / Double(model.totalSpace)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MACINTOSH HD")
                .font(.system(size: 9.5, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(.white.opacity(0.45))

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.14))
                    Capsule()
                        .fill(LinearGradient(
                            colors: [model.section.accent, model.section.accent.opacity(0.55)],
                            startPoint: .leading, endPoint: .trailing
                        ))
                        .frame(width: max(4, geo.size.width * fraction))
                }
            }
            .frame(height: 6)

            Text("\(formatBytes(model.freeSpace)) free of \(formatBytes(model.totalSpace))")
                .font(.system(size: 11))
                .foregroundStyle(.white.opacity(0.62))
        }
        .animation(.easeInOut(duration: 0.5), value: fraction)
    }
}
