import AppKit
import XCTest
@testable import Yojam

final class PickerFocusTests: XCTestCase {
    func testAShortcutCountsWhileHeldAndJustAfterwards() {
        var shortcuts = ShortcutTracker()
        XCTAssertFalse(shortcuts.isInUse(at: 10))
        shortcuts.modifiersChanged(to: .command, at: 10)
        XCTAssertTrue(shortcuts.isInUse(at: 60))
        shortcuts.modifiersChanged(to: [], at: 60)
        XCTAssertTrue(shortcuts.isInUse(at: 60.1))
        XCTAssertFalse(shortcuts.isInUse(at: 62))
    }

    func testReleasingTheKeyOfACommandClickIsNotAShortcut() {
        var shortcuts = ShortcutTracker()
        shortcuts.modifiersChanged(to: [], at: 10)
        XCTAssertFalse(shortcuts.isInUse(at: 10.1))
    }

    func testShiftAloneIsNotAShortcut() {
        var shortcuts = ShortcutTracker()
        shortcuts.modifiersChanged(to: .shift, at: 10)
        XCTAssertFalse(shortcuts.isInUse(at: 10.1))
    }
}
