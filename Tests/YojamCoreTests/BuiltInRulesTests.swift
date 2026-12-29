import XCTest
import YojamCore

final class BuiltInRulesTests: XCTestCase {
    private func target(_ url: String, rules: [Rule] = BuiltInRules.all) -> String? {
        RuleMatcher.firstMatch(url: URL(string: url)!, rules: rules)?.rule.targetBundleId
    }

    func testFigmaBoardsSlidesAndWhatsAppGroupInvitesHaveRules() {
        XCTAssertEqual(target("https://www.figma.com/board/abc/Plan"), "com.figma.Desktop")
        XCTAssertEqual(target("https://figma.com/slides/abc/Talk"), "com.figma.Desktop")
        XCTAssertNil(target("https://notfigma.com/board/abc"))
        XCTAssertEqual(target("https://chat.whatsapp.com/AbCdEf"), "net.whatsapp.WhatsApp")
    }

    func testZoomRulesMatchOnlyZoomHosts() {
        for url in [
            "https://zoom.us/j/123", "https://us02web.zoom.us/j/123?pwd=x",
            "https://acme.zoom.us/my/room", "https://ZOOM.us/j/1",
            "https://example.zoom.us/w/12345?tk=x",
        ] {
            XCTAssertEqual(target(url), "us.zoom.xos", url)
        }
        for url in [
            "https://notzoom.us/j/1", "https://zoom.us.evil.example/j/1",
            "https://evil.example/login?x=zoom.us/j/1",
            "https://evil.example/https://zoom.us/my/a",
        ] {
            XCTAssertNil(target(url), url)
        }
    }

    func testSavedZoomRulesMoveToTheNewPatternAndKeepUserChoices() throws {
        var saved = Rule(
            id: BuiltInRules.all[0].id, name: "My Zoom", enabled: false,
            matchType: .urlContains, pattern: "zoom.us/j/",
            targetBundleId: "com.google.Chrome", targetAppName: "Chrome",
            isBuiltIn: true, priority: 7)
        let merged = BuiltInRules.merged(saved: [saved], deletedIds: [])
        let upgraded = try XCTUnwrap(merged.first { $0.id == saved.id })
        XCTAssertEqual(upgraded.matchType, BuiltInRules.all[0].matchType)
        XCTAssertEqual(upgraded.pattern, BuiltInRules.all[0].pattern)
        XCTAssertFalse(upgraded.enabled)
        XCTAssertEqual(upgraded.targetBundleId, "com.google.Chrome")
        XCTAssertEqual(upgraded.priority, 7)

        saved.pattern = "zoom.us/j/999"
        let edited = BuiltInRules.merged(saved: [saved], deletedIds: [])
        XCTAssertEqual(edited.first { $0.id == saved.id }?.pattern, "zoom.us/j/999")
    }

    /// A drag numbers all rules anew, so a user's rule can have a higher number
    /// than a built-in that a later version adds.
    func testNewBuiltInRulesRankBehindTheSavedOnes() throws {
        let added = BuiltInRules.all.filter {
            ["Figma (FigJam)", "Figma (Slides)", "Zoom Webinars"].contains($0.name)
        }
        XCTAssertEqual(added.count, 3)
        var saved = BuiltInRules.all.filter { !added.contains($0) }
        saved.append(Rule(
            name: "Work", matchType: .domainSuffix, pattern: "figma.com",
            targetBundleId: "com.example.work", targetAppName: "Work"))
        for index in saved.indices { saved[index].priority = (index + 1) * 10 }

        let merged = RuleOrdering.sorted(BuiltInRules.merged(saved: saved, deletedIds: []))
        XCTAssertEqual(merged.map(\.name), saved.map(\.name) + added.map(\.name))
        XCTAssertEqual(target("https://figma.com/board/abc", rules: merged), "com.example.work")

        // The user deleted all the built-ins that the older version had.
        let work = try XCTUnwrap(saved.last)
        let deleted = Set(saved.dropLast().map(\.id))
        XCTAssertEqual(
            RuleOrdering.sorted(BuiltInRules.merged(saved: [work], deletedIds: deleted)).first, work)

        // A list without any trace of built-ins did not come from an older version.
        let own = [Rule(name: "All", matchType: .all, pattern: "", targetBundleId: "com.example.work",
                        targetAppName: "Work", priority: 1_000)]
        XCTAssertEqual(
            Array(BuiltInRules.merged(saved: own, deletedIds: []).dropFirst()), BuiltInRules.all)
    }

    func testTheHighestPriorityLeavesNoNumberForANewBuiltIn() {
        var last = BuiltInRules.all[0]
        last.priority = .max
        let merged = BuiltInRules.merged(saved: [last], deletedIds: [])
        XCTAssertEqual(RuleOrdering.sorted(merged).first, last)
        XCTAssertEqual(merged.count, BuiltInRules.all.count)
    }
}
