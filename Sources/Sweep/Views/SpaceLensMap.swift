import SwiftUI
import AppKit

/// Space Lens as a map: every item in the folder drawn at a size proportional to the space
/// it takes, so the big things are obvious before reading a single number. Click a block to
/// see what it is; double-click a folder to go into it, the same as Finder.
struct SpaceLensView: View {
    @Environment(AppModel.self) private var model
    /// Not remembered: Space Lens always opens on the map. Switching to the list, or the
    /// "smaller items" block that switches for you, lasts until you leave.
    @State private var mode = Mode.map
    @State private var focused: URL?

    enum Mode: String { case map, list }

    /// Defaults to the biggest item, so the inspector is never an empty box.
    private var focusedNode: SpaceNode? {
        model.spaceNodes.first { $0.url == focused } ?? model.spaceNodes.first
    }

    var body: some View {
        VStack(spacing: 14) {
            SpaceLensToolbar(mode: $mode)

            if model.spaceLoading == nil,
               model.spacePath.last?.standardizedFileURL == FileUtils.home.standardizedFileURL,
               let timeline = model.spaceTimeline {
                SpaceGrowthRow(timeline: timeline)
                    .padding(.horizontal, 30)
            }

            switch mode {
            case .list:
                SpaceLensList()
            case .map:
                HStack(alignment: .top, spacing: 16) {
                    Group {
                        if let loading = model.spaceLoading {
                            FolderLoading(tick: loading)
                        } else if model.spaceNodes.isEmpty {
                            EmptyResult(text: "This folder is empty", icon: "folder")
                                .frame(maxHeight: .infinity).glassCard(16)
                        } else {
                            Treemap(nodes: model.spaceNodes, focused: $focused) { mode = .list }
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                    SpaceInspector(node: model.spaceLoading == nil ? focusedNode : nil)
                        .frame(width: 290)
                        .frame(maxHeight: .infinity, alignment: .top)
                }
                .padding(.horizontal, 30)
                .padding(.bottom, 14)
            }
        }
        .onChange(of: model.spacePath) { focused = nil }
    }
}

private struct SpaceGrowthRow: View {
    @Environment(AppModel.self) private var model
    let timeline: SpaceGrowth.Timeline
    @State private var showingTimeline = false

    var body: some View {
        HStack(spacing: 9) {
            Button("Timeline") { showingTimeline = true }.buttonStyle(GlassButton())
            if let growth = timeline.weekly ?? timeline.changes.first, !growth.folders.isEmpty {
                growthLinks(growth)
            } else {
                Text(timeline.changes.isEmpty ? "Scan again to compare folder sizes." : "No major folder growth since the last scan.")
                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.75))
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.vertical, 8).glassCard(15)
        .sheet(isPresented: $showingTimeline) {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    Text("Folder growth").font(.title2.bold())
                    Spacer()
                    Button("Done") { showingTimeline = false }.buttonStyle(GlassButton()).keyboardShortcut(.cancelAction)
                }
                Text("Each scan is compared with today’s results. Shows up to four folders that grew by at least 500 MB.")
                    .font(.callout).foregroundStyle(.white.opacity(0.75))
                if timeline.changes.isEmpty { Text("Your first scan is saved. Scan again to see changes.") }
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(timeline.changes, id: \.since) { change in
                            VStack(alignment: .leading, spacing: 8) {
                                Text(change.since.formatted(date: .abbreviated, time: .shortened)).bold()
                                if change.folders.isEmpty { Text("No major growth").foregroundStyle(.secondary) }
                                ForEach(change.folders) { folder in
                                    Button {
                                        showingTimeline = false
                                        model.descend(to: folder.url)
                                    } label: {
                                        HStack {
                                            Text(FileUtils.displayPath(folder.url)).lineLimit(1).truncationMode(.middle)
                                            Spacer()
                                            Text("+" + formatBytes(folder.growth)).monospacedDigit()
                                        }
                                    }.buttonStyle(.plain)
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading).padding(14).glassCard()
                        }
                    }
                }
            }.foregroundStyle(.white).padding(24).frame(width: 630, height: 470)
                .background(BackgroundGradient(section: model.section))
        }
    }

    private func growthLinks(_ growth: SpaceGrowth.Comparison) -> some View {
        HStack(spacing: 9) {
            Image(systemName: "chart.line.uptrend.xyaxis")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(model.section.accent)
            Text("Since \(growth.since.formatted(.dateTime.month(.abbreviated).day())):")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.white.opacity(0.65))
                .fixedSize()
            ForEach(growth.folders) { folder in
                Button {
                    model.descend(to: folder.url)
                } label: {
                    Text("\(folder.url.lastPathComponent) +\(formatBytes(folder.growth))")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.vertical, 5)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(folder.path)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Toolbar

private struct SpaceLensToolbar: View {
    @Environment(AppModel.self) private var model
    @Binding var mode: SpaceLensView.Mode

    var body: some View {
        HStack(spacing: 8) {
            if model.spacePath.count > 1 {
                Button {
                    model.ascend(to: model.spacePath.count - 2)
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .glassPill()
                }
                .buttonStyle(.plain)
                .help("Up one folder")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(Array(model.spacePath.enumerated()), id: \.offset) { index, url in
                        let isLast = index == model.spacePath.count - 1
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .bold))
                                .foregroundStyle(.white.opacity(0.3))
                        }
                        Button {
                            model.ascend(to: index)
                        } label: {
                            Text(name(of: url))
                                .font(.system(size: 12, weight: isLast ? .semibold : .medium))
                                .foregroundStyle(.white.opacity(isLast ? 1 : 0.65))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 6)
                                .glassPill()
                        }
                        .buttonStyle(.plain)
                        .disabled(isLast)
                    }
                }
            }

            Spacer(minLength: 12)

            Picker("", selection: $mode) {
                Image(systemName: "square.grid.3x3.square").tag(SpaceLensView.Mode.map)
                Image(systemName: "list.bullet").tag(SpaceLensView.Mode.list)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 92)
            .help("Map or list")
        }
        .padding(.horizontal, 30)
    }

    private func name(of url: URL) -> String {
        url.standardizedFileURL == FileUtils.home.standardizedFileURL ? "Home" : url.lastPathComponent
    }
}

