import XCTest
import YojamCore

final class URLTrackerStripperTests: XCTestCase {
    private func strip(_ url: String) -> String {
        URLTrackerStripper.strip(URL(string: url)!, parameters: ["utm_source", "fbclid"]).absoluteString
    }

    func testKeepsTheEncodingOfOtherParameters() {
        XCTAssertEqual(
            strip("https://e.com/f?sig=ab%2Bcd%2Fef%3D%3D&utm_source=x&q=a+b%20c"),
            "https://e.com/f?sig=ab%2Bcd%2Fef%3D%3D&q=a+b%20c")
        XCTAssertEqual(
            strip("https://u@xn--bcher-kva.de:8443/a%2Fb?next=https%3A%2F%2Fa.com%2F&fbclid=1#x%20y"),
            "https://u@xn--bcher-kva.de:8443/a%2Fb?next=https%3A%2F%2Fa.com%2F#x%20y")
    }

    func testMatchesNamesIgnoringCaseAndEscapes() {
        XCTAssertEqual(strip("https://e.com/?UTM_Source=x&utm%5Fsource=y"), "https://e.com/")
        XCTAssertEqual(strip("https://e.com/?a&&b=1&fbclid"), "https://e.com/?a&&b=1")
    }

    func testLeavesAURLWithoutTrackersUntouched() {
        XCTAssertEqual(strip("https://e.com/?q=%2B#f"), "https://e.com/?q=%2B#f")
        XCTAssertEqual(strip("https://e.com/path"), "https://e.com/path")
    }
}
