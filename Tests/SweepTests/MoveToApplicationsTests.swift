import XCTest
@testable import Sweep

final class MoveToApplicationsTests: XCTestCase {
    func testOnlyOffersOutsideApplicationsAndBuildOutput() {
        let home = "/Users/mom"
        XCTAssertTrue(MoveToApplications.needsMove("/Users/mom/Downloads/Sweep.app", home: home))
        XCTAssertTrue(MoveToApplications.needsMove("/Users/mom/Desktop/Sweep.app", home: home))
        XCTAssertTrue(MoveToApplications.needsMove("/Users/mom/Downloads/Sweep 2/Sweep.app", home: home))
        XCTAssertTrue(MoveToApplications.needsMove("/Volumes/Sweep/Sweep.app", home: home))
        XCTAssertTrue(MoveToApplications.needsMove("/ApplicationsOld/Sweep.app", home: home))
        XCTAssertFalse(MoveToApplications.needsMove("/Applications/Sweep.app", home: home))
        XCTAssertFalse(MoveToApplications.needsMove("/Applications/Utilities/Sweep.app", home: home))
        XCTAssertFalse(MoveToApplications.needsMove("/Users/mom/Applications/Sweep.app", home: home))
        XCTAssertFalse(MoveToApplications.needsMove("/Users/mom/Developer/Sweep/dist/Sweep.app", home: home))
    }
}
