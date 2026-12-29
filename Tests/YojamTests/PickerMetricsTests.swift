import SwiftUI
import XCTest
@testable import Yojam
@testable import YojamCore

@MainActor
final class PickerMetricsTests: XCTestCase {
    private func resolve(
        _ layout: PickerLayout, count: Int, threshold: Int = 8, screenWidth: CGFloat = 1512
    ) -> PickerLayout {
        PickerMetrics.resolve(
            layout, count: count, verticalThreshold: threshold, screenWidth: screenWidth)
    }

    func testAutoBecomesAListAboveTheThreshold() {
        XCTAssertEqual(resolve(.auto, count: 8), .bigHorizontal)
        XCTAssertEqual(resolve(.auto, count: 9), .bigVertical)
    }

    func testAutoBecomesAListWhenTheRowFillsTheScreen() {
        XCTAssertEqual(resolve(.auto, count: 15, threshold: 20), .bigHorizontal)
        XCTAssertEqual(resolve(.auto, count: 16, threshold: 20), .bigVertical)
    }

    func testARowThatDoesNotFitBecomesAList() {
        XCTAssertEqual(resolve(.bigHorizontal, count: 19), .bigHorizontal)
        XCTAssertEqual(resolve(.bigHorizontal, count: 20), .bigVertical)
        XCTAssertEqual(resolve(.smallHorizontal, count: 31), .smallHorizontal)
        XCTAssertEqual(resolve(.smallHorizontal, count: 32), .smallVertical)
    }

    func testAListStaysAList() {
        XCTAssertEqual(resolve(.smallVertical, count: 2), .smallVertical)
        XCTAssertEqual(resolve(.bigVertical, count: 60), .bigVertical)
    }

    func testShortRowIsCentredInTheMinimumWidth() {
        let metrics = PickerMetrics(layout: .smallHorizontal, count: 2)
        XCTAssertEqual(metrics.width, 280)
        XCTAssertEqual(metrics.center(ofPreselected: 0).x, 116)
        XCTAssertEqual(metrics.center(ofPreselected: 1).x, 164)
    }

    func testAListOpensWithThePreselectedBrowserInView() {
        for layout in [PickerLayout.smallVertical, .bigVertical] {
            for count in [1, 4, 9, 16, 40] {
                let metrics = PickerMetrics(layout: layout, count: count)
                let top = PickerMetrics.padding + metrics.itemLength / 2
                let bottom = PickerMetrics.padding + metrics.listHeight - metrics.itemLength / 2
                XCTAssertEqual(metrics.center(ofPreselected: 0).y, top)
                XCTAssertEqual(metrics.center(ofPreselected: count - 1).y, bottom)
                for index in 0..<count {
                    let y = metrics.center(ofPreselected: index).y
                    XCTAssertTrue((top...bottom).contains(y), "\(layout) \(index) of \(count)")
                }
            }
        }
    }

    func testTheViewIsAsWideAsItsMetrics() {
        for layout in [PickerLayout.smallHorizontal, .bigHorizontal, .smallVertical, .bigVertical] {
            for count in [1, 2, 6, 12] {
                let entries = (0..<count).map { index in
                    BrowserEntry(
                        bundleIdentifier: "com.example.browser\(index)",
                        displayName: "A browser with quite a long name \(index)")
                }
                let metrics = PickerMetrics(layout: layout, count: count)
                let view = NSHostingView(rootView: PickerContentView(
                    url: URL(string: "https://example.com/" + String(repeating: "a", count: 300))!,
                    entries: entries, selectedIndex: count - 1, metrics: metrics,
                    matchReason: String(repeating: "A long reason. ", count: 20),
                    queue: PickerQueue(), onSelect: { _ in }, onCopy: {}, onDismiss: {}))
                XCTAssertEqual(view.fittingSize.width, metrics.width, "\(layout) with \(count)")
            }
        }
    }
}
