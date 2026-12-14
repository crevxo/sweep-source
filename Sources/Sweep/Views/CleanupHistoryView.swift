import SwiftUI

struct CleanupHistoryView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Cleanup History").font(.system(size: 26, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("Restore files still in the Trash. Existing files at the original location are never replaced.")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.65))
            if let message = model.restoreMessage {
                Text(message).font(.system(size: 12)).foregroundStyle(model.section.accent)
            }
            if let error = model.activity.persistenceError {
                Text(error).font(.system(size: 12)).foregroundStyle(.orange)
            }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 12) {
                    if model.activity.isLoading { ProgressView("Loading history…") }
                    else if model.activity.records.isEmpty { Text("Your next cleanup will appear here.") }
                    ForEach(model.activity.records) { record in
                        DisclosureGroup {
                            if let entries = record.entries {
                                if let pages = record.detailPages, pages > 1 {
                                    HStack {
                                        Button("Previous") { Task { await model.activity.loadDetails(record.id, page: (record.loadedPage ?? 0) - 1) } }
                                            .disabled((record.loadedPage ?? 0) == 0)
                                        Text("Page \(1 + (record.loadedPage ?? 0)) of \(pages)")
                                        Button("Next") { Task { await model.activity.loadDetails(record.id, page: (record.loadedPage ?? 0) + 1) } }
                                            .disabled((record.loadedPage ?? 0) + 1 >= pages)
                                    }
                                }
                                ForEach(entries) { entry in
                                    HStack(alignment: .top, spacing: 12) {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(entry.name).font(.system(size: 13, weight: .medium))
                                            Text(FileUtils.displayPath(URL(fileURLWithPath: entry.originalPath)))
                                                .font(.system(size: 10, design: .monospaced)).foregroundStyle(.white.opacity(0.5))
                                                .lineLimit(2).textSelection(.enabled)
                                            if let message = entry.message {
                                                Text(entry.status == .failed ? CleanupFailure.explain(message).what : message)
                                                    .font(.system(size: 11)).foregroundStyle(.white.opacity(0.6))
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        VStack(alignment: .trailing, spacing: 6) {
                                            Text(label(entry.status)).font(.system(size: 11)).foregroundStyle(.white.opacity(0.65))
                                            if entry.bytes > 0 { Text(formatBytes(entry.bytes)).font(.system(size: 12)).monospacedDigit() }
                                            if entry.canRestore {
                                                Button(model.restoringEntry == entry.id ? "Restoring…" : "Restore") { model.restore(entry) }
                                                    .disabled(model.restoringEntry != nil || model.isEmptyingTrash || model.isCleaning)
                                            }
                                        }
                                    }
                                    .padding(.vertical, 8)
                                    Divider().overlay(.white.opacity(0.08))
                                }
                            } else if record.detailPages != nil {
                                Button("Load files") { Task { await model.activity.loadDetails(record.id) } }
                            } else {
                                Text("Per-file details were not recorded for this older cleanup. Its total is excluded from verified space freed.")
                                    .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6)).padding(.top, 8)
                            }
                        } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(record.kind + " · " + record.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 13, weight: .semibold))
                                if let freed = record.reclaimedBytes {
                                    Text("\(formatBytes(freed)) freed · \(formatBytes(record.movedBytes ?? 0)) moved to Trash")
                                        .font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                                } else {
                                    Text("Legacy total: " + formatBytes(record.bytes)).font(.system(size: 12)).foregroundStyle(.white.opacity(0.6))
                                }
                            }
                        }
                        .padding(16).glassCard(13)
                    }
                }
                .glassGroup()
            }
        }
        .buttonStyle(GlassButton())
        .padding(26).foregroundStyle(.white)
        .frame(width: 790, height: 580)
        .background(BackgroundGradient(section: model.section))
    }

    private func label(_ status: CleanupEntry.Status) -> String {
        switch status {
        case .trashed: return "Moved to Trash"
        case .erased: return "Permanently removed"
        case .failed: return "Could not remove"
        case .skipped: return "Left in place"
        case .restored: return "Restored"
        case .unavailable: return "No longer in Trash"
        case .disabled: return "Disabled"
        }
    }
}
