import XCTest
@testable import Yojam
import YojamCore

final class URLTesterTests: XCTestCase {
    private let work = BrowserEntry(bundleIdentifier: "com.example.work", displayName: "Work")
    private let personal = BrowserEntry(bundleIdentifier: "com.example.personal", displayName: "Personal")

    private func configuration(
        activation: ActivationMode = .always,
        rules: [Rule] = [],
        rewrites: [URLRewriteRule] = [],
        strip: Bool = false,
        isEnabled: Bool = true,
        learned: [String: String] = [:]
    ) -> RoutingConfiguration {
        RoutingConfiguration(
            browsers: [work, personal], emailClients: [], rules: rules,
            globalRewriteRules: rewrites, utmStripParameters: ["utm_source"],
            globalUTMStrippingEnabled: strip, activationMode: activation,
            defaultSelectionBehavior: .alwaysFirst, isEnabled: isEnabled,
            learnedDomainPreferences: learned,
            lastUsedBrowserId: nil, lastUsedEmailClientId: nil)
    }

    private func finalStep(_ result: URLTesterResult) -> String? {
        result.steps.last?.label
    }

    func testHoldShiftWithoutARuleOpensTheFirstBrowserNotThePicker() {
        let result = URLTesterResult.run(
            input: "github.com", sourceAppBundleId: nil,
            configuration: configuration(activation: .holdShift))

        XCTAssertEqual(finalStep(result), "Open in: Work")
    }

    func testSmartFallbackOpensTheLearnedBrowser() {
        let result = URLTesterResult.run(
            input: "github.com", sourceAppBundleId: nil,
            configuration: configuration(
                activation: .smartFallback, learned: ["github.com": personal.id.uuidString]))

        XCTAssertEqual(finalStep(result), "Open in: Personal")
    }

    func testPausedYojamDoesNotApplyRules() {
        let rule = Rule(
            name: "GitHub", matchType: .domain, pattern: "github.com",
            targetBundleId: personal.bundleIdentifier, targetAppName: "Personal")
        let result = URLTesterResult.run(
            input: "github.com", sourceAppBundleId: nil,
            configuration: configuration(rules: [rule], isEnabled: false))

        XCTAssertEqual(finalStep(result), "Open in: Work")
    }

    func testRuleWithoutItsBrowserEntryExplainsThePicker() {
        var rule = Rule(
            name: "GitHub", matchType: .domain, pattern: "github.com",
            targetBundleId: personal.bundleIdentifier, targetAppName: "Personal")
        rule.targetBrowserEntryId = UUID()
        let result = URLTesterResult.run(
            input: "github.com", sourceAppBundleId: nil, configuration: configuration(rules: [rule]))

        XCTAssertEqual(result.steps.map(\.label), ["Input URL", "Match: GitHub", "Show picker"])
        XCTAssertEqual(
            result.summary,
            "Matched rule: GitHub. Its browser entry is not available. "
                + "Yojam would show the picker with Work preselected.")
    }

    func testRuleStrippingAndGlobalRewriteShowInTheStepsAndSummary() {
        let rewrite = URLRewriteRule(
            name: "old", matchPattern: "reddit.com", replacement: "old.reddit.com",
            isRegex: false, scope: .global)
        let rule = Rule(
            name: "Reddit", matchType: .domain, pattern: "old.reddit.com",
            targetBundleId: personal.bundleIdentifier, targetAppName: "Personal",
            stripUTMParams: true)
        let result = URLTesterResult.run(
            input: "https://reddit.com/r/swift?utm_source=a", sourceAppBundleId: nil,
            configuration: configuration(rules: [rule], rewrites: [rewrite]))

        XCTAssertEqual(
            result.steps.map(\.label),
            ["Input URL", "Rewrite", "Match: old.reddit.com", "Clean URL", "Open in: Personal"])
        XCTAssertTrue(result.summary?.contains("https://old.reddit.com/r/swift.") == true)
    }

    func testPhoneLinksIgnoreWebRules() {
        let rule = Rule(
            name: "All", matchType: .all, pattern: "",
            targetBundleId: personal.bundleIdentifier, targetAppName: "Personal")
        let result = URLTesterResult.run(
            input: "tel:+15551234567", sourceAppBundleId: nil,
            configuration: configuration(rules: [rule]))

        XCTAssertEqual(finalStep(result), "System phone app")
    }
}

@MainActor
final class RoutingConfigurationBuilderTests: IsolatedSettingsTestCase {
    func testBuildKeepsOnlyEnabledInstalledTargetsAndPassesShortlinkSettings() {
        let store = makeSettingsStore()
        let browsers = BrowserManager(settingsStore: store)
        browsers.browsers = [
            BrowserEntry(bundleIdentifier: "installed", displayName: "A"),
            BrowserEntry(bundleIdentifier: "installed", displayName: "B", enabled: false),
            BrowserEntry(bundleIdentifier: "missing", displayName: "C"),
        ]
        let rules = RuleEngine(settingsStore: store)
        rules.rules = [
            Rule(name: "keep", matchType: .all, pattern: "",
                 targetBundleId: "installed", targetAppName: "A",
                 targetBrowserEntryId: UUID()),
            Rule(name: "drop", matchType: .all, pattern: "",
                 targetBundleId: "missing", targetAppName: "C"),
        ]
        let builder = RoutingConfigurationBuilder(
            settingsStore: store, browserManager: browsers, ruleEngine: rules,
            routingSuggestionEngine: makeRoutingSuggestionEngine(),
            isInstalled: { $0 == "installed" })
        store.shortlinkResolutionEnabled = true

        let configuration = builder.build()

        XCTAssertEqual(configuration.browsers.map(\.displayName), ["A"])
        XCTAssertEqual(configuration.rules.map(\.name), ["keep"])
        XCTAssertEqual(
            configuration.rules.map(\.targetBrowserEntryId), [browsers.browsers[0].id])
        XCTAssertTrue(configuration.shortlinkResolutionEnabled)
        XCTAssertEqual(configuration.shortlinkResolutionHosts, store.shortlinkResolutionHosts)
    }

    func testARuleForARemovedEntryDoesNotOpenInOneThatIsSwitchedOff() {
        let store = makeSettingsStore()
        let browsers = BrowserManager(settingsStore: store)
        browsers.browsers = [BrowserEntry(
            bundleIdentifier: "installed", displayName: "Personal", enabled: false,
            userDataDirectory: "/tmp/Personal")]
        let rules = RuleEngine(settingsStore: store)
        rules.rules = [Rule(
            name: "Work", matchType: .domain, pattern: "corp.example",
            targetBundleId: "installed", targetAppName: "Work",
            targetBrowserEntryId: UUID(), ruleProfileId: "Default")]
        let configuration = RoutingConfigurationBuilder(
            settingsStore: store, browserManager: browsers, ruleEngine: rules,
            routingSuggestionEngine: makeRoutingSuggestionEngine(),
            isInstalled: { $0 == "installed" }).build()

        let decision = RoutingService.decide(
            request: IncomingLinkRequest(
                url: URL(string: "https://corp.example/")!, origin: .defaultHandler),
            configuration: configuration)

        guard case .openDirect(let entry, _, _, _, _) = decision
        else { return XCTFail("No browser entry is left to ask about") }
        XCTAssertNil(entry.userDataDirectory)
    }
}
