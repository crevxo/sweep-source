import XCTest
@testable import Sweep

final class CleanupFailureTests: XCTestCase {
    func testProtonInOtherSoftwareIsNotAPasswordManager() {
        for path in ["/users/t/.cache/uv/archive-v0/x/torch/_inductor/runtime/proton_utils.py",
                     "/users/t/lib/protonation.txt", "/users/t/lib/myproton_test.c"] {
            XCTAssertFalse(SafetyList.belongsToPasswordManager(path), path)
        }
    }

    func testProtonProductsStayProtected() {
        for path in ["/users/t/library/application support/proton pass/db",
                     "/users/t/library/containers/me.proton.pass.catalyst",
                     "/users/t/library/group containers/group.me.proton.pass",
                     "/users/t/library/application support/protonmail/bridge-v3",
                     "/users/t/downloads/proton_pass_export.zip",
                     "/users/t/downloads/proton_utils/protonpass.csv",
                     "/applications/protonvpn.app", "/users/t/library/proton"] {
            XCTAssertTrue(SafetyList.belongsToPasswordManager(path), path)
        }
    }

    func testOtherVendorsStillMatchAnywhere() {
        XCTAssertTrue(SafetyList.belongsToPasswordManager("/users/t/library/caches/com.agilebits.onepassword7"))
        XCTAssertTrue(SafetyList.belongsToPasswordManager("/users/t/x/my1passwordbackup"))
    }

    func testRawReasonsAreNeverShownAlone() {
        let denied = String(cString: strerror(EPERM))
        for reason in [SafetyList.passwordReason, SafetyList.userListReason, denied] + SafetyList.libraryReasons {
            let failure = CleanupFailure(name: "x", reason: reason)
            XCTAssertNotEqual(failure.explanation, reason)
            XCTAssertNotNil(failure.nextStep, reason)
        }
    }

    func testDeniedInTrashPointsToFinder() {
        let failure = CleanupFailure(name: "Old.app", reason: String(cString: strerror(EACCES)),
                                     url: URL(fileURLWithPath: "/Users/t/.Trash/Old.app"))
        XCTAssertTrue(failure.nextStep?.contains("Finder") == true)
        XCTAssertFalse(failure.nextStep?.contains("Full Disk Access") == true)
    }

    func testAdviceWins() {
        XCTAssertEqual(CleanupFailure(reason: "It changed", advice: "Do this").nextStep, "Do this")
    }
    func testLeftInPlaceCountsItemsNotMessages() {
        XCTAssertEqual(CleanupFailure.leftInPlace([]), "")
        XCTAssertEqual(CleanupFailure.leftInPlace([CleanupFailure(reason: "History not saved", count: 0)]), "")
        XCTAssertEqual(CleanupFailure.leftInPlace([CleanupFailure(name: "a", reason: "x"),
                                                   CleanupFailure(reason: "Some system files", count: 12)]), " 13 left in place.")
    }

    func testUnidentifiedItemIsNotBlamedOnAnApp() {
        let failure = CleanupFailure(name: "a", reason: CleanupFailure.unidentifiedReason)
        XCTAssertFalse(failure.explanation.contains("app may be using it"))
        XCTAssertEqual(failure.nextStep, "Scan again, then clean.")
    }

}
