import SwiftUI

struct ActivityView: View {
    @Environment(AppModel.self) private var model

    /// Top to bottom: how the Mac is now, what Sweep has done, then settings.
    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Text("My Activity")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)

                RecommendationsCard()
                MacHealthCard()
                pair(MemoryCard(), StorageOverviewView())
                pair(SpaceFreedCard(), RecentActivityCard())
                SettingsCard()
            }
            .padding(.horizontal, 30)
            .padding(.bottom, 26)
        }
        .padding(.top, model.hasFullDiskAccess ? 46 : 18)
    }

    /// Two cards of equal width, both as tall as the taller one.
    private func pair(_ left: some View, _ right: some View) -> some View {
        HStack(alignment: .top, spacing: 16) {
            left
            right
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Cards

struct Card<Content: View>: View {
    var title: String
    var icon: String
    /// Optional control pinned to the right of the title, for cards that own a mode of
    /// their own rather than just showing readings.
    var accessory: AnyView? = nil
    @ViewBuilder var content: Content

    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Image(systemName: icon)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(model.section.accent)
                Text(title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
                if let accessory {
                    Spacer(minLength: 8)
                    accessory
                }
            }
            // One height with or without a button, so titles line up across a row of cards.
            .frame(height: 26)
            content
        }
        .monospacedDigit()
        .foregroundStyle(.white)
        .padding(20)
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
                        .foregroundStyle(.white.opacity(explaining ? 0.95 : 0.72))
                }
                .buttonStyle(.plain)
                .help(explaining ? "Hide what each reading means" : "What does each reading mean?")
            )
        ) {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 16) {
                        score
                        if HealthHistory.canGraph(model.healthHistory.points) {
                            // Readings are hourly, so the line finishes on the score in the dial above.
                            HealthHistoryGraph(points: model.healthHistory.points + [.init(date: Date(), score: model.health.score)],
                                               cleanDates: model.activity.records.map(\.date), color: color)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                    VStack(spacing: 13) {
                        ForEach(model.health.factors) { factor in
                            HealthFactorRow(factor: factor, explaining: explaining)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                // The readings set the height and the graph fills whatever is left beside them.
                .fixedSize(horizontal: false, vertical: true)

                // The way to raise the score. A Mac with nothing to fix needs no advice.
                if !model.health.improvements.isEmpty {
                    Divider().overlay(.white.opacity(0.10))
                    HealthAdvice(improvements: model.health.improvements)
                }
            }
        }
        .task {
            model.refreshDiskNumbers()
        }
    }

    private var score: some View {
        HStack(spacing: 16) {
            // The dial carries the number; the word carries the meaning.
            ZStack {
                Circle()
                    .stroke(.white.opacity(0.12), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: max(0.02, Double(model.health.score) / 100))
                    .stroke(color, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                Text("\(model.health.score)")
                    .font(.system(size: 26, weight: .bold))
            }
            .frame(width: 80, height: 80)
            .padding(4)

            VStack(alignment: .leading, spacing: 3) {
                Text(model.health.verdict)
                    .font(.system(size: 26, weight: .bold))
                    .foregroundStyle(color)
                Text(model.machineName)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
    }
}

struct HealthHistoryGraph: View {
    let points: [HealthHistory.Point]
    let cleanDates: [Date]
    let color: Color
    /// The reading under the mouse, while dragging or hovering.
    @State var picked: HealthHistory.Point?
    /// Whether this view has hidden the mouse. Hiding is counted by the system, so each hide
    /// needs exactly one unhide or the pointer stays gone.
    @State private var hidingPointer = false

    var body: some View {
        if let first = points.first, let last = points.last {
            let line = HealthHistory.trend(points)
            let range = HealthHistory.scoreRange(line)

            VStack(spacing: 8) {
                GeometryReader { proxy in
                    let size = proxy.size
                    let span = max(1, last.date.timeIntervalSince(first.date))
                    let place = { (date: Date, score: Double) -> CGPoint in
                        CGPoint(x: date.timeIntervalSince(first.date) / span * size.width,
                                y: 2 + (range.upperBound - score) / (range.upperBound - range.lowerBound) * (size.height - 2))
                    }
                    let pick = { (x: CGFloat) in
                        let fraction = min(1, max(0, x / max(1, size.width)))
                        picked = HealthHistory.nearest(line, to: first.date.addingTimeInterval(span * fraction))
                    }
                    let trace = Path { path in path.addLines(line.map { place($0.date, Double($0.score)) }) }

                    ZStack {
                        Path { path in
                            path.addPath(trace)
                            path.addLine(to: CGPoint(x: size.width, y: size.height))
                            path.addLine(to: CGPoint(x: 0, y: size.height))
                            path.closeSubpath()
                        }
                        .fill(color.opacity(0.2))

                        trace.stroke(color, style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))

                        if let picked {
                            let spot = place(picked.date, Double(picked.score))
                            Rectangle()
                                .fill(.white.opacity(0.35))
                                .frame(width: 1, height: size.height)
                                .position(x: spot.x, y: size.height / 2)
                            Circle()
                                .fill(.white)
                                .overlay(Circle().stroke(color, lineWidth: 3))
                                .frame(width: 11, height: 11)
                                .position(spot)
                        }
                    }
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { pick($0.location.x) }
                        .onEnded { _ in if !hidingPointer { picked = nil } })
                    .onContinuousHover { phase in
                        if case .active(let location) = phase {
                            hidePointer(true)
                            pick(location.x)
                        } else {
                            hidePointer(false)
                            picked = nil
                        }
                    }
                }
                .frame(minHeight: 72, maxHeight: .infinity)

                // The reading takes the hint's place, so nothing moves while dragging.
                HStack {
                    Text(first.date, format: .dateTime.month(.abbreviated).day())
                    Spacer()
                    if let picked {
                        (Text("\(picked.score)%").fontWeight(.semibold).foregroundColor(.white)
                            + Text("  " + stamp(picked.date)))
                            .monospacedDigit()
                    }
                    Spacer()
                    Text(last.date, format: .dateTime.month(.abbreviated).day())
                }
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.72))
                .lineLimit(1)
            }
            .onDisappear { hidePointer(false) }
            // Closing or minimizing the window, or switching apps, from the keyboard never reports the mouse leaving.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didMiniaturizeNotification)) { _ in hidePointer(false) }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in hidePointer(false) }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in hidePointer(false) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Health history")
            .accessibilityValue("\(first.score)% on \(stamp(first.date)), \(last.score)% on \(stamp(last.date))")
        }
    }

    private func hidePointer(_ hide: Bool) {
        guard hide != hidingPointer else { return }
        hidingPointer = hide
        if hide { NSCursor.hide() } else { NSCursor.unhide() }
    }

    private func stamp(_ date: Date) -> String {
        let time = date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
        return cleanDates.contains { Calendar.current.isDate($0, inSameDayAs: date) } ? time + ", cleaned that day" : time
    }
}

