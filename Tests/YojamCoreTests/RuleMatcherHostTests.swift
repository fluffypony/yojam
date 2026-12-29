import XCTest
import YojamCore

final class RuleMatcherHostTests: XCTestCase {
    private func matches(_ type: MatchType, _ pattern: String, _ url: String) -> Bool {
        let rule = Rule(
            name: "", matchType: type, pattern: pattern,
            targetBundleId: "b", targetAppName: "B")
        return RuleMatcher.evaluate(url: URL(string: url)!, against: rule).matched
    }

    func testPrefixRulesStopAtTheEndOfTheHost() {
        for type in [MatchType.urlPrefix, .hostPathPrefix] {
            XCTAssertFalse(matches(type, "github.com", "https://github.com.evil.example/x"))
            XCTAssertFalse(matches(type, "github.com", "https://github.community/"))
            XCTAssertFalse(matches(type, "https://google.com/", "https://google.com.au/x"))
            XCTAssertTrue(matches(type, "github.com", "https://github.com"))
            XCTAssertTrue(matches(type, "github.com", "https://GitHub.com/Acme"))
            XCTAssertTrue(matches(type, "github.com", "https://github.com:8443/a"))
            XCTAssertTrue(matches(type, "github.com/acme", "https://github.com/acme-tools/x"))
        }
        XCTAssertFalse(matches(.urlPrefix, "google.com", "https://google.com:x@evil.example/"))
        XCTAssertTrue(matches(.urlPrefix, "github.com?", "https://github.com?tab=1"))
    }

    func testPrefixRulesKeepAPatternThatEndsMidHost() {
        XCTAssertTrue(matches(.urlPrefix, "192.168.", "http://192.168.1.10/admin"))
        XCTAssertTrue(matches(.hostPathPrefix, "192.168.", "http://192.168.1.10/admin"))
        XCTAssertTrue(matches(.urlPrefix, "localhost:", "http://localhost:3000/"))
    }

    func testTrailingSlashLimitsThePathToThatSegment() {
        for type in [MatchType.urlPrefix, .hostPathPrefix] {
            XCTAssertTrue(matches(type, "github.com/acme/", "https://github.com/acme"))
            XCTAssertTrue(matches(type, "github.com/acme/", "https://github.com/acme/repo"))
            XCTAssertFalse(matches(type, "github.com/acme/", "https://github.com/acme-evil/x"))
        }
    }

    func testPrefixRulesForOtherSchemesStayLiteral() {
        XCTAssertTrue(matches(.urlPrefix, "mailto:boss@", "mailto:boss@acme.com"))
        XCTAssertTrue(matches(.urlPrefix, "file:///Users/me/", "file:///Users/me/a.html"))
        XCTAssertTrue(matches(.urlPrefix, "https://", "https://example.com"))
    }

    func testHostPathPrefixAcceptsAPortAndEscapes() {
        XCTAssertTrue(matches(.hostPathPrefix, "e.com:8080/", "https://e.com:8080/x"))
        XCTAssertFalse(matches(.hostPathPrefix, "e.com:8080", "https://e.com:9090/x"))
        XCTAssertFalse(matches(.hostPathPrefix, "e.com:8080", "https://e.com/x"))
        XCTAssertTrue(matches(.hostPathPrefix, "e.com/a%20b", "https://e.com/a%20b"))
        XCTAssertTrue(matches(.hostPathPrefix, "e.com/a b", "https://e.com/a%20b/c"))
        XCTAssertTrue(matches(.hostPathPrefix, "[::1]:8080", "http://[::1]:8080/x"))
    }

    func testUnicodeAndPunycodeHostsMatchEachOther() {
        for url in [
            "https://bücher.de/x", "https://xn--bcher-kva.de/x", "https://b%C3%BCcher.de/x",
        ] {
            for host in ["bücher.de", "BÜCHER.de", "xn--bcher-kva.de"] {
                for type in [MatchType.domain, .domainSuffix, .urlPrefix, .hostPathPrefix] {
                    XCTAssertTrue(matches(type, host, url), "\(type) \(host) \(url)")
                }
            }
        }
        XCTAssertTrue(matches(.domainSuffix, "bücher.de", "https://shop.bücher.de/"))
    }
}
