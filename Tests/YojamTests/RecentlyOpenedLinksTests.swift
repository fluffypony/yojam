import XCTest
@testable import Yojam
import YojamCore

final class RecentlyOpenedLinksTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
    private let start = Date()

    override func setUpWithError() throws {
        for program in ["Fork.app/Contents/MacOS/XUL", "Other.app/Contents/MacOS/Other"] {
            try FileManager.default.createDirectory(
                at: folder.appendingPathComponent(program), withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: folder)
    }

    /// Always Route sends "1", and "returned" for a link that it has seen in another tab.
    private func request(_ address: String, auto: String? = "1") throws -> IncomingLinkRequest {
        let command = try XCTUnwrap(YojamCommand.buildRoute(
            target: try XCTUnwrap(URL(string: address)),
            source: SourceAppSentinel.firefoxExtension, auto: auto))
        guard case .route(let request) = YojamCommand.parse(command) else {
            throw URLError(.badURL)
        }
        return request
    }

    private func add(
        _ address: String, to links: inout RecentlyOpenedLinks,
        in app: String = "Fork.app", with arguments: [String]? = nil
    ) {
        let url = URL(string: address)!
        links.add(url, in: arguments.map(LaunchPayload.arguments) ?? .link(url),
                  appURL: folder.appendingPathComponent(app), at: start)
    }

    func testAlwaysRouteDoesNotAskAgainAboutALinkThatYojamOpenedInFirefox() throws {
        var links = RecentlyOpenedLinks()
        let back = try request("https://example.com/?q=1")
        add("HTTPS://Example.com:443?q=1", to: &links)
        // The toolbar button sends the page on, for example out of the wrong browser.
        XCTAssertFalse(links.takeReturn(try request("https://example.com/?q=1", auto: nil), at: start))
        XCTAssertFalse(links.takeReturn(try request("https://example.com/other"), at: start))
        XCTAssertTrue(links.takeReturn(back, at: start + 4))
        // Later it is more likely a click.
        add("https://example.com/?q=1", to: &links)
        XCTAssertFalse(links.takeReturn(back, at: start + 6))
    }

    /// The user can open the same link in a second tab, and then it is no return.
    func testALinkThatFirefoxHasSeenInAnotherTabIsAReturnOnlyIfYojamOpenedIt() throws {
        var links = RecentlyOpenedLinks()
        let maybeBack = try request("https://example.com/", auto: "returned")
        for (app, seconds, isReturn) in [
            ("Fork.app", 50.0, true), ("Fork.app", 61, false),
            // A wrapper app or a script can start Firefox. Without the first answer,
            // the link would go to and fro for ever.
            ("Other.app", 4, true), ("start-firefox.sh", 4, true), ("Other.app", 6, false),
        ] {
            add("https://example.com/", to: &links, in: app)
            XCTAssertEqual(links.takeReturn(maybeBack, at: start + seconds), isReturn, app)
            XCTAssertFalse(links.takeReturn(maybeBack, at: start + seconds), app)
        }
    }

    /// A page that the user loads again goes to Yojam again.
    func testEachOpenedLinkComesBackOnce() throws {
        var links = RecentlyOpenedLinks()
        let back = try request("https://example.com/")
        add("https://example.com/", to: &links)
        add("https://example.com/", to: &links)
        XCTAssertEqual((1...3).map { _ in links.takeReturn(back, at: start) }, [true, true, false])
    }

    /// A Finicky rule can start the browser without the link.
    func testALaunchWithoutTheLinkIsNotAnOpenedLink() throws {
        var links = RecentlyOpenedLinks()
        let back = try request("https://example.com/")
        add("https://example.com/", to: &links, with: ["-P", "work"])
        XCTAssertFalse(links.takeReturn(back, at: start))
        add("https://example.com/", to: &links, with: ["-P", "work", "https://example.com/"])
        XCTAssertTrue(links.takeReturn(back, at: start))
    }
}
