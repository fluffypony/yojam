import XCTest
import YojamCore

final class MailtoRuleTests: XCTestCase {
    private let chrome = BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome")
    private let mail = BrowserEntry(bundleIdentifier: "com.apple.mail", displayName: "Mail")

    private func target(
        _ url: String, _ type: MatchType, _ pattern: String,
        to bundleId: String = "com.google.Chrome",
        metadata: [String: String]? = nil
    ) -> String? {
        let rule = Rule(
            name: "r", matchType: type, pattern: pattern,
            targetBundleId: bundleId, targetAppName: "T", metadata: metadata)
        let configuration = RoutingConfiguration(
            browsers: [chrome], emailClients: [mail, chrome], rules: [rule],
            globalRewriteRules: [], utmStripParameters: [],
            globalUTMStrippingEnabled: false, activationMode: .always,
            defaultSelectionBehavior: .alwaysFirst, isEnabled: true,
            learnedDomainPreferences: [:], lastUsedBrowserId: nil,
            lastUsedEmailClientId: nil)
        let request = IncomingLinkRequest(url: URL(string: url)!, origin: .defaultHandler)
        guard case .openDirect(let entry, _, _, _, _) =
            RoutingService.decide(request: request, configuration: configuration)
        else { return nil }
        return entry.bundleIdentifier
    }

    func testWebRulesDoNotCaptureMailtoLinks() {
        let link = "mailto:a@b.com?body=https://zoom.us/j/1"
        XCTAssertNil(target(link, .all, ""))
        XCTAssertNil(target(link, .urlContains, "zoom.us/j/", to: "us.zoom.xos"))
        XCTAssertNil(target(link, .regex, "zoom\\.us", to: "us.zoom.xos"))
    }

    func testRulesWrittenForMailStillApply() {
        let link = "mailto:boss@acme.com"
        XCTAssertNotNil(target(link, .urlPrefix, "mailto:boss@"))
        XCTAssertNotNil(target(link, .regex, "^mailto:.*$"))
        XCTAssertNotNil(target(link, .urlContains, "@acme.com"))
        XCTAssertNotNil(target(link, .all, "", to: "com.apple.mail"))
        XCTAssertNotNil(target(link, .urlContains, "acme", to: "com.apple.mail"))
        XCTAssertNotNil(target(link, .all, "", metadata: ["importedFrom": "finicky"]))
    }
}
