import XCTest
@testable import Yojam
import YojamCore

final class RecentlyOpenedLinksTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
    private let start = Date()

    override func setUpWithError() throws {
        for (app, program, bundleIdentifier) in [
            ("Fork.app", "XUL", "org.example.fork"), ("Safari.app", "Safari", "com.apple.Safari"),
            ("Wrapper.app", "Wrapper", "com.example.wrapper"),
        ] {
            let contents = folder.appendingPathComponent(app + "/Contents")
            try FileManager.default.createDirectory(
                at: contents.appendingPathComponent("MacOS/" + program), withIntermediateDirectories: true)
            try NSDictionary(dictionary: ["CFBundleIdentifier": bundleIdentifier])
                .write(to: contents.appendingPathComponent("Info.plist"))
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
        XCTAssertTrue(links.takeReturn(back, at: start))
    }

    /// The user can open a link again. Another browser keeps it, but any other app or
    /// script can pass it on to Firefox, and then it would go to and fro for ever.
    func testOnlyAnAppThatCanPassALinkOnToFirefoxCausesAReturn() throws {
        for (app, auto, seconds, isReturn) in [
            ("Fork.app", "1", 4.0, true), ("Fork.app", "1", 5, false),
            ("Fork.app", "returned", 59, true), ("Fork.app", "returned", 60, false),
            ("Wrapper.app", "1", 4, true), ("Wrapper.app", "returned", 59, true),
            ("start-firefox.sh", "1", 4, true), ("start-firefox.sh", "returned", 59, true),
            ("Safari.app", "1", 1, false), ("Safari.app", "returned", 1, false),
        ] {
            var links = RecentlyOpenedLinks()
            let back = try request("https://example.com/", auto: auto)
            add("https://example.com/", to: &links, in: app)
            XCTAssertEqual(
                links.takeReturn(back, at: start + seconds), isReturn, "\(app) \(auto) \(seconds)")
            XCTAssertFalse(links.takeReturn(back, at: start + seconds))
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
