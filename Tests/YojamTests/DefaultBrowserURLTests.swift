import XCTest
@testable import Yojam
import YojamCore

final class DefaultBrowserURLTests: XCTestCase {
    private func url(routingEnabled: Bool) -> URL {
        let browser = BrowserEntry(
            bundleIdentifier: "b", displayName: "B", stripUTMParams: true)
        return AppDelegate.defaultBrowserURL(
            target: URL(string: "https://example.com/?utm_source=x")!,
            browser: browser,
            routingEnabled: routingEnabled,
            globalUTMStrippingEnabled: true,
            applyBrowserRewrites: { _, _ in URL(string: "https://rewritten.example/?a=1")! },
            stripUTM: { URL(string: $0.absoluteString + "&stripped=1")! })
    }

    func testDisabledRoutingPassesTheLinkThroughUnchanged() {
        XCTAssertEqual(
            url(routingEnabled: false).absoluteString, "https://example.com/?utm_source=x")
    }

    func testEnabledRoutingAppliesTheBrowsersTransformations() {
        XCTAssertEqual(
            url(routingEnabled: true).absoluteString,
            "https://rewritten.example/?a=1&stripped=1")
    }
}
