import SwiftUI

struct AppUpdatesView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Binding var changedApps: Bool
    @State private var offers: [AppUpdates.Offer] = []
    @State private var checking = false
    @State private var message: String?
    @State private var pending: AppUpdates.Offer?
    @State private var active: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text("App Updates").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(GlassButton()).disabled(active != nil)
            }
            Text("Sweep checks supported Homebrew apps. Apps you installed directly may have their own updater.")
                .foregroundStyle(.white.opacity(0.78)).fixedSize(horizontal: false, vertical: true)
            if checking {
                HStack { ProgressView().controlSize(.small); Text("Checking Homebrew…") }
            } else if let message {
                Text(message).fixedSize(horizontal: false, vertical: true)
            }
            if !offers.isEmpty {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach(offers) { offer in
                            HStack {
                                AppIcon(url: offer.url).frame(width: 32, height: 32)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(offer.name).font(.headline)
                                    Text("\(offer.installed) → \(offer.target)").foregroundStyle(.secondary).font(.caption)
                                }
                                Spacer()
                                if active == offer.token {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Button("Update") { pending = offer }.buttonStyle(GlassButton())
                                        .disabled(active != nil || checking)
                                }
                            }
                            .padding(12).glassCard(12)
                        }
                    }
                }.frame(height: min(300, CGFloat(offers.count) * 72))
            }
            HStack {
                Button("App Store Updates ↗") {
                    if let url = URL(string: "macappstore://showUpdatesPage") { NSWorkspace.shared.open(url) }
                }.buttonStyle(GlassButton())
                Spacer()
                Button("Check Again") { Task { await check() } }.buttonStyle(GlassButton())
                    .disabled(checking || active != nil)
            }
        }
        .padding(24).frame(width: 510).foregroundStyle(.white)
        .background(BackgroundGradient(section: .applications))
        .interactiveDismissDisabled(active != nil)
        .task { await check() }
        .alert("Update \(pending?.name ?? "app")?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { offer in
            Button("Cancel", role: .cancel) {}
            Button("Update") { install(offer) }
        } message: { offer in
            Text("Homebrew will install \(offer.target) and any required dependencies. Quit \(offer.name) first.")
        }
    }

    private func check() async {
        guard !checking, active == nil else { return }
        checking = true
        defer { checking = false }
        let apps = model.apps
        do {
            offers = try await Task.detached(priority: .utility) { try AppUpdates.check(apps) }.value
            message = offers.isEmpty ? "No supported Homebrew updates found." : nil
        } catch {
            offers = []
            message = error.localizedDescription
        }
    }

    private func install(_ offer: AppUpdates.Offer) {
        active = offer.token
        message = nil
        Task {
            defer { active = nil }
            do {
                try await model.installAppUpdate(offer)
                changedApps = true
                offers.removeAll { $0.id == offer.id }
                message = "\(offer.name) updated to \(offer.target)."
            } catch {
                if let failure = error as? AppUpdates.Failure, failure != .running { changedApps = true }
                message = error.localizedDescription
            }
        }
    }
}
