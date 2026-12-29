import XCTest
@testable import Yojam
import YojamCore

final class LinksOpenedInFirefoxTests: XCTestCase {
    private func request(_ address: String, automatic: Bool = true) throws -> IncomingLinkRequest {
        let command = "yojam://route?url=\(address)&source=com.yojam.source.firefox-extension"
            + (automatic ? "&auto=1" : "")
        guard case .route(let request) = YojamCommand.parse(URL(string: command)!) else {
            throw URLError(.badURL)
        }
        return request
    }

    private func add(
        _ address: String, to links: inout LinksOpenedInFirefox,
        in browser: String = "org.mozilla.firefox", with arguments: [String]? = nil, at date: Date
    ) {
        let url = URL(string: address)!
        links.add(url, in: arguments.map(LaunchPayload.arguments) ?? .link(url),
                  bundleIdentifier: browser, at: date)
    }

    func testAlwaysRouteDoesNotAskAgainAboutALinkThatYojamOpenedInFirefox() throws {
        var links = LinksOpenedInFirefox()
        let start = Date()
        let back = try request("https%3A%2F%2Fexample.com%2F%3Fq%3D1")
        add("HTTPS://Example.com?q=1", to: &links, at: start)
        // The toolbar button sends the page on, for example out of the wrong browser.
        XCTAssertFalse(links.takeReturn(
            try request("https%3A%2F%2Fexample.com%2F%3Fq%3D1", automatic: false), at: start))
        XCTAssertFalse(links.takeReturn(try request("https%3A%2F%2Fexample.com%2Fother"), at: start))
        XCTAssertTrue(links.takeReturn(back, at: start.addingTimeInterval(4)))
        add("https://example.com/?q=1", to: &links, at: start)
        XCTAssertFalse(links.takeReturn(back, at: start.addingTimeInterval(6)))

        add("https://zen.example/a", to: &links, in: "app.zen-browser.zen", at: start)
        XCTAssertTrue(links.takeReturn(try request("https%3A%2F%2Fzen.example%2Fa"), at: start))
        // Yojam opened it in another browser, and must do so again.
        add("https://chrome.example/", to: &links, in: "com.google.Chrome", at: start)
        XCTAssertFalse(links.takeReturn(try request("https%3A%2F%2Fchrome.example%2F"), at: start))
    }

    /// A page that the user loads again goes to Yojam again.
    func testEachOpenedLinkComesBackOnce() throws {
        var links = LinksOpenedInFirefox()
        let now = Date()
        let back = try request("https%3A%2F%2Fexample.com%2F")
        add("https://example.com/", to: &links, at: now)
        add("https://example.com/", to: &links, at: now)
        XCTAssertEqual((1...3).map { _ in links.takeReturn(back, at: now) }, [true, true, false])
    }

    /// A Finicky rule can start the browser without the link.
    func testALaunchWithoutTheLinkIsNotAnOpenedLink() throws {
        var links = LinksOpenedInFirefox()
        let now = Date()
        let back = try request("https%3A%2F%2Fexample.com%2F")
        add("https://example.com/", to: &links, with: ["-P", "work"], at: now)
        XCTAssertFalse(links.takeReturn(back, at: now))
        add("https://example.com/", to: &links, with: ["-P", "work", "https://example.com/"], at: now)
        XCTAssertTrue(links.takeReturn(back, at: now))
    }
}
