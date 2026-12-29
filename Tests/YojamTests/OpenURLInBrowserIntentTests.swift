import XCTest
@testable import Yojam

@MainActor
final class OpenURLInBrowserIntentTests: XCTestCase {
    func testFailsLoudlyWhenThereIsNoAppToOpenTheURL() async {
        var intent = OpenURLInBrowserIntent()
        intent.url = URL(string: "https://example.com")!

        do {
            _ = try await intent.perform()
            XCTFail("The shortcut reported success without opening anything")
        } catch {}
    }
}
