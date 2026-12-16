import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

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
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.45), value: model.section)
        .animation(.spring(response: 0.5, dampingFraction: 0.9), value: model.isFocused)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .onAppear {
            model.expireScans()
            model.surfaceAppeared()
        }
        .onDisappear { model.surfaceDisappeared() }
        .sheet(isPresented: $model.showingPermissions, onDismiss: model.finishOnboarding) {
            PermissionsView()
        }
    }
}

struct BackgroundGradient: View {
    let section: Section

    /// Color.mix needs macOS 15 and Sweep still runs on 14.
    private var edge: Color {
        let middle = NSColor(section.gradient[1])
        return Color(nsColor: middle.blended(withFraction: 0.22, of: NSColor(section.gradient[0])) ?? middle)
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [edge, section.gradient[1], edge],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // A soft bloom behind the hero art, the way the good Mac apps do it.
            RadialGradient(
                colors: [section.accent.opacity(0.14), .clear],
                center: .center,
                startRadius: 10,
                endRadius: 900
            )
            .blendMode(.plusLighter)
        }
        .overlay(Color.black.opacity(0.08))
    }
}
