import SwiftUI

/// Shown over the whole window while files are being removed. The window underneath is
/// disabled for the duration, so this has to read as deliberate: a dimmed backdrop and one
/// card in the section's own colours, rather than a small grey box floating over results.
struct CleanupProgressCard: View {
    @Environment(AppModel.self) private var model

    private var progress: CleanupProgress { model.cleanupProgress }
    private var accent: Color { model.section.accent }

    private var fraction: Double {
        guard progress.total > 0 else { return 0 }
        return min(1, Double(progress.completed) / Double(progress.total))
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.38)
                .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: model.section.icon)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(accent.opacity(0.55))
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.cleanupStopRequested ? "Stopping" : "Cleaning up")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                        Text(progress.name)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.6))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                }

                if progress.total > 0 {
                    VStack(alignment: .leading, spacing: 9) {
                        // Same capsule the scan screen uses, so cleaning looks like the
                        // second half of the same flow rather than a different app.
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.14))
                                Capsule()
                                    .fill(LinearGradient(colors: [accent.opacity(0.8), accent],
                                                         startPoint: .leading, endPoint: .trailing))
                                    .frame(width: max(8, geo.size.width * fraction))
                                    .animation(.easeInOut(duration: 0.3), value: fraction)
                            }
                        }
                        .frame(height: 8)

                        HStack {
                            Text("\(progress.completed) of \(progress.total) items")
                            Spacer()
                            Text("\(Int((fraction * 100).rounded()))%")
                        }
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .monospacedDigit()
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small).tint(.white)
                        Text("Getting ready")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                }

                if model.canStopCleanup {
                    Button {
                        model.stopCleanup()
                    } label: {
                        Text(model.cleanupStopRequested ? "Stopping after this item…" : "Stop after this item")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.white.opacity(model.cleanupStopRequested ? 0.5 : 0.9))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                    .disabled(model.cleanupStopRequested)
                } else {
                    Text("System files have to finish in one go, so this can't be stopped part way.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.5))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(22)
            .frame(width: 380)
            .background {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(LinearGradient(colors: model.section.gradient,
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .fill(.black.opacity(0.18))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(.white.opacity(0.12), lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.35), radius: 30, y: 12)
            }
        }
        .transition(.opacity)
    }
}
