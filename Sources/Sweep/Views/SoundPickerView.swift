import SwiftUI

/// Lets the sound for each moment be auditioned and swapped without leaving the app.
///
/// Existing so sounds can actually be judged by ear rather than by sending files back and
/// forth — every row plays live, right here.
struct SoundPickerView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var model

    /// Base name grouped by its category prefix ("confirmation_001" -> "confirmation").
    private var categories: [(name: String, files: [String])] {
        var grouped: [String: [String]] = [:]
        for file in Sound.libraryFiles {
            let category = String(file.split(separator: "_").dropLast().joined(separator: "_"))
            grouped[category, default: []].append(file)
        }
        return grouped.keys.sorted().map { ($0, grouped[$0]!.sorted()) }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choose Sounds")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
            .padding(20)

            Divider().overlay(.white.opacity(0.12))

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("CURRENT SOUNDS")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.4))

                        ForEach(Sound.Role.allCases, id: \.self) { role in
                            RoleRow(role: role, categories: categories)
                        }
                    }

                    VStack(alignment: .leading, spacing: 10) {
                        Text("BROWSE ALL \(Sound.libraryFiles.count)")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.white.opacity(0.4))

                        ForEach(categories, id: \.name) { category in
                            CategoryGroup(name: category.name, files: category.files)
                        }
                    }
                }
                .padding(20)
            }
        }
        .frame(width: 480, height: 560)
        .background(
            LinearGradient(colors: model.section.gradient, startPoint: .topLeading, endPoint: .bottomTrailing)
        )
    }
}

private struct RoleRow: View {
    let role: Sound.Role
    let categories: [(name: String, files: [String])]
    @Environment(AppModel.self) private var model
    @State private var current: String?

    var body: some View {
        HStack(spacing: 10) {
            Text(role.label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 110, alignment: .leading)

            Text(current ?? "Synthesized")
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.6))
                .lineLimit(1)

            Spacer()

            Button {
                if let current {
                    Sound.preview(current)
                } else {
                    trigger(role)
                }
            } label: {
                Image(systemName: "play.circle.fill")
                    .font(.system(size: 20))
                    .foregroundStyle(model.section.accent)
            }
            .buttonStyle(.plain)

            Menu {
                Button("Synthesized (default)") {
                    Sound.setAssignment(nil, for: role)
                    current = nil
                }
                Divider()
                ForEach(categories, id: \.name) { category in
                    Menu(category.name.capitalized) {
                        ForEach(category.files, id: \.self) { file in
                            Button(file) {
                                Sound.setAssignment(file, for: role)
                                current = file
                                Sound.preview(file)
                            }
                        }
                    }
                }
            } label: {
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .padding(6)
                    .background(.white.opacity(0.12))
                    .glassCard(6)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
        }
        .padding(10)
        .background(.white.opacity(0.05))
        .glassCard(10)
        .onAppear { current = Sound.assignment(for: role) }
    }

    /// Plays the actual in-app sound for this role, synthesized voice included, so "Synthesized"
    /// can be auditioned too, not just files.
    private func trigger(_ role: Sound.Role) {
        switch role {
        case .scanStart:    Sound.scanStart()
        case .scanComplete: Sound.scanComplete()
        case .cleanComplete: Sound.cleanComplete()
        case .removed:       Sound.removed()
        case .failed:        Sound.failed()
        case .click:         Sound.clickDown()
        }
    }
}

private struct CategoryGroup: View {
    let name: String
    let files: [String]
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { expanded.toggle() }
            } label: {
                HStack {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.white.opacity(0.5))
                    Text(name.capitalized)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                    Spacer()
                    Text("\(files.count)")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.4))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if expanded {
                VStack(spacing: 4) {
                    ForEach(files, id: \.self) { file in
                        HStack {
                            Text(file)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.white.opacity(0.65))
                            Spacer()
                            Button {
                                Sound.preview(file)
                            } label: {
                                Image(systemName: "play.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.white.opacity(0.7))
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.leading, 18)
                        .padding(.vertical, 3)
                    }
                }
            }
        }
    }
}
