import SwiftUI
import XCTest
@testable import Sweep

final class ScrubAreaTests: XCTestCase {
    /// The strips past each end of the graph must really be on screen to the view, or the
    /// check that brings the pointer back would fire there and make it blink.
    @MainActor
    func testScrubAreaReachesPastBothEndsButNotAboveOrBelow() throws {
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        let points: [HealthHistory.Point] = (0..<48).map { hour in
            HealthHistory.Point(date: start.addingTimeInterval(Double(hour) * 3_600), score: 90)
        }
        let graph = HealthHistoryGraph(points: points, cleanDates: [], color: .green)
            .frame(width: 300, height: 100).padding(40)
        let host = NSHostingView(rootView: ScrollView { graph })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 200), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        func find(_ view: NSView) -> ScrubView? { view as? ScrubView ?? view.subviews.lazy.compactMap(find).first }
        let area = try XCTUnwrap(find(host))
        XCTAssertEqual(area.bounds.width, 340, accuracy: 1)
        XCTAssertLessThan(area.bounds.height, 100)
        XCTAssertEqual(area.area, area.bounds)
        XCTAssertEqual(area.margin, 20)
    }
}
