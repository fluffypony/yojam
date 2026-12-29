import SwiftUI
import XCTest
@testable import Yojam

@MainActor
final class ThemeToggleAccessibilityTests: XCTestCase {
    /// SwiftUI's accessibility nodes answer the selectors but do not conform
    /// to `NSAccessibilityProtocol`.
    private func labels(under element: NSObject) -> [String] {
        func value(_ name: String) -> Any? {
            let selector = NSSelectorFromString(name)
            guard element.responds(to: selector) else { return nil }
            return element.perform(selector)?.takeUnretainedValue()
        }
        let own = (value("accessibilityLabel") as? String).map { [$0] } ?? []
        let children = value("accessibilityChildren") as? [NSObject] ?? []
        return own + children.flatMap { labels(under: $0) }
    }

    func testSwitchIsNamedAfterItsSetting() {
        NSApplication.shared.accessibilitySetValue(
            true, forAttribute: NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface"))
        // The window is never ordered onto the screen.
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(
            rootView: ThemeToggle("Launch at Login", isOn: .constant(true)))
        RunLoop.current.run(until: Date().addingTimeInterval(0.5))

        XCTAssertEqual(labels(under: window.contentView!), ["Launch at Login"])
    }
}
