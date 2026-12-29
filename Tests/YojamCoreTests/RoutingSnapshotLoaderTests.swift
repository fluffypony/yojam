import XCTest
@testable import YojamCore

final class RoutingSnapshotLoaderTests: IsolatedRoutingTestCase {
    private func load(_ store: SharedRoutingStore) -> RoutingConfiguration? {
        RoutingSnapshotLoader.loadConfiguration(from: store, isInstalled: { _ in true })
    }

    func testKeepsRulesForInstalledAppsThatAreNotBrowsers() throws {
        let store = makeSharedStore()
        let rule = Rule(
            name: "Zoom", matchType: .domain, pattern: "zoom.us",
            targetBundleId: "us.zoom.xos", targetAppName: "Zoom")
        store.defaults.set(
            try JSONEncoder().encode([rule]), forKey: SharedRoutingStore.Keys.rules)

        let installed = try XCTUnwrap(load(store))
        XCTAssertTrue(installed.rules.contains { $0.id == rule.id })

        let missing = try XCTUnwrap(RoutingSnapshotLoader.loadConfiguration(
            from: store, isInstalled: { _ in false }))
        XCTAssertTrue(missing.rules.isEmpty)
    }

    func testUsesTheAppDefaultsForValuesThatWereNeverSaved() throws {
        let config = try XCTUnwrap(load(makeSharedStore()))

        XCTAssertEqual(config.rules.map(\.id), RuleOrdering.sorted(BuiltInRules.all).map(\.id))
        XCTAssertTrue(config.utmStripParameters.contains("utm_source"))
        XCTAssertTrue(config.utmStripParameters.contains("hscta" + "tracking"))
    }

    func testLeavesOutDeletedBuiltInRules() throws {
        let store = makeSharedStore()
        let deleted = BuiltInRules.all[0].id
        store.defaults.set(
            [deleted.uuidString], forKey: SharedRoutingStore.Keys.deletedBuiltInRuleIds)

        let config = try XCTUnwrap(load(store))

        XCTAssertFalse(config.rules.contains { $0.id == deleted })
    }

    func testRulesFollowBrowserEntriesThatWereReplaced() throws {
        let store = makeSharedStore()
        let entry = BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome")
        let rule = Rule(
            name: "Work", matchType: .domain, pattern: "corp.example",
            targetBundleId: "com.google.Chrome", targetAppName: "Chrome",
            targetBrowserEntryId: UUID())
        store.defaults.set(
            try JSONEncoder().encode([entry]), forKey: SharedRoutingStore.Keys.browsers)
        store.defaults.set(
            try JSONEncoder().encode([rule]), forKey: SharedRoutingStore.Keys.rules)

        let loaded = try XCTUnwrap(load(store)?.rules.first { $0.id == rule.id })

        XCTAssertEqual(loaded.targetBrowserEntryId, entry.id)
    }

    func testKeepsBrowsersThatAreSwitchedOffApart() throws {
        let store = makeSharedStore()
        let on = BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome")
        let off = BrowserEntry(
            bundleIdentifier: "com.google.Chrome", displayName: "Work", enabled: false)
        store.defaults.set(
            try JSONEncoder().encode([on, off]), forKey: SharedRoutingStore.Keys.browsers)

        let config = try XCTUnwrap(load(store))

        XCTAssertEqual(config.browsers, [on])
        XCTAssertEqual(config.disabledBrowsers, [off])
    }

    func testRuleForARemovedEntryDoesNotOpenInOneThatIsSwitchedOff() throws {
        let store = makeSharedStore()
        let personal = BrowserEntry(
            bundleIdentifier: "com.google.Chrome", displayName: "Personal", enabled: false,
            userDataDirectory: "/tmp/Personal")
        let rule = Rule(
            name: "Work", matchType: .domain, pattern: "corp.example",
            targetBundleId: "com.google.Chrome", targetAppName: "Work",
            targetBrowserEntryId: UUID(), ruleProfileId: "Default")
        store.defaults.set(
            try JSONEncoder().encode([personal]), forKey: SharedRoutingStore.Keys.browsers)
        store.defaults.set(
            try JSONEncoder().encode([rule]), forKey: SharedRoutingStore.Keys.rules)

        let decision = RoutingService.decide(
            request: IncomingLinkRequest(
                url: URL(string: "https://corp.example/")!, origin: .defaultHandler),
            configuration: try XCTUnwrap(load(store)))

        guard case .openDirect(let entry, _, _, _, _) = decision
        else { return XCTFail("No browser entry is left to ask about") }
        XCTAssertNil(entry.userDataDirectory)
    }

    func testDefaultInstallCheckFindsSystemApps() {
        XCTAssertTrue(RoutingSnapshotLoader.isInstalled("com.apple.Safari"))
        XCTAssertFalse(RoutingSnapshotLoader.isInstalled("org.yojam.tests.no-such-app"))
        XCTAssertTrue(RoutingSnapshotLoader.isInstalled("/usr/bin/open"))
    }
}