/// The "what you can do about it" part of the health card, worst reading first.
private struct HealthAdvice: View {
    let improvements: [HealthFactor]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("How to improve")
                .font(.system(size: 13, weight: .semibold))

            ForEach(improvements) { factor in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    // Ties the step back to the reading it is about.
                    Image(systemName: factor.icon)
                        .font(.system(size: 12))
                        .frame(width: 18)
                    Text(factor.fix)
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.white.opacity(0.72))
            }
        }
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
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 10) {
                Image(systemName: factor.icon)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .frame(width: 18)

                Text(factor.name)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize()

                Spacer(minLength: 8)

                Text(factor.reading)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                // A short bar reads faster than a second number.
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.13))
                    Capsule().fill(color).frame(width: max(3, 28 * factor.score))
                }
                .frame(width: 28, height: 5)
            }

            if explaining, !factor.explanation.isEmpty {
                Text(factor.explanation)
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.72))
                    .fixedSize(horizontal: false, vertical: true)
                    // Lines up under the label rather than the icon, so it reads as part of
                    // the row above it.
                    .padding(.leading, 28)
            }
        }
    }
}

private struct SpaceFreedCard: View {
    @Environment(AppModel.self) private var model

    private let palette: [Color] = [Color(hex: 0x39D96B), Color(hex: 0x35D6DE), Color(hex: 0x4FA3FF)]

