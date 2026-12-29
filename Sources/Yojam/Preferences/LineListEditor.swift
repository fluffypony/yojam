import SwiftUI

/// A text editor for a list with one item per line.
///
/// The editor keeps its own text. Writing the cleaned list straight back into
/// it would delete the empty line that Return has just made.
struct LineListEditor: View {
    @Binding var lines: [String]
    @State private var text: String

    init(lines: Binding<[String]>) {
        _lines = lines
        _text = State(initialValue: lines.wrappedValue.joined(separator: "\n"))
    }

    var body: some View {
        TextEditor(text: $text)
            .onChange(of: text) { _, newText in
                let parsed = Self.parse(newText)
                if parsed != lines { lines = parsed }
            }
            // Reset to Defaults, "Don't show" and config imports change the
            // list from outside.
            .onChange(of: lines) { _, newLines in
                if Self.parse(text) != newLines {
                    text = newLines.joined(separator: "\n")
                }
            }
    }

    static func parse(_ text: String) -> [String] {
        text.components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}
