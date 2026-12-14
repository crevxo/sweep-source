import SwiftUI
import ImageIO
import QuickLookUI

struct DuplicateCompareView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var groupID: UUID
    @State private var left: UUID?
    @State private var right: UUID?
    private var group: ScanGroup? { model.currentGroups.first { $0.id == groupID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(group?.duplicateKind?.rawValue ?? "Compare files").font(.system(size: 26, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(GlassButton()).keyboardShortcut(.cancelAction)
            }
            Text(group?.duplicateKind == .exact
                 ? "These files matched byte for byte when scanned. Choose which copies to remove."
                 : "These pictures look similar, but may contain different details or edits. Nothing is selected automatically.")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
            if let group {
                HStack(alignment: .top, spacing: 16) {
                    column(selection: $left, items: group.items)
                    column(selection: $right, items: group.items)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(26).foregroundStyle(.white)
        .frame(width: 860, height: 620)
        .background(BackgroundGradient(section: model.section))
        .onAppear { left = group?.items.first?.id; right = group?.items.dropFirst().first?.id }
    }

    @ViewBuilder private func column(selection: Binding<UUID?>, items: [ScanItem]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("File", selection: selection) {
                ForEach(items) { item in Text(item.name).tag(Optional(item.id)) }
            }.labelsHidden()
            if let item = items.first(where: { $0.id == selection.wrappedValue }) {
                FileComparisonPreview(url: item.url, bytes: item.size)
                Toggle("Select for removal", isOn: Binding(get: { item.selected }, set: { _ in model.toggleItem(groupID, item.id) }))
                    .toggleStyle(GlassCheckboxToggle())
            }
        }
        .padding(16).frame(maxWidth: .infinity, alignment: .topLeading).glassCard(15)
    }
}

private struct FileComparisonPreview: View {
    var url: URL
    var bytes: Int64
    @State private var thumbnail: NSImage?
    @State private var dimensions: String = ""
    @State private var modified: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ZStack {
                RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.15))
                if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit().padding(6) }
                else { NativeFilePreview(url: url) }
            }.frame(height: 245)
            Text(formatBytes(bytes) + (dimensions.isEmpty ? "" : " · " + dimensions)).font(.system(size: 12, weight: .medium))
            Text(modified).font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
            Text(FileUtils.displayPath(url)).font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.white.opacity(0.5)).lineLimit(2).textSelection(.enabled)
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                .buttonStyle(GlassButton())
        }
        .task(id: url) {
            thumbnail = nil; dimensions = ""; modified = ""
            let file = url
            let details = await Task.detached(priority: .userInitiated) { () -> (Data?, String, String) in
                let date = FileUtils.lastModified(file)?.formatted(date: .abbreviated, time: .shortened) ?? "Date unavailable"
                guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return (nil, "", date) }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
                let width = properties?[kCGImagePropertyPixelWidth] as? Int ?? 0
                let height = properties?[kCGImagePropertyPixelHeight] as? Int ?? 0
                let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 900]
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return (nil, "", date) }
                return (NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]), "\(width) × \(height)", date)
            }.value
            guard !Task.isCancelled else { return }
            thumbnail = details.0.flatMap(NSImage.init(data:)); dimensions = details.1; modified = details.2
        }
    }
}

private struct NativeFilePreview: NSViewRepresentable {
    var url: URL
    func makeNSView(context: Context) -> QLPreviewView {
        let view = QLPreviewView(frame: .zero, style: .normal)!
        view.autostarts = false
        view.previewItem = url as NSURL
        return view
    }
    func updateNSView(_ view: QLPreviewView, context: Context) { view.previewItem = url as NSURL }
    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) { view.close() }
}
