import SwiftUI

/// Sweep lives in the menu bar. A Dock icon and app menus only make sense while the main
/// window is actually open, so the activation policy is flipped as the window comes and goes.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UpdateInstaller.confirmStartup(CommandLine.arguments)
        // Launched by hand, so show up properly: Dock icon, menus, focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        MoveToApplications.offerIfNeeded()

        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { _ in
            // Runs after the window has actually gone, so the check below sees the real state.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                Self.dropDockIconIfNoWindows()
            }
        }
    }

    /// The menu bar popover and the memory alert are windows too; only a real titled
    /// window should keep the Dock icon alive.
    static func hasVisibleMainWindow() -> Bool {
        NSApp.windows.contains { window in
            window.isVisible
                && window.styleMask.contains(.titled)
                && !(window is NSPanel)
        }
    }

    static func dropDockIconIfNoWindows() {
        guard !hasVisibleMainWindow() else { return }
        // macOS defers .regular -> .accessory while the app is frontmost, so stand down first.
        NSApp.deactivate()
        NSApp.setActivationPolicy(.accessory)
    }

    /// Closing the window leaves Sweep running in the menu bar rather than quitting.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// SwiftUI's openWindow for the main scene. Set by the menu bar label, which exists
    /// from launch, because the delegate has no SwiftUI environment of its own.
    static var openMainScene: (() -> Void)?

    /// The one way to bring the main window up, used by reopen, the menu bar popover and
    /// the low-storage alert. A minimized window is restored rather than reopened, and if
    /// the menu bar label has not appeared yet the open is retried for a moment.
    static func showMainWindow(attempt: Int = 0) {
        NSApp.setActivationPolicy(.regular)
        if let minimized = NSApp.windows.first(where: {
            $0.isMiniaturized && $0.styleMask.contains(.titled) && !($0 is NSPanel)
        }) {
            minimized.deminiaturize(nil)
            minimized.makeKeyAndOrderFront(nil)
        } else if let open = openMainScene {
            open()
        } else if attempt < 20 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                showMainWindow(attempt: attempt + 1)
            }
            return
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    /// Opening Sweep again from Finder, the Dock, Spotlight or a launcher while it is already
    /// running brings the window back. Returning true alone is not enough: SwiftUI does not
    /// recreate a closed `Window` scene for an accessory app, and `hasVisibleWindows` counts
    /// the menu bar popover, so the reopen used to do nothing at all.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        guard !Self.hasVisibleMainWindow() else {
            NSApp.activate(ignoringOtherApps: true)
            return true
        }
        Self.showMainWindow()
        return false
    }
}

struct SweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Sweep", id: "main") {
            ContentView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 660)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1160, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) { }
        }

        MenuBarExtra {
            MenuBarView()
                .environment(model)
        } label: {
            SweepMenuBarLabel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

private struct SweepMenuBarLabel: View {
    @Environment(\.openWindow) private var openWindow
    let model: AppModel

    var body: some View {
        Image(nsImage: SweepMark.menuBarImage)
            .onAppear { [model, openWindow] in
                AppDelegate.openMainScene = { [openWindow] in openWindow(id: "main") }
                // The label is present even before either window has been opened.
                LowStorageAlertPanel.shared.onReview = { [weak model] in
                    guard let model, !model.storageAlertBusy else { return }
                    model.select(.cleanup)
                    AppDelegate.showMainWindow()
                    model.scan()
                }
            }
    }
}
