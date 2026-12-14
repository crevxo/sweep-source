import SwiftUI

struct DetailPane: View {
    @Environment(AppModel.self) private var model

    /// Lets the hero squircle be treated as one continuous element as it moves from the
    /// opening screen into the middle of the scanning ring, instead of one view leaving and
    /// an unrelated one arriving.
    @Namespace private var heroShape

    var body: some View {
        VStack(spacing: 0) {
            // One stack for every banner, so two showing at once never cover each other.
            if model.hasBanner {
                VStack(spacing: 10) {
                    if model.updater.hasBanner { UpdateBanner() }
                    if !model.hasFullDiskAccess { AccessBanner() }
                }
                .padding(.horizontal, 30)
                .padding(.top, 52)
            }

            ZStack {
                if model.cleaningSection != nil {
                    // Cleaning takes the whole pane in the scan's own layout, so pressing
                    // Clean feels like the second half of the scan rather than a dialog.
                    ScanningView(tick: cleaningTick, heroShape: heroShape, mode: .cleaning)
                        .transition(.opacity)
                } else if model.section == .activity {
                    ActivityView()
                        .transition(.paneChange)
                } else if let summary = model.completion {
                    CompletionView(summary: summary)
                        .transition(.paneChange)
                } else {
                    switch model.currentState {
                    case .idle:
                        HeroView(heroShape: heroShape)
                            // Only the surrounding text fades; the squircle itself is handed
                            // over by the matched geometry below.
                            .transition(.opacity)
                    case .scanning(let tick):
                        ScanningView(tick: tick, heroShape: heroShape)
                            .transition(.opacity)
                    case .done:
                        ResultsPane()
                            .transition(.paneChange)
                    }
                }
            }
        }
        // A spring rather than easeInOut: the pane settles instead of stopping dead, which
        // is most of what makes the change feel smooth rather than switched.
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.currentState)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.completion)
        .animation(.spring(response: 0.45, dampingFraction: 0.85), value: model.cleaningSection)
        .animation(.easeInOut(duration: 0.3), value: model.hasFullDiskAccess)
        .animation(.easeInOut(duration: 0.3), value: model.updater.hasBanner)
        .animation(.spring(response: 0.4, dampingFraction: 0.88), value: model.section)
        .task { model.refreshDiskNumbers() }
    }

    /// Cleanup progress in the scan's terms: the count leads the label, so a long file name
    /// truncating in the middle never hides how far along it is.
    private var cleaningTick: ScanTick {
        let p = model.cleanupProgress
        guard p.total > 0 else { return ScanTick(label: p.name) }
        return ScanTick(label: "\(p.completed) of \(p.total) · \(p.name)",
                        fraction: min(1, Double(p.completed) / Double(p.total)))
    }
}

extension AnyTransition {
    /// Used for every pane swap. The arriving view rises slightly and scales up into place
    /// while the departing one sinks and shrinks away, so the two are never both sitting at
    /// half opacity in the same spot the way a plain cross-fade leaves them.
    static var paneChange: AnyTransition {
        .asymmetric(
            insertion: .opacity
                .combined(with: .scale(scale: 0.97))
                .combined(with: .offset(y: 14)),
            removal: .opacity
                .combined(with: .scale(scale: 1.02))
                .combined(with: .offset(y: -10))
        )
    }
}

// MARK: - Idle splash

/// How much the home and scanning screens grow with the window. They are laid out for the
/// pane at the default window size and grow at a fraction of the window's own growth, so a
/// maximized window feels roomier rather than magnified.
enum HeroScale {
    static let baseSize = CGSize(width: 860, height: 640)
    static let maxScale: CGFloat = 1.35
    static let rate: CGFloat = 0.4

    static func factor(for size: CGSize) -> CGFloat {
        let growth = min(size.width / baseSize.width, size.height / baseSize.height) - 1
        return min(maxScale, 1 + max(0, growth) * rate)
    }
}

