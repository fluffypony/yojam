import XCTest
@testable import Yojam
import YojamCore

@MainActor
final class LearnedPreferencePromotionTests: IsolatedSettingsTestCase {
    private func entry(_ id: UUID, bundleId: String = "com.google.Chrome") -> LearnedPreferencesSheet.RowEntry {
        LearnedPreferencesSheet.RowEntry(
            id: id.uuidString, entryId: id.uuidString,
            displayName: "Chrome \u{2014} Personal", bundleId: bundleId, count: 3)
    }

    func testPromotedRuleOpensTheLearnedProfile() throws {
        let work = BrowserEntry(
            bundleIdentifier: "com.google.Chrome", displayName: "Chrome", profileId: "Profile 1")
        let personal = BrowserEntry(
            bundleIdentifier: "com.google.Chrome", displayName: "Chrome", profileId: "Default")
        let rule = try XCTUnwrap(makeRoutingSuggestionEngine().makeRuleTemplate(
            domain: "github.com", entryId: personal.id.uuidString,
            targetBundleId: personal.bundleIdentifier, targetAppName: "Chrome"))
        let configuration = RoutingConfiguration(
            browsers: [work, personal], emailClients: [], rules: [rule],
            globalRewriteRules: [], utmStripParameters: [],
            globalUTMStrippingEnabled: false, activationMode: .always,
            defaultSelectionBehavior: .alwaysFirst, isEnabled: true,
            learnedDomainPreferences: [:], lastUsedBrowserId: nil, lastUsedEmailClientId: nil)

        let decision = RoutingService.decide(
            request: IncomingLinkRequest(
                url: URL(string: "https://github.com/x")!, origin: .defaultHandler),
            configuration: configuration)

        guard case .openDirect(let browser, _, _, _, _) = decision else {
            return XCTFail("Expected a direct open, got \(decision)")
        }
        XCTAssertEqual(browser.id, personal.id)
    }

    func testAPromotedPreferenceCannotBePromotedAgain() throws {
        let id = UUID()
        XCTAssertEqual(
            LearnedPreferencesSheet.promotion(domain: "github.com", entry: entry(id), rules: []),
            .available)
        let rule = makeRoutingSuggestionEngine().makeRuleTemplate(
            domain: "github.com", entryId: id.uuidString,
            targetBundleId: "com.google.Chrome", targetAppName: "Chrome")

        XCTAssertEqual(
            LearnedPreferencesSheet.promotion(domain: "github.com", entry: entry(id), rules: [rule]),
            .added)
    }

    func testARemovedBrowserCannotBePromoted() {
        XCTAssertEqual(
            LearnedPreferencesSheet.promotion(
                domain: "github.com", entry: entry(UUID(), bundleId: ""), rules: []),
            .unavailable)
    }
}
