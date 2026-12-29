import XCTest
@testable import Yojam

/// The texts below are what Chrome 159 sent and what its accessibility tree held.
final class SelectedLinkReaderTests: XCTestCase {
    private func isSame(_ sent: String, _ found: String) -> Bool {
        SelectedLinkReader.comparable(sent) == SelectedLinkReader.comparable(found)
    }

    func testTheSameSelectionMatchesDespiteBulletsIconsAndSpacing() {
        XCTAssertTrue(isSame("One\nTwo", "• One• Two"))
        XCTAssertTrue(isSame("generated", "generated ↗"))
        XCTAssertTrue(isSame("★ Star", " Star"))
        XCTAssertTrue(isSame("Title\nFirst line", "TitleFirst\u{A0}line"))
        XCTAssertTrue(isSame("文書 📄", "文書"))
    }

    func testAnOlderSelectionDoesNotMatch() {
        XCTAssertFalse(isSame("item 19999", "shadow link"))
        XCTAssertFalse(isSame("item 2", "item 1"))
        XCTAssertFalse(isSame("👍", "👎"))
    }

    func testStyleSheetTextAroundTheSelectionIsAccepted() {
        XCTAssertTrue(SelectedLinkReader.containsText("Report", "External: Report"))
        XCTAssertFalse(SelectedLinkReader.containsText("Report", "Invoice"))
        XCTAssertFalse(SelectedLinkReader.containsText("Report", ""))
    }
}
