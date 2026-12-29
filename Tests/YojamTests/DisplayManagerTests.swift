import AppKit
import XCTest
@testable import Yojam

final class DisplayManagerTests: XCTestCase {
    override func setUp() async throws {
        // Core Graphics answers questions about displays only after this.
        _ = await NSApplication.shared
    }

    func testWindowGoesToTheTopLeftCornerOfTheDisplay() throws {
        let display = try XCTUnwrap(DisplayManager.availableDisplays().first, "needs a display")
        let main = try XCTUnwrap(DisplayManager.windowOrigin(onDisplayUUID: display.id))
        // The first screen is the main one, and positions start at its corner.
        XCTAssertEqual(main, CGPoint(x: 40, y: 40))
    }

    func testADisplayThatIsNotConnectedHasNoPosition() {
        XCTAssertNil(DisplayManager.windowOrigin(
            onDisplayUUID: "11111111-2222-3333-4444-555555555555"))
        XCTAssertNil(DisplayManager.windowOrigin(onDisplayUUID: ""))
    }
}
