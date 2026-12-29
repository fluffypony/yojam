import XCTest
@testable import Yojam
import YojamCore

@MainActor
final class PickerQueueTests: XCTestCase {
    private func request(_ address: String, session: UUID? = nil) -> PickerRequest {
        let url = URL(string: address)!
        return PickerRequest(
            link: IncomingLinkRequest(url: url, origin: .defaultHandler),
            url: url, entries: [], preselectedIndex: 0, isEmail: false, matchReason: nil,
            matchedRule: nil, bypassTransformations: false,
            authenticationSessionID: session, deduplicationKey: address)
    }

    func testLinksAreAskedAboutInOrder() {
        let queue = PickerQueue()
        XCTAssertEqual(queue.add(request("https://a.example"))?.deduplicationKey, "https://a.example")
        XCTAssertNil(queue.add(request("https://b.example")))
        XCTAssertNil(queue.add(request("https://c.example")))
        XCTAssertEqual(queue.waiting.count, 2)

        XCTAssertEqual(queue.advance()?.deduplicationKey, "https://b.example")
        XCTAssertEqual(queue.advance()?.deduplicationKey, "https://c.example")
        XCTAssertNil(queue.advance())
        XCTAssertNotNil(queue.add(request("https://a.example")))
    }

    func testALinkThatIsAlreadyAskedAboutIsNotQueuedAgain() {
        let queue = PickerQueue()
        for address in ["https://a.example", "https://a.example", "https://b.example", "https://b.example"] {
            _ = queue.add(request(address))
        }
        XCTAssertEqual(queue.waiting.map(\.deduplicationKey), ["https://b.example"])
    }

    func testTheSameLinkWithOtherOptionsIsAnotherRequest() throws {
        func key(_ options: String) throws -> String {
            let command = "yojam://route?url=https%3A%2F%2Fa.example\(options)"
            guard case .route(let link) = YojamCommand.parse(URL(string: command)!) else {
                throw URLError(.badURL)
            }
            return AppDelegate.routingDeduplicationKey(url: link.url, request: link)
        }
        let options = [
            "", "&pick=1", "&container=Work", "&container=Home", "&private=1", "&browser=com.apple.Safari"
        ]
        XCTAssertEqual(try Set(options.map(key)).count, options.count)
        XCTAssertEqual(try key("&container=Work"), try key("&container=Work"))
    }

    func testACancelledSignInLeavesTheQueue() {
        let queue = PickerQueue()
        let session = UUID()
        _ = queue.add(request("https://a.example"))
        _ = queue.add(request("https://signin.example", session: session))
        _ = queue.add(request("https://b.example"))

        queue.cancel(authenticationSessionID: session)

        XCTAssertEqual(queue.waiting.map(\.deduplicationKey), ["https://b.example"])
    }

    func testLeavingGivesUpTheWaitingLinks() {
        let queue = PickerQueue()
        for address in ["https://a.example", "https://b.example"] { _ = queue.add(request(address)) }

        XCTAssertEqual(queue.removeWaiting().map(\.deduplicationKey), ["https://b.example"])

        XCTAssertNil(queue.advance())
    }
}
