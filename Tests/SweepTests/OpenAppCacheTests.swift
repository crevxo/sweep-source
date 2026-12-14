import XCTest
@testable import Sweep

final class OpenAppCacheTests: XCTestCase {
    private let running = ["com.tinyspeck.slackmacgap": "Slack", "com.google.chrome": "Google Chrome"]
    private let home = URL(fileURLWithPath: "/Users/test")

    func testCacheNamedForRunningBundleMatches() {
        let url = home.appending(path: "Library/Caches/com.tinyspeck.slackmacgap")
        XCTAssertEqual(JunkScanner.openOwner(of: url, running: running), "Slack")
    }

    func testMatchIgnoresCase() {
        let url = home.appending(path: "Library/Caches/com.TinySpeck.SlackMacGap")
        XCTAssertEqual(JunkScanner.openOwner(of: url, running: running), "Slack")
    }

    func testSavedStateMatches() {
        let url = home.appending(path: "Library/Saved Application State/com.google.Chrome.savedState")
        XCTAssertEqual(JunkScanner.openOwner(of: url, running: running), "Google Chrome")
    }

    func testBrowserProfileCacheMatches() {
        let url = home.appending(path: "Library/Application Support/Google/Chrome/Default/Code Cache")
        XCTAssertEqual(JunkScanner.openOwner(of: url, running: running), "Google Chrome")
    }

    func testClosedAppDoesNotMatch() {
        let url = home.appending(path: "Library/Caches/com.spotify.client")
        XCTAssertNil(JunkScanner.openOwner(of: url, running: running))
        let edge = home.appending(path: "Library/Application Support/Microsoft Edge/Default/Cache")
        XCTAssertNil(JunkScanner.openOwner(of: edge, running: running))
    }
    func testMainBrowserCacheFoldersMatch() {
        let open = ["com.google.chrome": "Chrome", "org.mozilla.firefox": "Firefox", "com.brave.browser": "Brave"]
        for (folder, app) in [("Google", "Chrome"), ("Firefox", "Firefox"), ("BraveSoftware", "Brave")] {
            let url = home.appending(path: "Library/Caches/" + folder)
            XCTAssertEqual(JunkScanner.openOwner(of: url, running: open), app)
            XCTAssertNil(JunkScanner.openOwner(of: url, running: [:]))
        }
        // The same name elsewhere is not the browser's cache.
        XCTAssertNil(JunkScanner.openOwner(of: home.appending(path: "Library/Logs/Google"), running: open))
    }

}
