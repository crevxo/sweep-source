import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model

        ZStack {
            BackgroundGradient(section: model.section)

            HStack(spacing: 0) {
                Sidebar()
                    .frame(width: 248)

                DetailPane()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .ignoresSafeArea()
        .overlay(alignment: .top) {
            UpdateBanner()
                .padding(.horizontal, 30)
                .padding(.top, 14)
        }
        .animation(.easeInOut(duration: 0.45), value: model.section)
        .animation(.easeInOut(duration: 0.3), value: model.updater.available)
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
