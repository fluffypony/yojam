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
}
