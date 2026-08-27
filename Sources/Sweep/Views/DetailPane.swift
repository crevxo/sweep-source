import SwiftUI

struct DetailPane: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            if !model.hasFullDiskAccess {
                AccessBanner()
                    .padding(.horizontal, 30)
                    .padding(.top, 52)
            }

            ZStack {
                if model.section == .activity {
                    ActivityView()
                        .transition(.opacity)
                } else if let summary = model.completion {
                    CompletionView(summary: summary)
                        .transition(.opacity.combined(with: .scale(scale: 0.97)))
                } else {
                    switch model.currentState {
                    case .idle:
                        HeroView()
                            .transition(.opacity.combined(with: .scale(scale: 0.98)))
                    case .scanning(let tick):
                        ScanningView(tick: tick)
                            .transition(.opacity)
                    case .done:
                        ResultsPane()
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                    }
                }
            }
        }
        .animation(.easeInOut(duration: 0.35), value: model.currentState)
        .animation(.easeInOut(duration: 0.35), value: model.completion)
        .animation(.easeInOut(duration: 0.3), value: model.hasFullDiskAccess)
        .animation(.easeInOut(duration: 0.3), value: model.section)
        .task { model.refreshDiskNumbers() }
    }
}

// MARK: - Idle splash

struct HeroView: View {
    @Environment(AppModel.self) private var model

    /// Cursor position across the pane, normalised to -1...1 on each axis.
    @State private var tilt: CGSize = .zero

    var body: some View {
        let section = model.section

        VStack(spacing: 0) {
                Spacer()

                HStack(spacing: 60) {
                    HeroArt(section: section, tilt: tilt)
                        .frame(width: 300, height: 300)
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            switch phase {
                            case .active(let point):
                                tilt = CGSize(
                                    width:  clamped((point.x / 300 - 0.5) * 2),
                                    height: clamped((point.y / 300 - 0.5) * 2)
                                )
                            case .ended:
                                tilt = .zero
                            }
                        }

                    VStack(alignment: .leading, spacing: 18) {
                        Text(section.headline)
                            .font(.system(size: 52, weight: .semibold))
                            .foregroundStyle(.white)

                        Text(section.blurb)
                            .font(.system(size: 17))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(maxWidth: 340, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)

                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(section.bullets, id: \.1) { icon, label in
                                HStack(spacing: 13) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                                            .fill(section.accent.opacity(0.28))
                                            .frame(width: 32, height: 32)
                                        Image(systemName: icon)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(.white)
                                    }
                                    Text(label)
                                        .font(.system(size: 16, weight: .semibold))
                                        .foregroundStyle(.white)
                                }
                            }
                        }
                        .padding(.top, 8)
                    }
                    .frame(width: 360, alignment: .leading)
                }

                Spacer()

            ScanButton()
                .padding(.bottom, 42)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func clamped(_ value: CGFloat) -> CGFloat {
        min(1, max(-1, value))
    }
}

/// Abstract gradient artwork — one shape per section, drawn rather than shipped as assets.
/// It breathes on its own and leans toward the cursor.
struct HeroArt: View {
    let section: Section
    var tilt: CGSize = .zero

    var body: some View {
        // The bob is derived from the clock rather than a repeatForever animation: SwiftUI
        // cancels repeating animations when another one touches the same view, so hovering
        // used to stop the float dead and it never started again.
        TimelineView(.animation) { context in
            let seconds = context.date.timeIntervalSinceReferenceDate
            let bob = sin(seconds * 2 * .pi / 3.4) * 9
            art(bob: bob)
        }
    }

    private func art(bob: Double) -> some View {
        ZStack {
            // The bloom drifts the opposite way, which sells the depth.
            Circle()
                .fill(section.accent.opacity(0.30))
                .blur(radius: 60)
                .frame(width: 260, height: 260)
                .offset(x: tilt.width * -14, y: tilt.height * -10)

            // Box and glyph live in one stack so they tilt, float and cast shadow as a single object.
            ZStack {
                RoundedRectangle(cornerRadius: 62, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [
                                .white.opacity(0.92),
                                section.accent.opacity(0.85),
                                section.accent.opacity(0.35)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: 62, style: .continuous)
                            .stroke(.white.opacity(0.5), lineWidth: 1.2)
                    }

                // Sits a touch proud of the box so it catches the light as things move.
                Image(systemName: section.icon)
                    .font(.system(size: 74, weight: .medium))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.22), radius: 10, y: 4)
                    .offset(x: tilt.width * 5, y: tilt.height * 4)
            }
            .frame(width: 190, height: 190)
            .rotationEffect(.degrees(-8))
            .rotation3DEffect(.degrees(tilt.height * -11), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tilt.width * 13),   axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .offset(x: tilt.width * 10, y: tilt.height * 7)
            .shadow(color: section.accent.opacity(0.6), radius: 40, y: 18)
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.72), value: tilt)
        .offset(y: bob)
    }
}

// MARK: - The big round Scan button

struct ScanButton: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        let accent = model.section.accent

        Button {
            model.scan()
        } label: {
            ZStack {
                Circle()
                    .fill(accent.opacity(0.35))
                    .blur(radius: 26)
                    .frame(width: 150, height: 150)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [accent, accent.opacity(0.7)],
                            startPoint: .top, endPoint: .bottom
                        )
                    )
                    .frame(width: 118, height: 118)
                    .overlay(Circle().stroke(.white.opacity(0.55), lineWidth: 1.5))
                    .shadow(color: accent.opacity(0.7), radius: hovering ? 30 : 18, y: 6)

                Text("Scan")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .scaleEffect(hovering ? 1.045 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(duration: 0.3), value: hovering)
    }
}

