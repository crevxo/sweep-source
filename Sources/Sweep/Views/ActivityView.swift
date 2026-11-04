import SwiftUI

struct ActivityView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                header

                // Two columns that each stack their cards at natural height, rather than rows
                // that stretch every card to match its neighbour. Stretching is what left
                // Memory Watch and Time Saved with large empty areas under content that had
                // already ended. The cards are split so the columns come out close in height:
                // the tall health card with Memory Watch, the three shorter ones opposite.
                HStack(alignment: .top, spacing: 14) {
                    VStack(spacing: 14) {
                        MacHealthCard().fixedSize(horizontal: false, vertical: true)
                        MemoryCard().fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                    VStack(spacing: 14) {
                        StorageClearedCard().fixedSize(horizontal: false, vertical: true)
                        TimeSavedCard().fixedSize(horizontal: false, vertical: true)
                        RecentActivityCard().fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity)
                }

                StorageOverviewView()

                RemovalCard()

                RecommendationsCard()
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 26)
        }
        .padding(.top, model.hasFullDiskAccess ? 46 : 18)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline) {
            Text("My Activity")
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()
            if let first = model.activity.firstDate {
                Text("Since \(first.formatted(date: .abbreviated, time: .omitted))")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.55))
            }
        }
        .padding(.bottom, 4)
    }
}

// MARK: - Cards

private struct Card<Content: View>: View {
    var title: String
    var icon: String
    /// Optional control pinned to the right of the title, for cards that own a mode of
    /// their own rather than just showing readings.
    var accessory: AnyView? = nil
    @ViewBuilder var content: Content

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                Text(title)
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                if let accessory {
                    Spacer(minLength: 8)
                    accessory
                }
            }
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glassCard(15)
    }
}

private struct MacHealthCard: View {
    @Environment(AppModel.self) private var model
    /// Off by default: the readings are the point, and the explanations are there for the
    /// one time someone wonders what swap is.
    @State private var explaining = false

    private var color: Color {
        switch model.health.score {
        case 90...:   return Color(hex: 0x39D96B)
        case 75..<90: return Color(hex: 0x8FD64B)
        case 55..<75: return Color(hex: 0xFFC24B)
        case 35..<55: return Color(hex: 0xFF9F45)
        default:      return Color(hex: 0xFF6B6B)
        }
    }

    var body: some View {
        Card(
            title: "Mac Health",
            icon: "heart.fill",
            accessory: AnyView(
                Button {
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                        explaining.toggle()
                    }
                } label: {
                    Image(systemName: explaining ? "info.circle.fill" : "info.circle")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(explaining ? 0.95 : 0.5))
                }
                .buttonStyle(.plain)
                .help(explaining ? "Hide what each reading means" : "What does each reading mean?")
            )
        ) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 16) {
                    // The dial carries the number; the word carries the meaning.
                    ZStack {
                        Circle()
                            .stroke(.white.opacity(0.12), lineWidth: 8)
                            .frame(width: 84, height: 84)
                        Circle()
                            .trim(from: 0, to: max(0.02, Double(model.health.score) / 100))
                            .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                            .frame(width: 84, height: 84)
                            .rotationEffect(.degrees(-90))
                        Text("\(model.health.score)")
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(.white)
                            .monospacedDigit()
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        Text(model.health.verdict)
                            .font(.system(size: 26, weight: .bold))
                            .foregroundStyle(color)
                        Text(model.machineName)
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.55))
                    }
                    Spacer()
                }

                if HealthHistory.canGraph(model.healthHistory.points) {
                    HealthHistoryGraph(points: model.healthHistory.points,
                                       cleanDates: model.activity.records.map(\.date), color: color)
                }

                Divider().overlay(.white.opacity(0.10))

                VStack(spacing: explaining ? 13 : 9) {
                    ForEach(model.health.factors) { factor in
                        HealthFactorRow(factor: factor, explaining: explaining)
                    }
                }

                // Always present. A score with no explanation of how to move it is just a
                // number, so the card ends with the actual next steps rather than showing
                // advice only once a reading has crossed some threshold.
                HealthAdvice(improvements: model.health.improvements)
            }
        }
        .task {
            model.refreshDiskNumbers()
        }
    }
}

private struct HealthHistoryGraph: View {
    let points: [HealthHistory.Point]
    let cleanDates: [Date]
    let color: Color

