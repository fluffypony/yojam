import XCTest
@testable import Yojam

@MainActor
final class ClipboardSuppressionTests: XCTestCase {
    func testSuppressedDomainsMatchInAnyCase() {
        XCTAssertTrue(ClipboardMonitor.isSuppressed(host: "gist.github.com", by: ["GitHub.com"]))
        XCTAssertFalse(ClipboardMonitor.isSuppressed(host: "notgithub.com", by: ["GitHub.com"]))
    }
}
