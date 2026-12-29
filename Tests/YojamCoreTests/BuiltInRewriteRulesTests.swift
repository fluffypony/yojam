import XCTest
import YojamCore

final class BuiltInRewriteRulesTests: XCTestCase {
    private var enabled: [URLRewriteRule] {
        BuiltInRewriteRules.all.map { rule in
            var rule = rule
            rule.enabled = true
            return rule
        }
    }

    private func rewrite(_ url: String) -> String {
        URLRewriteEngine.apply(enabled, to: URL(string: url)!).absoluteString
    }

    func testRewritesOnlyTheLinkItself() {
        XCTAssertEqual(rewrite("https://reddit.com/r/swift"), "https://old.reddit.com/r/swift")
        XCTAssertEqual(rewrite("https://medium.com/@a/b"), "https://scribe.rip/@a/b")
        for url in [
            "https://web.archive.org/web/2024/https://reddit.com/r/swift",
            "https://e.com/?u=https://medium.com/@a/b",
            "https://e.com/?u=https://x.com/a",
            "https://e.com/?u=https://twitter.com/a",
        ] {
            XCTAssertEqual(rewrite(url), url)
        }
    }

    func testAnchorsSavedCopiesAndLeavesEditedOnes() {
        var saved = BuiltInRewriteRules.all[2]
        saved.enabled = true
        saved.matchPattern = String(saved.matchPattern.dropFirst())
        XCTAssertEqual(
            BuiltInRewriteRules.current(saved).matchPattern,
            BuiltInRewriteRules.all[2].matchPattern)
        XCTAssertTrue(BuiltInRewriteRules.current(saved).enabled)

        saved.matchPattern = "reddit"
        XCTAssertEqual(BuiltInRewriteRules.current(saved).matchPattern, "reddit")
    }
}
