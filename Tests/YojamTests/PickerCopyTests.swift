import SwiftUI
import XCTest
@testable import Yojam
import YojamCore

@MainActor
final class PickerCopyTests: XCTestCase {
    private func copyButton(under element: NSObject) -> NSObject? {
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        if value("accessibilityLabel") as? String == "Copy URL" { return element }
        for child in value("accessibilityChildren") as? [NSObject] ?? [] {
            if let button = copyButton(under: child) { return button }
        }
        return nil
    }

    func testCopyButtonInvokesCopyWithoutOpeningABrowser() throws {
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 280, height: 200),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var copies = 0
        let entry = BrowserEntry(bundleIdentifier: "com.example.browser", displayName: "Browser")
        let queue = PickerQueue()
        for address in ["https://example.com/" + String(repeating: "a", count: 300), "https://next.example"] {
            let url = URL(string: address)!
            _ = queue.add(PickerRequest(
                link: IncomingLinkRequest(url: url, origin: .defaultHandler), url: url,
                entries: [entry], preselectedIndex: 0, isEmail: false, matchReason: nil,
                matchedRule: nil, bypassTransformations: false,
                authenticationSessionID: nil, deduplicationKey: address))
        }
        let view = PickerContentView(
            url: try XCTUnwrap(queue.current?.url),
            entries: [entry], selectedIndex: 0,
            metrics: PickerMetrics(layout: .smallHorizontal, count: 1),
            queue: queue, onSelect: { _ in XCTFail("Opened a browser") },
            onCopy: { copies += 1 }, onDismiss: { XCTFail("Skipped the link") })
        window.contentView = NSHostingView(rootView: view)
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        let button = try XCTUnwrap(copyButton(under: window.contentView!))
        XCTAssertEqual((button as AnyObject).accessibilityPerformPress?(), true)
        XCTAssertEqual(copies, 1)
        XCTAssertEqual(queue.waiting.first?.url.host, "next.example")
    }
}
