import SwiftUI
import XCTest
@testable import Yojam

@MainActor
final class LineListEditorTests: XCTestCase {
    private final class Model: ObservableObject {
        @Published var lines = ["utm_source", "fbclid"]
    }

    private struct Host: View {
        @ObservedObject var model: Model
        var body: some View { LineListEditor(lines: $model.lines) }
    }

    private func textView(in view: NSView) -> NSTextView? {
        if let textView = view as? NSTextView { return textView }
        return view.subviews.lazy.compactMap { self.textView(in: $0) }.first
    }

    private func spin() {
        RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }

    /// The window is never ordered onto the screen.
    private func makeEditor(_ model: Model) throws -> (NSWindow, NSTextView) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 300, height: 120),
            styleMask: .titled, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: Host(model: model))
        spin()
        let editor = try XCTUnwrap(textView(in: window.contentView!))
        window.makeFirstResponder(editor)
        editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
        return (window, editor)
    }

    func testReturnAtTheEndStartsANewEntry() throws {
        let model = Model()
        let (window, editor) = try makeEditor(model)
        defer { window.close() }

        editor.insertText("\n", replacementRange: editor.selectedRange())
        spin()
        editor.insertText("gclid", replacementRange: editor.selectedRange())
        spin()

        XCTAssertEqual(model.lines, ["utm_source", "fbclid", "gclid"])
    }

    func testAnOutsideChangeReplacesTheText() throws {
        let model = Model()
        let (window, editor) = try makeEditor(model)
        defer { window.close() }

        model.lines = ["ref"]
        spin()

        XCTAssertEqual(editor.string, "ref")
    }
}