    var body: some View {
        Card(title: "Space Freed", icon: "chart.bar.fill") {
            let breakdown = model.activity.byKind()
            let total = model.activity.lifetimeBytes

            VStack(alignment: .leading, spacing: 12) {
                Text(total > 0 ? formatBytes(total) : "Nothing yet")
                    .font(.system(size: 34, weight: .bold))
                    .foregroundStyle(.white)

                if total > 0 {
                    Text("\(formatBytes(model.activity.thisMonthBytes)) this month, \(formatBytes(model.activity.lastMonthBytes)) last month")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.72))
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

                    VStack(spacing: 12) {
                        ForEach(Array(breakdown.enumerated()), id: \.offset) { index, entry in
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(palette[index % palette.count])
                                    .frame(width: 7, height: 7)
                                Text(entry.kind)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.8))
                                Spacer()
                                Text(formatBytes(entry.bytes))
                                    .font(.system(size: 13, weight: .medium))
                                    .foregroundStyle(.white)
                                    .monospacedDigit()
                            }
                        }
                    }

                    Divider().overlay(.white.opacity(0.10))
                    HStack {
                        Text("Time saved")
                            .foregroundStyle(.white.opacity(0.8))
                        Spacer()
                        Text(ActivityStore.formatDuration(model.activity.timeSaved))
                            .fontWeight(.medium)
                    }
                    .font(.system(size: 13))
                    .help("Compared with finding and checking these files by hand")
                }
            }
        }
    }
}

