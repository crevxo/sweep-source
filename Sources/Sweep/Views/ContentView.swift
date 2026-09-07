import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        ZStack {
            BackgroundGradient(section: model.section)

            HStack(spacing: 0) {
                // The sidebar slides out from under the content while a tool is working or
                // showing results, so nothing competes with it for attention. It keeps its
                // real width the whole time and is clipped away, so its contents never
                // squash on the way out.
                Sidebar()
                    .frame(width: 248)
                    .offset(x: model.isFocused ? -248 : 0)
                    .frame(width: model.isFocused ? 0 : 248, alignment: .leading)
                    .clipped()
                    .opacity(model.isFocused ? 0 : 1)

                DetailPane()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .disabled(model.isCleaning)
        .overlay {
            if model.isCleaning {
                VStack(alignment: .leading, spacing: 12) {
                    Text(model.cleanupProgress.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                    if model.cleanupProgress.total > 0 {
                        ProgressView(value: Double(model.cleanupProgress.completed), total: Double(max(1, model.cleanupProgress.total)))
                            .tint(model.section.accent)
                        Text("\(model.cleanupProgress.completed) of \(model.cleanupProgress.total) items processed")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                    if model.canStopCleanup {
                        Button(model.cleanupStopRequested ? "Stopping after this item…" : "Stop after this item") { model.stopCleanup() }
                            .disabled(model.cleanupStopRequested)
                    } else {
                        Text("This system operation needs to finish before another cleanup can start.")
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                }
                .frame(width: 340)
                .padding(20)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            UpdateBanner()
                .padding(.horizontal, 30)
                .padding(.top, 14)
        }
        .animation(.easeInOut(duration: 0.45), value: model.section)
        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: model.isFocused)
        .animation(.easeInOut(duration: 0.3), value: model.updater.available)
        .onAppear { model.surfaceAppeared() }
        .onDisappear { model.surfaceDisappeared() }
        .sheet(isPresented: $model.showingPermissions) {
            PermissionsView { model.finishOnboarding() }
        }
    }
}

struct BackgroundGradient: View {
    let section: Section

    var body: some View {
        ZStack {
            LinearGradient(
                colors: section.gradient,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // A soft bloom behind the hero art, the way the good Mac apps do it.
            RadialGradient(
                colors: [section.accent.opacity(0.38), .clear],
                center: .init(x: 0.42, y: 0.45),
                startRadius: 10,
                endRadius: 520
            )
            .blendMode(.plusLighter)
        }
        .overlay(Color.black.opacity(0.12))
    }
}