// MARK: - Map

private struct Treemap: View {
    @Environment(AppModel.self) private var model
    let nodes: [SpaceNode]
    @Binding var focused: URL?
    var showList: () -> Void
    @State private var hovered: URL?

    /// Every block has to be big enough to carry its name and size and be an easy target.
    /// Anything that would come out smaller is pooled into one block that opens the list.
    private static let minimumBlock: CGFloat = 120 * 68
    private static let maximumBlocks = 14

    var body: some View {
        GeometryReader { geo in
            let area = max(1, geo.size.width * geo.size.height)
            let total = Double(nodes.reduce(Int64(0)) { $0 + $1.size })
            let shown = Self.blocks(from: nodes, total: total, area: area)
            let rest = nodes.dropFirst(shown.count)
            let restSize = rest.reduce(Int64(0)) { $0 + $1.size }
            // The pooled block is a doorway to the list rather than a measurement, so it is
            // drawn at least big enough to read and hit even when its true share is tiny.
            let restValue = max(Double(restSize), total * Double(Self.minimumBlock * 1.4 / area))
            let values = shown.map { Double($0.size) } + (rest.isEmpty ? [] : [restValue])
            let rects = Squarify.layout(values, in: CGRect(origin: .zero, size: geo.size))

            ZStack(alignment: .topLeading) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, node in
                    let rect = rects[index].insetBy(dx: 2, dy: 2)
                    MapTile(node: node,
                            share: total > 0 ? Double(node.size) / total : 0,
                            rank: index,
                            isFocused: (focused ?? nodes.first?.url) == node.url,
                            isHovered: hovered == node.url,
                            isMarked: node.selected || model.spaceMarkedAncestor(of: node.url) != nil)
                        .frame(width: max(0, rect.width), height: max(0, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                        .onHover { inside in
                            if inside { hovered = node.url } else if hovered == node.url { hovered = nil }
                        }
                        .onTapGesture {
                            // Reading the click count off the event keeps a single click
                            // instant; a separate double-tap gesture delays every single one.
                            if NSApp.currentEvent?.clickCount == 2, node.isDirectory {
                                model.descend(into: node)
                            } else {
                                focused = node.url
                            }
                        }
                        .help(node.isDirectory ? "\(node.name) — double-click to open" : node.name)
                }

                if restSize > 0, let last = rects.last {
                    let rect = last.insetBy(dx: 2, dy: 2)
                    OtherTile(count: rest.count, size: restSize)
                        .frame(width: max(0, rect.width), height: max(0, rect.height))
                        .offset(x: rect.minX, y: rect.minY)
                        .onTapGesture(perform: showList)
                        .help("Show everything as a list")
                }
            }
        }
        .animation(.spring(response: 0.45, dampingFraction: 0.86), value: nodes.map(\.id))
        .animation(.easeOut(duration: 0.12), value: hovered)
    }
}