private struct MemoryCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Card(title: "Memory", icon: "memorychip.fill") {
            let used = model.stats.memoryUsed
            let total = model.stats.memoryTotal
            let fraction = total > 0 ? Double(used) / Double(total) : 0

            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(formatBytes(used))
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                    Text("of \(formatBytes(total)) in use")
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.72))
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

                ForEach(model.memory.hogs.prefix(4)) { hog in
                    HStack(spacing: 9) {
                        if let url = hog.bundleURL {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                .resizable()
                                .frame(width: 17, height: 17)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(hog.name)
                                .font(.system(size: 13))
                                .foregroundStyle(.white.opacity(0.85))
                                .lineLimit(1)
                            if let growth = hog.growth {
                                Text(growth.detail)
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.72))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer()
                        Text(formatBytes(hog.bytes))
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                            .monospacedDigit()
                        Button {
                            model.memory.quit(hog)
                        } label: {
                            Text("Quit")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .glassPill()
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }
}

private struct RecommendationsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let items = Recommendations.current(for: model)

        if !items.isEmpty {
            Card(title: "Recommendations", icon: "lightbulb.fill") {
                VStack(spacing: 12) {
                    ForEach(items) { item in
                        if item.id != items.first?.id { Divider().overlay(.white.opacity(0.07)) }
                        HStack(spacing: 12) {
                            ZStack {
                                GlassPlate(shape: RoundedRectangle(cornerRadius: 9, style: .continuous),
                                           accent: item.tint.opacity(0.5), scale: 0.18)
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
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.72))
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
                                    .glassPill(item.tint)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
    }
}

private struct SettingsCard: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        @Bindable var memory = model.memory

        Card(title: "Settings", icon: "slider.horizontal.3") {
            HStack(alignment: .top, spacing: 36) {
                column("Alerts") {
                    SettingRow("Low storage") {
                        SettingMenu(title: "Low storage", selection: $model.lowStorageLimitGB, options: [0, 10, 20, 40]) {
                            $0 == 0 ? "Off" : "Below \($0) GB"
                        }
                    }
                    SettingRow("App using a lot of memory") {
                        SettingMenu(title: "App using a lot of memory", selection: memoryLimit, options: [0, 2, 3, 4, 6, 8, 12]) {
                            $0 == 0 ? "Off" : "Over \($0) GB"
                        }
                    }
                    SettingRow("Suggest quitting unused apps", detail: "When memory runs short") {
                        SettingSwitch(title: "Suggest quitting unused apps", isOn: $memory.suggestsWhenLow)
                    }
                    if memory.suggestsWhenLow {
                        SettingRow("Include browsers") {
                            SettingSwitch(title: "Include browsers", isOn: $memory.suggestsBrowsers)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 16) {
                column("Cleaning") {
                    SettingRow("Delete permanently",
                               detail: model.deletePermanently
                                   ? "Nothing Sweep removes can be recovered"
                                   : "Items go to the Trash first",
                               warning: model.deletePermanently) {
                        SettingSwitch(title: "Delete permanently", isOn: $model.deletePermanently,
                                      tint: Color(hex: 0xFF6B6B))
                    }
                    SettingRow("Scan sounds") {
                        SettingSwitch(title: "Scan sounds", isOn: Binding(get: { Sound.enabled }, set: { Sound.enabled = $0 }))
                    }
                }
                // Anything muted from a warning is listed here, so "always ignore" is never a
                // decision the user cannot find again and undo.
                if !memory.ignoredApps.isEmpty {
                    column("Ignored apps") {
                        ForEach(memory.ignoredApps, id: \.name) { entry in
                            SettingRow(entry.name, detail: "Ignored " + memory.snoozeDescription(entry.until)) {
                                Button("Stop ignoring") { memory.clearSnooze(entry.name) }
                                    .buttonStyle(GlassButton())
                            }
                        }
                    }
                }
                }
            }
            .animation(.easeOut(duration: 0.2), value: memory.suggestsWhenLow)
        }
    }

    /// The warning's switch and its limit, as one choice with an Off.
    private var memoryLimit: Binding<Int> {
        Binding(
            get: { model.memory.enabled ? model.memory.thresholdGB : 0 },
            set: { limit in
                if limit > 0 { model.memory.thresholdGB = limit }
                model.memory.enabled = limit > 0
            }
        )
    }

    private func column(_ title: String, @ViewBuilder rows: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
            rows()
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }
}

/// What the setting is on the left, its control on the right. Every row is the same height
/// unless it has more to say.
private struct SettingRow<Control: View>: View {
    let title: String
    var detail: String?
    var warning = false
    let control: Control

    init(_ title: String, detail: String? = nil, warning: Bool = false, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.warning = warning
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.9))
                if let detail {
                    Text(detail)
                        .font(.system(size: 12))
                        .foregroundStyle(warning ? Color(hex: 0xFF9B9B) : .white.opacity(0.65))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            control
        }
        .frame(minHeight: 40)
    }
}

private struct SettingSwitch: View {
    let title: String
    @Binding var isOn: Bool
    var tint = Color(hex: 0x39D96B)

    var body: some View {
        Toggle(title, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(.switch)
            .tint(tint)
    }
}

/// A choice from a short list, shown as the same glass pill as every button.
private struct SettingMenu: View {
    let title: String
    @Binding var selection: Int
    let options: [Int]
    let label: (Int) -> String

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(options, id: \.self) { Text(label($0)).tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 6) {
                Text(label(selection))
                    .font(.system(size: 12, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .glassPill()
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(title)
        .accessibilityValue(label(selection))
    }
}

private struct RecentActivityCard: View {
    @Environment(AppModel.self) private var model
    @State private var showingHistory = false

    var body: some View {
        Card(title: "Recent Cleans", icon: "clock.arrow.circlepath", accessory: AnyView(
            Button("View All") { showingHistory = true }
                .buttonStyle(GlassButton())
        )) {
            let records = Array(model.activity.records.prefix(4))
            Color.clear.frame(height: 0).sheet(isPresented: $showingHistory) { CleanupHistoryView() }

            if records.isEmpty {
                Text("Nothing yet. Anything you clean will be listed here.")
                    .font(.system(size: 13))
                    .foregroundStyle(.white.opacity(0.72))
            }

            VStack(spacing: 0) {
                ForEach(records) { record in
                    if record.id != records.first?.id { Divider().overlay(.white.opacity(0.07)) }
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.kind)
                                .font(.system(size: 13, weight: .medium))
                            Text("\(record.date.formatted(.dateTime.month(.abbreviated).day().hour().minute())) · \(record.items) item\(record.items == 1 ? "" : "s")")
                                .font(.system(size: 12))
                                .foregroundStyle(.white.opacity(0.65))
                        }
                        Spacer(minLength: 8)
                        // Moving to the Trash frees nothing yet, so the size says where it went.
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(record.reclaimedBytes == nil ? "Not recorded" : formatBytes(record.bytes))
                                .font(.system(size: 13, weight: .semibold))
                            if let moved = record.movedBytes, moved > 0 {
                                Text(moved == record.bytes ? "to Trash" : "part to Trash")
                                    .font(.system(size: 12))
                                    .foregroundStyle(.white.opacity(0.65))
                            }
                        }
                    }
                    .lineLimit(1)
                    .padding(.vertical, 8)
                }
            }
        }
    }
}