// MARK: - Scanning

struct ScanningView: View {
    @Environment(AppModel.self) private var model
    let tick: ScanTick
    @State private var spin = false

    var body: some View {
        let accent = model.section.accent

        VStack(spacing: 26) {
            HStack {
                Button {
                    model.returnToSectionHome()
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.white.opacity(0.8))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.10))
                        .glassCard(9)
                }
                .buttonStyle(.plain)
                Spacer()
            }
            .padding(.horizontal, 34)
            .padding(.top, model.hasFullDiskAccess ? 46 : 18)

            Spacer()

            ZStack {
                Circle()
                    .stroke(.white.opacity(0.14), lineWidth: 6)
                    .frame(width: 132, height: 132)

                // A known length where we have one, a moving arc where we do not.
                Circle()
                    .trim(from: 0, to: tick.isDeterminate ? max(0.02, tick.fraction) : 0.24)
                    .stroke(
                        LinearGradient(colors: [accent, accent.opacity(0.35)], startPoint: .top, endPoint: .bottom),
                        style: StrokeStyle(lineWidth: 6, lineCap: .round)
                    )
                    .frame(width: 132, height: 132)
                    .rotationEffect(.degrees(tick.isDeterminate ? -90 : (spin ? 360 : 0)))
                    .animation(
                        tick.isDeterminate
                            ? .easeInOut(duration: 0.35)
                            : .linear(duration: 1.1).repeatForever(autoreverses: false),
                        value: tick.isDeterminate ? tick.fraction : (spin ? 1 : 0)
                    )

                if tick.isDeterminate {
                    Text("\(Int(tick.fraction * 100))%")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                } else {
                    Image(systemName: model.section.icon)
                        .font(.system(size: 34, weight: .medium))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }

            VStack(spacing: 7) {
                Text("Looking through your Mac")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                Text(tick.label)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .frame(maxWidth: 420)
            }

            Spacer()
        }
        .onAppear { spin = true }
    }
}

// MARK: - Finish screen

/// The ending people actually remember: what they got back, not what was wrong.
struct CompletionView: View {
    @Environment(AppModel.self) private var model
    let summary: CleanupSummary

    @State private var landed = false
    @State private var emptying = false

    var body: some View {
        let accent = model.section.accent

        VStack(spacing: 0) {
            Spacer()

            ZStack {
                Circle()
                    .fill(accent.opacity(0.32))
                    .blur(radius: 55)
                    .frame(width: 230, height: 230)

                Circle()
                    .fill(LinearGradient(colors: [accent, accent.opacity(0.6)],
                                         startPoint: .top, endPoint: .bottom))
                    .frame(width: 128, height: 128)
                    .overlay(Circle().stroke(.white.opacity(0.5), lineWidth: 1.5))

                Image(systemName: "checkmark")
                    .font(.system(size: 54, weight: .bold))
                    .foregroundStyle(.white)
                    .scaleEffect(landed ? 1 : 0.4)
                    .opacity(landed ? 1 : 0)
            }
            .scaleEffect(landed ? 1 : 0.85)

            Text(formatBytes(summary.freed))
                .font(.system(size: 64, weight: .bold))
                .foregroundStyle(.white)
                .padding(.top, 28)

            Text(summary.pendingInTrash > 0 ? "moved to the Trash" : "freed up")
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.top, 2)

            Text(summary.detail)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
                .padding(.top, 16)

            if summary.pendingInTrash > 0 {
                // Moving to the Trash does not give the space back yet — saying otherwise
                // would show an identical before/after and look broken, because it is.
                VStack(spacing: 12) {
                    HStack(spacing: 9) {
                        Image(systemName: "trash.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.7))
                        Text("Still in your Trash, so the space is not back yet.")
                            .font(.system(size: 13))
                            .foregroundStyle(.white.opacity(0.8))
                    }

                    Button {
                        emptying = true
                    } label: {
                        Text("Empty Trash to reclaim \(formatBytes(summary.pendingInTrash))")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 9)
                            .background(Capsule().fill(.white.opacity(0.18)))
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .glassCard(14)
                .padding(.top, 26)
            } else {
                // The before/after is the proof, so it gets its own card.
                HStack(spacing: 0) {
                    FreeSpaceStat(label: "Free before", value: summary.freeBefore, dim: true)
                    Image(systemName: "arrow.right")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.horizontal, 22)
                    FreeSpaceStat(label: "Free now", value: summary.freeAfter, dim: false)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .glassCard(14)
                .padding(.top, 26)
            }

            Spacer()

            Button {
                model.returnToSectionHome()
            } label: {
                Text("Back to Home")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 44)
                    .padding(.vertical, 13)
                    .background {
                        Capsule().fill(LinearGradient(colors: [accent, accent.opacity(0.72)],
                                                      startPoint: .top, endPoint: .bottom))
                    }
                    .shadow(color: accent.opacity(0.5), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
            .padding(.bottom, 46)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            withAnimation(.spring(response: 0.5, dampingFraction: 0.6).delay(0.08)) {
                landed = true
            }
        }
        .confirmationDialog(
            "Permanently erase everything in your Trash?",
            isPresented: $emptying,
            titleVisibility: .visible
        ) {
            Button("Empty Trash", role: .destructive) { model.emptyTrash() }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This erases the whole Trash, including anything you put there yourself. It cannot be undone.")
        }
    }
}

private struct FreeSpaceStat: View {
    let label: String
    let value: Int64
    let dim: Bool

    var body: some View {
        VStack(spacing: 4) {
            Text(label)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.6)
                .foregroundStyle(.white.opacity(0.45))
            Text(formatBytes(value))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(dim ? 0.55 : 1))
                .monospacedDigit()
        }
    }
}