struct HeroView: View {
    @Environment(AppModel.self) private var model
    var heroShape: Namespace.ID

    /// Cursor position across the pane, normalised to -1...1 on each axis.
    @State private var tilt: CGSize = .zero

    var body: some View {
        GeometryReader { geo in
            content(scale: HeroScale.factor(for: geo.size))
        }
    }

    private func content(scale: CGFloat) -> some View {
        let section = model.section
        let artSize = 300 * scale

        return VStack(spacing: 0) {
                Spacer()

                HStack(spacing: 60 * scale) {
                    HeroArt(section: section, tilt: tilt, scale: scale)
                        .frame(width: artSize, height: artSize)
                        .matchedGeometryEffect(id: "heroSquircle", in: heroShape)
                        .onContinuousHover(coordinateSpace: .local) { phase in
                            switch phase {
                            case .active(let point):
                                tilt = CGSize(
                                    width:  clamped((point.x / artSize - 0.5) * 2),
                                    height: clamped((point.y / artSize - 0.5) * 2)
                                )
                            case .ended:
                                tilt = .zero
                            }
                        }

                    VStack(alignment: .leading, spacing: 18 * scale) {
                        Text(section.headline)
                            .font(.system(size: 52 * scale, weight: .semibold))
                            .foregroundStyle(.white)

                        Text(section.blurb)
                            .font(.system(size: 17 * scale))
                            .foregroundStyle(.white.opacity(0.78))
                            .frame(maxWidth: 340 * scale, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(width: 360 * scale, alignment: .leading)
                }

                Spacer()

            ScanButton(scale: scale)
                .padding(.bottom, 42 * scale)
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
    /// The idle screen breathes; the scanning screen sits still inside its progress ring.
    var floats: Bool = true
    /// Multiplies every size and distance below, so the hero can grow with the window.
    var scale: CGFloat = 1

    /// A timeline animation redraws every frame for as long as it exists, whether or not
    /// anyone is looking. Sweep lives in the menu bar with its window closed most of the
    /// time, so the decorative motion stops whenever the app is not the active one — an
    /// idle app has no business holding a core awake to bob a shape nobody can see.
    @Environment(\.controlActiveState) private var activeState
    private var isVisible: Bool { activeState != .inactive }

    var body: some View {
        if floats, isVisible {
            // The bob is derived from the clock rather than a repeatForever animation: SwiftUI
            // cancels repeating animations when another one touches the same view, so hovering
            // used to stop the float dead and it never started again.
            TimelineView(.animation) { context in
                let seconds = context.date.timeIntervalSinceReferenceDate
                let bob = sin(seconds * 2 * .pi / 3.4) * 9 * scale
                art(bob: bob)
            }
        } else {
            art(bob: 0)
        }
    }

    private func art(bob: Double) -> some View {
        ZStack {
            // The bloom drifts the opposite way, which sells the depth.
            Circle()
                .fill(section.accent.opacity(0.30))
                .blur(radius: 60 * scale)
                .frame(width: 260 * scale, height: 260 * scale)
                .offset(x: tilt.width * -14 * scale, y: tilt.height * -10 * scale)

            // Box and glyph live in one stack so they tilt, float and cast shadow as a single object.
            ZStack {
                GlassPlate(shape: RoundedRectangle(cornerRadius: 62 * scale, style: .continuous),
                           accent: section.accent, scale: scale)

                // Sits a touch proud of the box so it catches the light as things move.
                // Lit from the top, with a tight contact shadow and a long soft one in the
                // section colour, and it moves further with the tilt than the plate does, so
                // it reads as floating above the glass.
                Image(systemName: section.icon)
                    .font(.system(size: 74 * scale, weight: .medium))
                    .foregroundStyle(
                        LinearGradient(
                            colors: [.white, .white.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .shadow(color: .black.opacity(0.28), radius: 2 * scale, y: 2 * scale)
                    .shadow(color: section.accent.opacity(0.9), radius: 14 * scale, y: 10 * scale)
                    .offset(x: tilt.width * 9 * scale, y: tilt.height * 7 * scale)
            }
            .frame(width: 190 * scale, height: 190 * scale)
            // One offscreen pass for the blurred glow and both shadows, instead of each
            // being composited separately on every frame of the float.
            .drawingGroup()
            .rotationEffect(.degrees(-8))
            .rotation3DEffect(.degrees(tilt.height * -11), axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .rotation3DEffect(.degrees(tilt.width * 13),   axis: (x: 0, y: 1, z: 0), perspective: 0.6)
            .offset(x: tilt.width * 10 * scale, y: tilt.height * 7 * scale)
            .shadow(color: section.accent.opacity(0.6), radius: 40 * scale, y: 18 * scale)
        }
        .animation(.spring(response: 0.55, dampingFraction: 0.72), value: tilt)
        .offset(y: bob)
    }
}

// MARK: - The big round Scan button

struct ScanButton: View {
    @Environment(AppModel.self) private var model
    @State private var hovering = false
    var scale: CGFloat = 1

    var body: some View {
        let accent = model.section.accent

        Button {
            // scan() itself plays scanStart() a moment later, so a click here would stack
            // two attacks back to back right at the start — that doubling read as harsh.
            model.scan()
        } label: {
            ZStack {
                Circle()
                    .fill(accent.opacity(hovering ? 0.5 : 0.35))
                    .blur(radius: 26 * scale)
                    .frame(width: 150 * scale, height: 150 * scale)

                face(accent: accent)
            }
            .scaleEffect(hovering ? 1.045 : 1)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.spring(duration: 0.3), value: hovering)
    }

    private var label: some View {
        Text("Scan")
            .font(.system(size: 20 * scale, weight: .semibold))
            .foregroundStyle(.white)
    }

    /// Liquid Glass tinted with the section colour on macOS 26 and later, so the button
    /// matches the glass cards and refracts the glow behind it. Earlier systems keep the
    /// solid gradient disc.
    @ViewBuilder
    private func face(accent: Color) -> some View {
        if #available(macOS 26.0, *) {
            label
                .frame(width: 118 * scale, height: 118 * scale)
                .glassEffect(.regular.tint(accent.opacity(0.55)).interactive(), in: Circle())
                .shadow(color: accent.opacity(0.7), radius: (hovering ? 30 : 18) * scale, y: 6 * scale)
        } else {
            label
                .frame(width: 118 * scale, height: 118 * scale)
                .background {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [accent, accent.opacity(0.7)],
                                startPoint: .top, endPoint: .bottom
                            )
                        )
                        .overlay(Circle().stroke(.white.opacity(0.55), lineWidth: 1.5 * scale))
                        .shadow(color: accent.opacity(0.7), radius: (hovering ? 30 : 18) * scale, y: 6 * scale)
                }
        }
    }
}

// MARK: - Scanning

/// The working screen, shared by scanning and cleaning so the two read as one flow: the
/// section's artwork breathing in the middle, a title, the capsule bar and what it is on.
struct ScanningView: View {
    enum Mode { case scanning, cleaning }

    @Environment(AppModel.self) private var model
    let tick: ScanTick
    var heroShape: Namespace.ID
    var mode: Mode = .scanning
    /// Same reasoning as HeroArt: a scan running behind another app should not be paying
    /// for animation frames nobody is watching.
    @Environment(\.controlActiveState) private var activeState
    private var isVisible: Bool { activeState != .inactive }

    var body: some View {
        GeometryReader { geo in
            content(scale: HeroScale.factor(for: geo.size))
        }
    }

    private func content(scale: CGFloat) -> some View {
        let accent = model.section.accent

        return VStack(spacing: 26 * scale) {
            HStack {
                topControl
                Spacer()
            }
            // Same height whether or not there is a control, so the artwork never shifts.
            .frame(height: 33)
            .padding(.horizontal, 34)
            .padding(.top, model.hasBanner ? 18 : 46)

            Spacer()

            // The artwork carries the screen; progress reads as a capsule bar, which is the
            // same shape the sidebar gauge, health rows and memory card already use. A ring
            // wrapped around a squircle fits neither shape well.
            // A slow pulse behind the artwork. Progress that only ticks forward every few
            // seconds reads as stalled; something always moving reads as working.
            TimelineView(.animation(minimumInterval: nil, paused: !isVisible)) { context in
                let phase = context.date.timeIntervalSinceReferenceDate
                let breathe = (sin(phase * 0.85) + 1) / 2

                ZStack {
                    Circle()
                        .fill(accent.opacity(0.16 + breathe * 0.14))
                        .frame(width: 210 * scale, height: 210 * scale)
                        .blur(radius: 45 * scale)

                    HeroArt(section: model.section, floats: false, scale: scale)
                        .frame(width: 230 * scale, height: 230 * scale)
                        .matchedGeometryEffect(id: "heroSquircle", in: heroShape)
                        .scaleEffect(0.985 + breathe * 0.03)
                }
            }
            .frame(width: 230 * scale, height: 230 * scale)

            VStack(spacing: 14 * scale) {
                Text(title)
                    .font(.system(size: 26 * scale, weight: .semibold))
                    .foregroundStyle(.white)

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.white.opacity(0.15))

                    GeometryReader { geo in
                        if tick.isDeterminate {
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: [accent.opacity(0.82), accent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(6, geo.size.width * tick.fraction))
                                .animation(.easeInOut(duration: 0.35), value: tick.fraction)
                        } else {
                            TimelineView(.animation(minimumInterval: nil, paused: !isVisible)) { context in
                                let phase = context.date.timeIntervalSinceReferenceDate
                                // Nothing to measure, so a segment sweeps back and forth.
                                let travel = geo.size.width * 0.7
                                let swing = (sin(phase * 1.9) + 1) / 2
                                Capsule()
                                    .fill(accent)
                                    .frame(width: geo.size.width * 0.3)
                                    .offset(x: travel * swing)
                            }
                        }
                    }
                }
                .frame(width: 260 * scale, height: 6 * scale)

                Text(tick.label)
                    .font(.system(size: 13 * scale))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 420 * scale)
                    // This label changes many times a second. Inherited animation cross-fades
                    // each change, so two file names render on top of each other mid-fade.
                    .transaction { $0.animation = nil }
            }

            Spacer()
        }
    }

    private var title: String {
        switch mode {
        case .scanning: return "Looking through your Mac"
        case .cleaning:
            if model.cleanupStopRequested { return "Stopping" }
            return model.cleaningSection == .applications ? "Uninstalling" : "Cleaning up your Mac"
        }
    }

    /// Back while scanning; while cleaning, the same pill becomes Stop. System files have
    /// to finish in one go, so then there is nothing to press.
    @ViewBuilder private var topControl: some View {
        switch mode {
        case .scanning:
            pill("Back", icon: "chevron.left") { model.returnToSectionHome() }
        case .cleaning:
            if model.canStopCleanup {
                pill(model.cleanupStopRequested ? "Stopping after this item" : "Stop after this item",
                     icon: "stop.fill") { model.stopCleanup() }
                    .disabled(model.cleanupStopRequested)
                    .opacity(model.cleanupStopRequested ? 0.55 : 1)
            } else {
                Label("System files finish in one go, so this can't be stopped part way",
                      systemImage: "lock.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
    }

    private func pill(_ title: String, icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.white.opacity(0.8))
                .padding(.horizontal, 13)
                .padding(.vertical, 8)
                .glassPill()
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Finish screen

/// Reports what was removed and how much space is still waiting in the Trash.
struct CompletionView: View {
    @Environment(AppModel.self) private var model
    let summary: CleanupSummary

    private var headlineCaption: String {
        if summary.pendingInTrash <= 0 { return "freed" }
        if summary.pendingInTrash >= summary.freed { return "moved to Trash" }
        return "cleaned up · \(formatBytes(summary.pendingInTrash)) of it in the Trash"
    }

    @State private var landed = false
    @State private var emptying = false

    var body: some View {
        let accent = model.section.accent
        // With items left behind, the celebration shrinks so the explanations get the room.
        let compact = !model.cleanupFailures.isEmpty

        VStack(spacing: 0) {
            Spacer(minLength: 20)

            ZStack {
                Circle()
                    .fill(accent.opacity(0.32))
                    .blur(radius: 55)
                    .frame(width: 230, height: 230)

                GlassCheckmark(accent: accent, size: compact ? 88 : 128, landed: landed)
            }
            .scaleEffect(landed ? 1 : 0.85)
            // The glow may spill past its frame.
            .frame(height: compact ? 92 : 230)

            // The headline is what was cleaned, Trash included. Leading with "0 KB freed" after
            // moving gigabytes to the Trash read as a failure; the subtitle says where it went,
            // and the card below handles getting the space back.
            Text(formatBytes(summary.freed))
                .font(.system(size: compact ? 48 : 64, weight: .bold))
                .foregroundStyle(.white)
                .padding(.top, compact ? 12 : 28)

            Text(headlineCaption)
                .font(.system(size: 17))
                .foregroundStyle(.white.opacity(0.72))
                .padding(.top, 2)

            Text(summary.detail)
                .font(.system(size: 14))
                .foregroundStyle(.white.opacity(0.62))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 440)
                .padding(.top, compact ? 8 : 16)

            if compact {
                // Only scrolls when there is more than fits, so one short note sits naturally.
                ViewThatFits(in: .vertical) {
                    CleanupFailureList()
                    ScrollView { CleanupFailureList() }
                }
                .frame(maxWidth: 480)
                .padding(.top, 20)
                .layoutPriority(1)
            }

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
                        HStack(spacing: 8) {
                            if model.isEmptyingTrash {
                                ProgressView().controlSize(.small)
                            }
                            Text(model.isEmptyingTrash
                                 ? "Emptying Trash…"
                                 : "Empty Trash to reclaim \(formatBytes(summary.pendingInTrash))")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 20)
                        .padding(.vertical, 9)
                        .glassPill()
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isEmptyingTrash)
                }
                .padding(.horizontal, 26)
                .padding(.vertical, 18)
                .glassCard(14)
                .padding(.top, compact ? 20 : 26)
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
                .padding(.top, compact ? 20 : 26)
            }

            Spacer(minLength: 20)

            Button {
                model.returnToSectionHome()
            } label: {
                Text("Back to Home")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 44)
                    .padding(.vertical, 13)
                    .glassPill(accent)
                    .shadow(color: accent.opacity(0.5), radius: 16, y: 6)
            }
            .buttonStyle(.plain)
            .padding(.bottom, compact ? 28 : 46)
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
                .disabled(model.isEmptyingTrash)
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("This erases the whole Trash, including anything you put there yourself. It cannot be undone.")
        }
    }
}

/// What a clean left behind: the item, why it stayed, and what to do about it.
private struct CleanupFailureList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // Remaining app files are already among the failures, each with its own button.
            ForEach(Array(model.cleanupFailures.enumerated()), id: \.offset) { _, failure in
                HStack(alignment: .top, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        if let name = failure.name {
                            Text(name)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Text(failure.explanation)
                            .foregroundStyle(.white.opacity(0.9))
                        if let next = failure.nextStep {
                            Text(next).foregroundStyle(.white.opacity(0.68))
                        }
                    }
                    .font(.system(size: 12))
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                    if let url = failure.revealURL {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .buttonStyle(GlassButton())
                    }
                }
            }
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
                .foregroundStyle(.white.opacity(0.45))
            Text(formatBytes(value))
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(.white.opacity(dim ? 0.55 : 1))
                .monospacedDigit()
        }
    }
}