    var body: some View {
        if let first = points.first, let last = points.last {
            VStack(spacing: 4) {
                Canvas { context, size in
                    let span = last.date.timeIntervalSince(first.date)
                    func position(date: Date, score: Double) -> CGPoint {
                        CGPoint(x: 3 + date.timeIntervalSince(first.date) / span * max(0, size.width - 6),
                                y: 3 + (1 - score / 100) * max(0, size.height - 6))
                    }
                    var line = Path()
                    for point in points {
                        let location = position(date: point.date, score: Double(point.score))
                        if point == first { line.move(to: location) }
                        else { line.addLine(to: location) }
                    }
                    context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    for marker in HealthHistory.cleanMarkers(points, dates: cleanDates, calendar: .current) {
                        let location = position(date: marker.date, score: marker.score)
                        context.fill(Path(ellipseIn: CGRect(x: location.x - 2.5, y: location.y - 2.5, width: 5, height: 5)),
                                     with: .color(color))
                    }
                }
                .frame(height: 38)
                .accessibilityLabel("Health history")

                HStack {
                    Text(first.date, format: .dateTime.month(.abbreviated).day())
                    Spacer()
                    Text(last.date, format: .dateTime.month(.abbreviated).day())
                }
                .font(.system(size: 9.5))
                .foregroundStyle(.white.opacity(0.45))
            }
            .frame(height: 56)
        }
    }
}

/// The "what you can do about it" half of the health card. Ranked worst-first, and honest
/// when there is nothing left worth doing.
private struct HealthAdvice: View {
    let improvements: [HealthFactor]

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 7) {
                Image(systemName: "lightbulb.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(Color(hex: 0xFFC24B))
                Text(improvements.isEmpty ? "Nothing to do" : "How to improve")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer(minLength: 0)
            }

            if improvements.isEmpty {
                Text("Every reading is where it should be. Check back after a few days of use.")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(improvements) { factor in
                    HStack(alignment: .top, spacing: 8) {
                        // Ties the step back to the row above it, so it is obvious which
                        // reading each suggestion is about.
                        Image(systemName: factor.icon)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.45))
                            .frame(width: 14)
                            .padding(.top, 1.5)

                        Text(factor.fix)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.72))
                            .fixedSize(horizontal: false, vertical: true)

                        Spacer(minLength: 0)
                    }
                }
            }
        }
        .padding(10)
        .background(.white.opacity(0.06))
        .glassCard(9)
    }
}

private struct HealthFactorRow: View {
    let factor: HealthFactor
    var explaining: Bool = false

    private var color: Color {
        switch factor.score {
        case 0.8...:     return Color(hex: 0x39D96B)
        case 0.6..<0.8:  return Color(hex: 0xFFC24B)
        default:         return Color(hex: 0xFF6B6B)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 10) {
                Image(systemName: factor.icon)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(width: 18)

                Text(factor.name)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.85))

                Spacer(minLength: 8)

                Text(factor.reading)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)

                // A short bar reads faster than a second number.
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.13))
                    Capsule().fill(color).frame(width: max(3, 44 * factor.score))
                }
                .frame(width: 44, height: 5)
            }

            if explaining, !factor.explanation.isEmpty {
                Text(factor.explanation)
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.58))
                    .fixedSize(horizontal: false, vertical: true)
                    // Lines up under the label rather than the icon, so the block reads as
                    // belonging to the row above it.
                    .padding(.leading, 28)
                    .padding(.trailing, 4)
            }
        }
    }
}

private struct StorageClearedCard: View {
    @Environment(AppModel.self) private var model

    private let palette: [Color] = [Color(hex: 0x39D96B), Color(hex: 0x35D6DE), Color(hex: 0x4FA3FF)]

    var body: some View {
        Card(title: "Verified Space Freed", icon: "chart.bar.fill") {
            let breakdown = model.activity.byKind()
            let total = model.activity.lifetimeBytes

            VStack(alignment: .leading, spacing: 14) {
                Text(total > 0 ? formatBytes(total) : "Nothing yet")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)

                if total > 0 {
                    Text(model.activity.thisMonthBytes > 0
                         ? "\(formatBytes(model.activity.thisMonthBytes)) this month"
                         : "Nothing cleared yet this month")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                }

                if total > 0 {
                    // Single stacked bar — the proportions matter more than exact values.
                    GeometryReader { geo in
                        HStack(spacing: 2) {
                            ForEach(Array(breakdown.enumerated()), id: \.offset) { index, entry in
                                Capsule()
                                    .fill(palette[index % palette.count])
                                    .frame(width: max(3, geo.size.width * Double(entry.bytes) / Double(total)))
                            }
                        }
                    }
                    .frame(height: 8)

                    VStack(spacing: 7) {
                        ForEach(Array(breakdown.enumerated()), id: \.offset) { index, entry in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(palette[index % palette.count])
                                    .frame(width: 7, height: 7)
                                Text(entry.kind)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.white.opacity(0.8))
                                Spacer()
                                Text(formatBytes(entry.bytes))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(.white)
                                    .monospacedDigit()
                            }
                        }
                    }
                } else {
                    Text("Run a scan and clean something. It will show up here.")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer(minLength: 0)
                }
            }
        }
    }
}

