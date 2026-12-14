import AppKit
import SwiftUI

/// Reports how far across it the mouse is, from 0 to 1, while hovering or dragging, and nil
/// once the mouse leaves. The pointer is hidden meanwhile.
struct ScrubArea: NSViewRepresentable {
    /// Extra room at each side that still counts as the nearest end.
    var margin: CGFloat = 0
    var onScrub: (Double?) -> Void

    func makeNSView(context: Context) -> ScrubView { ScrubView() }
    func updateNSView(_ view: ScrubView, context: Context) {
        view.margin = margin
        view.onScrub = onScrub
    }
    static func dismantleNSView(_ view: ScrubView, coordinator: ()) { view.showPointer() }
}

final class ScrubView: NSView {
    var margin: CGFloat = 0
    var onScrub: (Double?) -> Void = { _ in }

    /// Hiding is counted by the system, so each hide needs exactly one unhide. A clear cursor
    /// would avoid that, but SwiftUI keeps setting its own and the two flicker at the edges.
    private(set) var pointerHidden = false
    /// Closing, minimizing or switching apps never reports the mouse leaving, so while the
    /// pointer is hidden this keeps checking that it is still over the graph.
    private var watch: Timer?
    private var leaving: DispatchWorkItem?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved,
                                                              .activeInActiveApp, .inVisibleRect], owner: self))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { showPointer() }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { if !isCovered { report(event) } }
    override func mouseMoved(with event: NSEvent) { if !isCovered { report(event) } }
    override func mouseDown(with event: NSEvent) { report(event) }
    override func mouseDragged(with event: NSEvent) { report(event) }

    override func mouseUp(with event: NSEvent) {
        if !bounds.contains(convert(event.locationInWindow, from: nil)) { leave() }
    }

    override func mouseExited(with event: NSEvent) {
        // A drag that wanders off the graph keeps scrubbing until the button is released.
        guard NSEvent.pressedMouseButtons & 1 == 0 else { return }
        // A moment's grace, so running along the border does not blink the pointer on and off.
        leaving?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.leave() }
        leaving = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }

    private func report(_ event: NSEvent) {
        let width = bounds.width - margin * 2
        guard width > 0 else { return }
        leaving?.cancel()
        hidePointer()
        let x = convert(event.locationInWindow, from: nil).x - margin
        onScrub(min(1, max(0, x / width)))
    }

    private func leave() {
        leaving?.cancel()
        showPointer()
        onScrub(nil)
    }

    private func hidePointer() {
        guard !pointerHidden else { return }
        pointerHidden = true
        NSCursor.hide()
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { NSCursor.unhide(); timer.invalidate(); return }
                if !self.mouseIsHere { self.leave() }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        watch = timer
    }

    func showPointer() {
        watch?.invalidate()
        watch = nil
        guard pointerHidden else { return }
        pointerHidden = false
        NSCursor.unhide()
    }

    /// The part of this view on screen. `visibleRect` alone can be larger than the view.
    var area: NSRect { bounds.intersection(visibleRect) }

    /// Whether a sheet or another window is between the mouse and the graph. Tracking reports
    /// movement by place alone, so it can arrive for a graph nobody is pointing at.
    private var isCovered: Bool {
        guard let window, window.isVisible else { return false }
        return window.attachedSheet != nil
            || NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0) != window.windowNumber
    }

    private var mouseIsHere: Bool {
        guard let window, window.isVisible, !window.isMiniaturized, NSApp.isActive else { return false }
        if NSEvent.pressedMouseButtons & 1 != 0 { return true }
        return !isCovered && area.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }
}
