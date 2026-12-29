import AppKit
import XCTest
@testable import Yojam

final class LinkEventTests: XCTestCase {
    private func event(_ object: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kInternetEventClass), eventID: AEEventID(kAEGetURL),
            targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID))
        event.setParam(object, forKeyword: keyDirectObject)
        return event
    }

    private func links(_ object: NSAppleEventDescriptor) -> [String] {
        AppDelegate.links(in: event(object)).map(\.absoluteString)
    }

    func testReadsOneLink() {
        XCTAssertEqual(links(NSAppleEventDescriptor(string: "https://a.example")), ["https://a.example"])
    }

    func testReadsEveryLinkOfAList() {
        let list = NSAppleEventDescriptor.list()
        for (index, link) in ["https://a.example", "", "https://b.example"].enumerated() {
            list.insert(NSAppleEventDescriptor(string: link), at: index + 1)
        }
        XCTAssertEqual(links(list), ["https://a.example", "https://b.example"])
        XCTAssertEqual(links(.list()), [])
    }
}