private struct MemoryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Memory Watch", icon: "memorychip.fill") {
            @Bindable var memory = model.memory
            let used = model.stats.memoryUsed
            let total = model.stats.memoryTotal
            let fraction = total > 0 ? Double(used) / Double(total) : 0

            VStack(alignment: .leading, spacing: 13) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formatBytes(used))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                    Text("of \(formatBytes(total)) in use")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.6))
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.13))
                        Capsule()
                            .fill(fraction > 0.85 ? Color(hex: 0xFF6B6B) : model.section.accent)
                            .frame(width: max(4, geo.size.width * fraction))
                    }
                }
                .frame(height: 7)

                ForEach(model.memory.hogs.prefix(3)) { hog in
                    HStack(spacing: 9) {
                        if let url = hog.bundleURL {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 17, height: 17)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hog.name)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                            if let growth = hog.growth {
                                Text(growth.detail)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.white.opacity(0.6))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Text(formatBytes(hog.bytes))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.7))
                            .monospacedDigit()
                        Button {
                            model.memory.quit(hog)
                        } label: {
                            Text("Quit")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(Capsule().fill(.white.opacity(0.16)))
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().overlay(.white.opacity(0.10))

                Toggle(isOn: $memory.suggestsWhenLow) {
                    Text("When memory runs short, suggest quitting an app I'm not using")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.switch)
                .tint(model.section.accent)

                Toggle(isOn: $memory.suggestsBrowsers) {
                    Text("Include browsers")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.switch)
                .tint(model.section.accent)
                .padding(.leading, 18)
                .disabled(!model.memory.suggestsWhenLow)
                .opacity(model.memory.suggestsWhenLow ? 1 : 0.4)

                Toggle(isOn: $memory.enabled) {
                    Text("Warn me when an app passes")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.85))
                }
                .toggleStyle(.switch)
                .tint(model.section.accent)

                Picker("", selection: $memory.thresholdGB) {
                    ForEach([2, 3, 4, 6, 8, 12], id: \.self) { gb in
                        Text("\(gb) GB").tag(gb)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(!model.memory.enabled)
                .opacity(model.memory.enabled ? 1 : 0.4)

                // Anything muted from a warning is listed here, so "always ignore" is never a
                // decision the user cannot find again and undo.
                let ignored = model.memory.ignoredApps
                if !ignored.isEmpty {
                    Divider().overlay(.white.opacity(0.10))

                    Text("IGNORED")
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(1)
                        .foregroundStyle(.white.opacity(0.4))

                    ForEach(ignored, id: \.name) { entry in
                        HStack(spacing: 8) {
                            Image(systemName: "bell.slash.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(.white.opacity(0.45))
                            Text(entry.name)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.white.opacity(0.8))
                                .lineLimit(1)
                            Text(model.memory.snoozeDescription(entry.until))
                                .font(.system(size: 11))
                                .foregroundStyle(.white.opacity(0.45))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            Button {
                                model.memory.clearSnooze(entry.name)
                            } label: {
                                Text("Unignore")
                                    .font(.system(size: 11, weight: .semibold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 9).padding(.vertical, 3)
                                    .background(Capsule().fill(.white.opacity(0.16)))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct TimeSavedCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Total Time Saved", icon: "clock.fill") {
            let saved = model.activity.timeSaved

            VStack(alignment: .leading, spacing: 11) {
                Text(saved > 0 ? ActivityStore.formatDuration(saved) : "None yet")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)

                Text(saved > 0
                     ? "Compared with hunting down and checking every one of these files by hand."
                     : "Clean something and this starts counting.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
                    .fixedSize(horizontal: false, vertical: true)

                if model.activity.lifetimeBytes > 0 {
                    Divider().overlay(.white.opacity(0.10))
                    MonthComparison()
                }
                Spacer(minLength: 0)
            }
        }
    }
}

/// "How is this month going" — the comparison CleanMyMac leads with.
private struct MonthComparison: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let now = model.activity.thisMonthBytes
        let before = model.activity.lastMonthBytes
        let up = now >= before

        HStack(spacing: 9) {
            Image(systemName: up ? "arrow.up.right" : "arrow.down.right")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(up ? Color(hex: 0x39D96B) : Color(hex: 0xFFC24B))

            if before == 0 && now == 0 {
                Text("Nothing cleaned this month or last.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            } else if before == 0 {
                Text("\(formatBytes(now)) this month, your first cleanup.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Text("\(formatBytes(now)) this month vs \(formatBytes(before)) last.")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.75))
            }
            Spacer()
        }
    }
}

private struct RecommendationsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = Recommendations.current(for: model)

        Card(title: "Recommendations", icon: "lightbulb.fill") {
            if items.isEmpty {
                HStack(spacing: 9) {
                    Image(systemName: "checkmark.seal.fill")
                        .foregroundStyle(Color(hex: 0x39D96B))
                    Text("Nothing needs your attention right now.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.white.opacity(0.7))
                }
            }

            VStack(spacing: 9) {
                ForEach(items) { item in
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .fill(item.tint.opacity(0.22))
                                .frame(width: 34, height: 34)
                            Image(systemName: item.icon)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(item.tint)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(.white)
                            Text(item.detail)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.white.opacity(0.6))
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        Spacer(minLength: 10)

                        Button {
                            item.action(model)
                        } label: {
                            Text(item.actionLabel)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14).padding(.vertical, 7)
                                .background(Capsule().fill(item.tint.opacity(0.85)))
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(11)
                    .background(.white.opacity(0.05))
                    .glassCard(11)
                }
            }
        }
    }
}

/// The one setting that changes how destructive every other feature is, so it says plainly
/// what it costs rather than sitting as a bare switch.
private struct RemovalCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        Card(title: "Preferences", icon: "slider.horizontal.3") {
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(
                    get: { Sound.enabled },
                    set: { Sound.enabled = $0 }
                )) {
                    Text("Play a sound when a scan starts and finishes")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .toggleStyle(.switch)
                .tint(model.section.accent)

                Divider().overlay(.white.opacity(0.10))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Low-storage alert")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                    Picker("Low-storage alert", selection: $model.lowStorageLimitGB) {
                        Text("Off").tag(0)
                        ForEach([10, 20, 40], id: \.self) { gb in
                            Text("\(gb) GB").tag(gb)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.segmented)
                }

                Divider().overlay(.white.opacity(0.10))

                Toggle(isOn: $model.deletePermanently) {
                    Text("Delete permanently instead of moving to the Trash")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.9))
                }
                .toggleStyle(.switch)
                .tint(model.deletePermanently ? Color(hex: 0xFF6B6B) : model.section.accent)

                if model.deletePermanently {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(Color(hex: 0xFF6B6B))
                        Text("Nothing Sweep removes can be recovered. The Trash is the only safety net the app has, and this turns it off.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.7))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else {
                    Text("Everything goes to the Trash, so you can put it back until you empty it. Emptying the Trash itself is always permanent.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.55))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct RecentActivityCard: View {
    @Environment(AppModel.self) private var model
    @State private var showingHistory = false

    var body: some View {
        Card(title: "Recent Cleans", icon: "clock.arrow.circlepath", accessory: AnyView(
            Button("View History") { showingHistory = true }.buttonStyle(.plain).foregroundStyle(model.section.accent)
        )) {
            let records = Array(model.activity.records.prefix(8))
            Color.clear.frame(height: 0).sheet(isPresented: $showingHistory) { CleanupHistoryView() }

            if records.isEmpty {
                Text("Nothing yet. Anything you clean will be listed here with the date and how much it saved.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.white.opacity(0.55))
                Spacer(minLength: 0)
            }

            VStack(spacing: 0) {
                ForEach(records) { record in
                    HStack(spacing: 12) {
                        Text(record.kind)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.9))
                            .frame(width: 110, alignment: .leading)

                        Text("\(record.items) item\(record.items == 1 ? "" : "s")")
                            .font(.system(size: 12))
                            .foregroundStyle(.white.opacity(0.5))

                        Spacer()

                        Text(record.date.formatted(date: .abbreviated, time: .shortened))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.white.opacity(0.45))

                        Text(record.reclaimedBytes.map { formatBytes($0) + " freed" } ?? "Legacy")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 82, alignment: .trailing)
                            .monospacedDigit()
                    }
                    .padding(.vertical, 9)

                    if record.id != records.last?.id {
                        Divider().overlay(.white.opacity(0.07))
                    }
                }
            }
        }
    }
}