extension Treemap {
    /// The leading items that each earn a readable block, given what the pooled block needs.
    static func blocks(from nodes: [SpaceNode], total: Double, area: CGFloat) -> [SpaceNode] {
        guard total > 0 else { return [] }
        // Leave room for the pooled block whenever anything is left out.
        let usable = Double(area) - Double(minimumBlock) * 1.4
        var shown: [SpaceNode] = []
        for node in nodes.prefix(maximumBlocks) {
            let blockArea = Double(node.size) / total * usable
            guard blockArea >= Double(minimumBlock) else { break }
            shown.append(node)
        }
        // A folder with only a few items has nothing worth pooling.
        if nodes.count <= 3 { return nodes }
        return shown
    }
}

private struct MapTile: View {
    @Environment(AppModel.self) private var model
    let node: SpaceNode
    let share: Double
    let rank: Int
    let isFocused: Bool
    let isHovered: Bool
    let isMarked: Bool

    private var isApp: Bool { node.url.pathExtension.localizedCaseInsensitiveCompare("app") == .orderedSame }
    private var isProtected: Bool { SafetyList.isProtected(node.url) }

    /// Folders carry the section colour; apps borrow the Applications colour so they read as
    /// a different kind of thing; loose files are a quieter version of the folder colour.
    private var base: Color {
        if isApp { return Section.applications.accent }
        return model.section.accent
    }

    /// Bigger items sit more saturated, so the eye goes to them first.
    private var strength: Double {
        let ranked = max(0.42, 0.9 - Double(rank) * 0.035)
        return node.isDirectory || isApp ? ranked : ranked * 0.62
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let radius = min(12, min(w, h) / 3.5)
            let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)

            ZStack(alignment: .topLeading) {
                shape.fill(LinearGradient(colors: [base.opacity(strength), base.opacity(strength * 0.72)],
                                          startPoint: .top, endPoint: .bottom))
                // A soft highlight across the top edge, the way light sits on glass.
                shape.fill(LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0)],
                                          startPoint: .top, endPoint: .center))
                if isMarked {
                    shape.fill(Color(hex: 0xFF5F6D).opacity(0.42))
                }
                if isHovered && !isFocused {
                    shape.fill(.white.opacity(0.10))
                }

                label(width: w, height: h)
                    .padding(.horizontal, min(10, w / 8))
                    .padding(.vertical, min(9, h / 6))

                if (isMarked || isProtected) && w > 34 && h > 30 {
                    Image(systemName: isMarked ? "trash.fill" : "lock.fill")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.9))
                        .padding(6)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .overlay(shape.stroke(.white.opacity(isFocused ? 0.95 : 0.16), lineWidth: isFocused ? 2 : 1))
            .contentShape(shape)
        }
    }

    @ViewBuilder
    private func label(width w: CGFloat, height h: CGFloat) -> some View {
        if w > 70 && h > 40 {
            VStack(alignment: .leading, spacing: 2) {
                if w > 130 && h > 92 {
                    Image(systemName: isApp ? "app.fill" : (node.isDirectory ? "folder.fill" : "doc.fill"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.85))
                        .padding(.bottom, 4)
                }
                Text(node.name)
                    .font(.system(size: w > 180 ? 13.5 : 12, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(h > 80 ? 2 : 1)
                    .truncationMode(.middle)
                Text((node.isDirectory ? "≈ " : "") + formatBytes(node.size) + (w > 150 ? " · \(percent)" : ""))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.78))
                    .monospacedDigit()
                    .lineLimit(1)
            }
        } else if w > 46 && h > 22 {
            Text((node.isDirectory ? "≈ " : "") + formatBytes(node.size))
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    private var percent: String {
        share >= 0.01 ? "\(Int((share * 100).rounded()))%" : "<1%"
    }
}

private struct OtherTile: View {
    let count: Int
    let size: Int64

    var body: some View {
        GeometryReader { geo in
            let shape = RoundedRectangle(cornerRadius: min(12, min(geo.size.width, geo.size.height) / 3.5),
                                         style: .continuous)
            ZStack(alignment: .topLeading) {
                shape.fill(.white.opacity(0.07))
                shape.strokeBorder(.white.opacity(0.22), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                if geo.size.width > 84 && geo.size.height > 40 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(count == 1 ? "1 smaller item" : "\(count) smaller items")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(.white.opacity(0.85))
                        Text(formatBytes(size))
                            .font(.system(size: 11))
                            .foregroundStyle(.white.opacity(0.6))
                    }
                    .padding(9)
                }
            }
            .contentShape(shape)
        }
    }
}

