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

    func testAlwaysRouteDoesNotAskAgainAboutALinkThatYojamOpenedInFirefox() throws {
        var links = LinksOpenedInFirefox()
        let start = Date()
        links.add(URL(string: "HTTPS://Example.com?q=1")!, bundleIdentifier: "org.mozilla.firefox", at: start)
        links.add(URL(string: "https://zen.example/a")!, bundleIdentifier: "app.zen-browser.zen", at: start)
        links.add(URL(string: "https://chrome.example/")!, bundleIdentifier: "com.google.Chrome", at: start)

        let back = try request("https%3A%2F%2Fexample.com%2F%3Fq%3D1")
        XCTAssertTrue(links.sendsBack(back, at: start.addingTimeInterval(4)))
        XCTAssertFalse(links.sendsBack(back, at: start.addingTimeInterval(6)))
        XCTAssertTrue(links.sendsBack(try request("https%3A%2F%2Fzen.example%2Fa"), at: start))

        // The toolbar button sends the page on, for example out of the wrong browser.
        XCTAssertFalse(links.sendsBack(
            try request("https%3A%2F%2Fexample.com%2F%3Fq%3D1", automatic: false), at: start))
        XCTAssertFalse(links.sendsBack(try request("https%3A%2F%2Fexample.com%2Fother"), at: start))
        // Yojam opened it in another browser, and must do so again.
        XCTAssertFalse(links.sendsBack(try request("https%3A%2F%2Fchrome.example%2F"), at: start))
    }
}
