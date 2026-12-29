import XCTest
@testable import YojamCore

final class RuleRetargetingTests: XCTestCase {
    private let chrome = BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome")
    private let work = BrowserEntry(
        bundleIdentifier: "com.google.Chrome", displayName: "Chrome",
        profileId: "Profile 1", profileName: "Work")
    private let firefox = BrowserEntry(
        bundleIdentifier: "org.mozilla.firefox", displayName: "Firefox")

    /// A rule whose entry is gone, made when that entry had this name.
    private func rule(for name: String) -> Rule {
        Rule(name: "", matchType: .domain, pattern: "corp.example",
             targetBundleId: "com.google.Chrome", targetAppName: name,
             targetBrowserEntryId: UUID())
    }

    func testRuleFollowsTheEntryThatReplacedItsOwn() {
        let browsers = [firefox, chrome, work]
        XCTAssertEqual(
            rule(for: "Chrome").retargeted(among: browsers).targetBrowserEntryId, chrome.id)
        XCTAssertEqual(
            rule(for: work.fullDisplayName).retargeted(among: browsers).targetBrowserEntryId, work.id)
    }

    func testRuleForAProfileThatIsGoneKeepsItsTarget() {
        let rule = rule(for: work.fullDisplayName)
        XCTAssertEqual(rule.retargeted(among: [chrome]), rule)
        XCTAssertEqual(rule.retargeted(among: []), rule)
    }

    func testRuleForARenamedAppFindsItsOnlyKindOfEntry() {
        let rule = rule(for: "My Chrome")
        XCTAssertEqual(
            rule.retargeted(among: [firefox, chrome]).targetBrowserEntryId, chrome.id)
        XCTAssertEqual(rule.retargeted(among: [chrome, work]), rule)
    }

    /// The data folder of another entry can hold another profile with that name.
    func testRuleForItsOwnProfileStaysOutOfTheDataFolderOfAnotherEntry() {
        var personal = chrome
        personal.userDataDirectory = "/tmp/Personal"
        var rule = rule(for: "My Chrome")
        XCTAssertEqual(rule.retargeted(among: [personal]).targetBrowserEntryId, personal.id)
        rule.ruleProfileId = "Default"
        XCTAssertEqual(rule.retargeted(among: [personal]), rule)
        XCTAssertEqual(rule.retargeted(among: [chrome]).targetBrowserEntryId, chrome.id)
    }

    func testRuleForAnAppWithoutAnEntryTargetsTheApp() {
        XCTAssertNil(rule(for: "Chrome").retargeted(among: [firefox]).targetBrowserEntryId)
    }

    func testRuleKeepsAnEntryThatIsOnlyDisabled() {
        var disabled = work
        disabled.enabled = false
        var rule = rule(for: work.fullDisplayName)
        rule.targetBrowserEntryId = disabled.id
        XCTAssertEqual(rule.retargeted(among: [chrome, disabled]), rule)
    }
}
