import XCTest
@testable import Yojam
import YojamCore

final class LinkHistoryTests: XCTestCase {
    private let link = URL(string: "https://example.com/a")!
    private let browser = BrowserEntry(bundleIdentifier: "b", displayName: "B")

    func testKeepsEveryLinkThatYojamRoutes() {
        let decisions: [RouteDecision] = [
            .openDirect(
                browser: browser, finalURL: link, privateWindow: false, reason: "Test rule"),
            .showPicker(
                entries: [browser], preselectedIndex: 0, finalURL: link,
                isEmail: false, reason: nil),
            .openSystemDefault(link),
        ]
        for decision in decisions {
            XCTAssertEqual(AppDelegate.historyURL(for: decision, routingEnabled: true), link)
        }
    }

    func testKeepsNothingWhileYojamIsDisabled() {
        XCTAssertNil(AppDelegate.historyURL(for: .openSystemDefault(link), routingEnabled: false))
    }

    func testKeepsNoLinkThatGoesToTheMailOrPhoneApp() {
        XCTAssertNil(AppDelegate.historyURL(
            for: .openSystemMailHandler(URL(string: "mailto:a@example.com")!),
            routingEnabled: true))
        XCTAssertNil(AppDelegate.historyURL(
            for: .openSystemPhoneHandler(URL(string: "tel:123")!), routingEnabled: true))
    }
}