struct FolderLoading: View {
    @Environment(AppModel.self) private var model
    let tick: ScanTick

    var body: some View {
        VStack(spacing: 14) {
            Text(tick.label)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .transaction { $0.animation = nil }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.15))
                GeometryReader { geo in
                    Capsule()
                        .fill(model.section.accent)
                        .frame(width: max(6, geo.size.width * max(0, tick.fraction)))
                        .animation(.easeInOut(duration: 0.3), value: tick.fraction)
                }
            }
            .frame(width: 220, height: 6)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassCard(16)
    }
}

// MARK: - Inspector

private struct SpaceInspector: View {
    @Environment(AppModel.self) private var model
    let node: SpaceNode?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let node {
                content(for: node)
            } else {
                Spacer().frame(height: 120)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassCard(18)
    }

    @ViewBuilder
    private func content(for node: SpaceNode) -> some View {
        let isApp = node.url.pathExtension.localizedCaseInsensitiveCompare("app") == .orderedSame
        let explanation = FileExplainer.explain(node.url, permanent: model.deletePermanently)
        let folderTotal = model.spaceNodes.reduce(Int64(0)) { $0 + $1.size }
        let share = folderTotal > 0 ? Double(node.size) / Double(folderTotal) : 0
        let insideMarked = model.spaceMarkedAncestor(of: node.url)
        let protected = SafetyList.isProtected(node.url)

        HStack(alignment: .top, spacing: 12) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: node.url.path))
                .resizable()
                .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 3) {
                Text(node.name)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .truncationMode(.middle)
                Text(explanation.title)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.55))
                    .lineLimit(1)
            }
        }

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text((node.isDirectory ? "≈ " : "") + formatBytes(node.size))
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(.white)
                    .monospacedDigit()
                Spacer()
                Text(share >= 0.01 ? "\(Int((share * 100).rounded()))% of folder" : "<1% of folder")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.55))
            }
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.13))
                GeometryReader { geo in
                    Capsule().fill(model.section.accent)
                        .frame(width: max(4, geo.size.width * share))
                }
            }
            .frame(height: 5)
        }

        VStack(alignment: .leading, spacing: 6) {
            Text(explanation.summary)
                .font(.system(size: 12))
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Circle().fill(riskColor(explanation.risk)).frame(width: 6, height: 6)
                Text(explanation.risk.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }

        VStack(spacing: 8) {
            if node.isDirectory && !isApp {
                InspectorButton(title: "Open", icon: "arrow.down.right.circle.fill", prominent: true) {
                    model.descend(into: node)
                }
            }
            if isApp {
                InspectorButton(title: "Uninstall…", icon: "trash.slash.fill", prominent: true) {
                    model.openUninstaller(for: node.url)
                }
            }
            InspectorButton(title: "Show in Finder", icon: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([node.url])
            }

            if protected {
                note("Sweep won't remove this: " + (SafetyList.protectionReason(for: node.url) ?? "protected"), icon: "lock.fill")
            } else if insideMarked != nil {
                note("Already covered: the folder it is in is marked.", icon: "checkmark.circle")
            } else if !isApp {
                InspectorButton(title: node.selected ? "Unmark" : "Mark for removal",
                                icon: node.selected ? "arrow.uturn.backward" : "trash",
                                destructive: !node.selected,
                                marked: node.selected) {
                    model.toggleSpaceNode(node.id)
                }
            }
        }
    }

    private func note(_ text: String, icon: String) -> some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: icon).font(.system(size: 10.5))
            Text(text).font(.system(size: 11.5)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(.white.opacity(0.55))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 2)
    }

    private func riskColor(_ risk: FileExplainer.Risk) -> Color {
        switch risk {
        case .safe:     return Color(hex: 0x39D96B)
        case .rebuilds: return Color(hex: 0x4FA3FF)
        case .caution:  return Color(hex: 0xFFC24B)
        }
    }
}

