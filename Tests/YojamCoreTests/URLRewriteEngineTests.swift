import XCTest
import YojamCore

final class URLRewriteEngineTests: XCTestCase {
    private func rewrite(_ url: String, _ match: String, _ replacement: String) -> String {
        let rule = URLRewriteRule(
            name: "r", matchPattern: match, replacement: replacement, isRegex: false)
        return URLRewriteEngine.apply([rule], to: URL(string: url)!).absoluteString
    }

    func testAnUnescapedReplacementDoesNotReencodeExistingEscapes() {
        XCTAssertEqual(
            rewrite("https://e.com/old/a%20b?q=%2B#x%20y", "/old/", "/new page/"),
            "https://e.com/new%20page/a%20b?q=%2B#x%20y")
        XCTAssertEqual(
            rewrite("https://e.com/a%20b", "e.com", "bücher.de"),
            "https://xn--bcher-kva.de/a%20b")
        XCTAssertEqual(
            rewrite("https://e.com/a%20b", "e.com/", "bücher.de/é 100%/"),
            "https://xn--bcher-kva.de/%C3%A9%20100%25/a%20b")
        XCTAssertEqual(
            rewrite("mailto:a@b.com?subject=x%20y", "subject=", "subject=Hi there "),
            "mailto:a@b.com?subject=Hi%20there%20x%20y")
    }
}
