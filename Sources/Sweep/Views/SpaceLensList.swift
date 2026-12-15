import SwiftUI

struct SpaceLensList: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 12) {
            ScrollView {
                LazyVStack(spacing: 7) {
                    if let loading = model.spaceLoading {
                        FolderLoading(tick: loading).frame(minHeight: 180)
                    } else if model.spaceNodes.isEmpty {
                        EmptyResult(text: "This folder is empty", icon: "folder")
                    }
                    ForEach(model.spaceNodes) { node in
                        SpaceRow(node: node, biggest: model.spaceNodes.first?.size ?? 1)
                    }
                }
                .glassGroup()
                .padding(.horizontal, 30)
                .padding(.bottom, 18)
            }
        }
    }
}

private struct SpaceRow: View {
    @Environment(AppModel.self) private var model
    let node: SpaceNode
    let biggest: Int64
    @State private var hovering = false
    @State private var explaining = false
    private var isApp: Bool { node.url.pathExtension.localizedCaseInsensitiveCompare("app") == .orderedSame }

    var body: some View {
        HStack(spacing: 13) {
            // Selecting and descending are different intents, so the checkbox is its own control.
            if SafetyList.isProtected(node.url) {
                Image(systemName: "lock.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: 18, height: 18)
                    .help("Sweep won't remove this: " + (SafetyList.protectionReason(for: node.url) ?? "protected"))
            } else {
                Checkbox(state: node.selected ? .on : .off) {
                    model.toggleSpaceNode(node.id)
                }
            }

            Button {
                if isApp { model.openUninstaller(for: node.url) }
                else { model.descend(into: node) }
            } label: {
                HStack(spacing: 13) {
                Image(systemName: isApp ? "app.fill" : (node.isDirectory ? "folder.fill" : "doc.fill"))
                    .font(.system(size: 14))
                    .foregroundStyle(model.section.accent.opacity(0.9))
                    .frame(width: 22)

                Text(node.name)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                Spacer(minLength: 20)

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.10))
                        Capsule()
                            .fill(model.section.accent.opacity(0.75))
                            .frame(width: max(3, geo.size.width * fraction))
                    }
                    .frame(height: 5)
                    .frame(maxHeight: .infinity, alignment: .center)
                }
                .frame(width: 200)

                Text((node.isDirectory ? "≈ " : "") + formatBytes(node.size))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 88, alignment: .trailing)
                    .monospacedDigit()

                Image(systemName: isApp ? "trash.slash" : (node.isDirectory ? "chevron.right" : "arrow.up.forward.app"))
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(.white.opacity(0.35))
                    .frame(width: 16)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(isApp ? "Uninstall this app completely" : "")
            Button { explaining = true } label: { Image(systemName: "questionmark.circle") }
                .buttonStyle(.plain).foregroundStyle(.white.opacity(0.6))
                .popover(isPresented: $explaining) {
                    ExplanationPopover(explanation: FileExplainer.explain(node.url, permanent: model.deletePermanently))
                }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.white.opacity(hovering ? 0.06 : 0))
        .glassCard(12)
        .onHover { hovering = $0 }
        .simultaneousGesture(TapGesture().onEnded {
            if !node.isDirectory && !isApp {
                NSWorkspace.shared.activateFileViewerSelecting([node.url])
            }
        })
    }

    private var fraction: Double {
        guard biggest > 0 else { return 0 }
        return min(1, Double(node.size) / Double(biggest))
    }
}
