import SwiftUI

struct CleanupPlan: Identifiable {
    let id = UUID()
    enum Action: String, CaseIterable {
        case erase = "Erase permanently", trash = "Move to Trash", disable = "Unregister", keep = "Keep"
    }
    var rows: [Action: [String]] = [:]

    func matching(_ action: Action, search: String) -> [String] {
        let paths = rows[action, default: []]
        return search.isEmpty ? paths : paths.filter { $0.localizedCaseInsensitiveContains(search) }
    }

    mutating func add(_ item: ScanItem, permanent: Bool) {
        let login = item.url.path.hasPrefix("/loginitem/")
        let action: Action
        if !item.selected { action = .keep }
        else if login { action = .disable }
        else { action = permanent || item.permanentDelete ? .erase : .trash }
        if login { rows[action, default: []].append(item.name) }
        else { rows[action, default: []] += ([item.url] + item.extraURLs).map(\.path) }
    }

    @MainActor static func make(_ model: AppModel) -> Self {
        var plan = Self()
        let removal: Action = model.deletePermanently ? .erase : .trash
        model.excludeOpenCaches()
        for group in model.currentGroups {
            for item in group.items {
                plan.add(item, permanent: model.deletePermanently)
            }
        }
        if model.section == .spaceLens {
            for node in model.spaceMarked.values { plan.rows[removal, default: []].append(node.url.path) }
        }
        if model.section == .applications {
            for app in model.apps where model.selectedApps.contains(app.id) {
                plan.rows[removal, default: []].append(app.url.path)
                for url in app.leftovers {
                    let keep = model.keepAppSettings && AppScanner.keepForReinstall(url)
                    plan.rows[keep ? .keep : removal, default: []].append(url.path)
                }
                plan.rows[.keep, default: []] += app.sharedFiles.map(\.path)
            }
        }
        if model.cleansSystemJunk {
            for key in model.systemJunkCleanKeys.sorted() {
                let name = model.systemJunk.first { $0.key == key }?.label ?? key.replacingOccurrences(of: "-", with: " ").capitalized
                plan.rows[.erase, default: []].append(name + " (system category)")
            }
        }
        return plan
    }
}

struct CleanupPreview: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let plan: CleanupPlan
    @State private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("Cleanup preview").font(.system(size: 25, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(GlassButton()).keyboardShortcut(.cancelAction)
            }
            Text(model.section == .applications
                 ? "Sweep also checks for system files after uninstall. Removing them permanently requires admin approval."
                 : "Folders include their contents. Sweep checks files again before removal.")
                .font(.system(size: 13)).foregroundStyle(.white.opacity(0.75))
            TextField("Filter by name or path", text: $search).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 9) {
                    ForEach(CleanupPlan.Action.allCases, id: \.self) { action in
                        let paths = plan.matching(action, search: search)
                        if !paths.isEmpty {
                            Text("\(action.rawValue) · \(paths.count)").font(.headline)
                                .foregroundStyle(action == .erase ? Color.orange : .white).padding(.top, 10)
                            ForEach(paths.indices, id: \.self) { index in
                                Text(paths[index]).font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled).foregroundStyle(.white.opacity(0.82))
                            }
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).padding(14)
            }.glassCard()
        }
        .padding(24).frame(width: 680, height: 520).foregroundStyle(.white)
        .background(BackgroundGradient(section: model.section))
    }
}