private struct InspectorButton: View {
    @Environment(AppModel.self) private var model
    let title: String
    let icon: String
    var prominent = false
    var destructive = false
    var marked = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(.white.opacity(prominent || marked ? 1 : 0.85))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .glassPill(fill)
        }
        .buttonStyle(.plain)
    }

    private var fill: Color? {
        if marked { return Color(hex: 0xFF5F6D) }
        if prominent { return model.section.accent }
        if destructive { return Color(hex: 0xFF5F6D).opacity(0.35) }
        return nil
    }
}

// MARK: - Layout

/// Squarified treemap (Bruls, Huizing and van Wijk): lays values out as rectangles whose
/// areas are proportional to them, keeping each as close to square as possible so labels
/// fit and sizes compare at a glance. Expects values sorted largest first.
enum Squarify {
    static func layout(_ values: [Double], in rect: CGRect) -> [CGRect] {
        var result = [CGRect](repeating: .zero, count: values.count)
        let total = values.reduce(0, +)
        guard total > 0, rect.width > 1, rect.height > 1 else { return result }

        let scale = Double(rect.width * rect.height) / total
        let areas = values.map { max(0, $0) * scale }
        var remaining = rect
        var start = 0

        while start < areas.count {
            let side = Double(min(remaining.width, remaining.height))
            guard side > 0 else { break }
            var end = start + 1
            var best = worst(areas[start..<end], side: side)
            while end < areas.count {
                let next = worst(areas[start...end], side: side)
                if next > best { break }
                best = next
                end += 1
            }

            let rowArea = areas[start..<end].reduce(0, +)
            if remaining.width >= remaining.height {
                let width = rowArea / Double(remaining.height)
                var y = Double(remaining.minY)
                for index in start..<end {
                    let height = width > 0 ? areas[index] / width : 0
                    result[index] = CGRect(x: Double(remaining.minX), y: y, width: width, height: height)
                    y += height
                }
                remaining = CGRect(x: remaining.minX + width, y: remaining.minY,
                                   width: max(0, remaining.width - width), height: remaining.height)
            } else {
                let height = rowArea / Double(remaining.width)
                var x = Double(remaining.minX)
                for index in start..<end {
                    let width = height > 0 ? areas[index] / height : 0
                    result[index] = CGRect(x: x, y: Double(remaining.minY), width: width, height: height)
                    x += width
                }
                remaining = CGRect(x: remaining.minX, y: remaining.minY + height,
                                   width: remaining.width, height: max(0, remaining.height - height))
            }
            start = end
        }
        return result
    }

    /// The worst aspect ratio in a row laid along a side of the given length.
    private static func worst(_ row: ArraySlice<Double>, side: Double) -> Double {
        let sum = row.reduce(0, +)
        guard sum > 0, let largest = row.max(), let smallest = row.min(), smallest > 0 else { return .infinity }
        let s2 = sum * sum, w2 = side * side
        return max(w2 * largest / s2, s2 / (w2 * smallest))
    }
}
