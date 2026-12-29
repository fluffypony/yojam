import ApplicationServices
import Foundation

/// Finds the address behind the selected link in a browser.
///
/// Chromium browsers give the Services menu only the text of a link. A
/// right-click selects the whole link, though, so their accessibility tree
/// still leads to its address. This needs Accessibility access.
enum SelectedLinkReader {
    private struct Selection {
        let text: String
        let link: URL?
    }

    /// - Parameter text: The selected text that the browser sent. The browser
    ///   updates its accessibility tree after the page, so a selection with
    ///   other text can be an old one that leads to the wrong link.
    static func link(in processIdentifier: pid_t, selectedText text: String) async -> URL? {
        guard AXIsProcessTrusted() else { return nil }
        let app = AXUIElementCreateApplication(processIdentifier)
        // Chromium starts to build its accessibility tree at this question.
        _ = attribute(kAXRoleAttribute, of: app)

        let deadline = ContinuousClock.now + .seconds(2)
        var selection: Selection?
        while ContinuousClock.now < deadline {
            if let focused = element(kAXFocusedUIElementAttribute, of: app) {
                // Only web content has text markers. The address bar has none.
                guard let current = webSelection(in: focused) else { return nil }
                if comparable(current.text) == comparable(text) { return current.link }
                selection = current
            }
            try? await Task.sleep(for: .milliseconds(30))
        }
        // The tree had time to settle, so the rest is text from a style sheet.
        guard let selection, containsText(selection.text, text) else { return nil }
        return selection.link
    }

    /// The two texts differ in white space, list bullets and icons.
    static func comparable(_ text: String) -> String {
        let words = text.lowercased().filter { $0.isLetter || $0.isNumber }
        return words.isEmpty ? text.filter { !$0.isWhitespace } : words
    }

    static func containsText(_ first: String, _ second: String) -> Bool {
        let first = comparable(first), second = comparable(second)
        return !first.isEmpty && !second.isEmpty
            && (first.contains(second) || second.contains(first))
    }

    // MARK: - Accessibility tree

    private static func webSelection(in focused: AXUIElement) -> Selection? {
        guard let value = attribute("AXSelectedTextMarkerRange", of: focused),
              CFGetTypeID(value) == AXTextMarkerRangeGetTypeID() else { return nil }
        let range = value as! AXTextMarkerRange
        let text = attribute("AXStringForTextMarkerRange", of: focused, for: range) as? String
        let ends = [AXTextMarkerRangeCopyStartMarker(range), AXTextMarkerRangeCopyEndMarker(range)]
        let link = ends.lazy
            .compactMap { asElement(attribute("AXUIElementForTextMarker", of: focused, for: $0)) }
            .compactMap(enclosingLink)
            .first
        return Selection(text: text ?? "", link: link)
    }

    private static func enclosingLink(of element: AXUIElement) -> URL? {
        var current: AXUIElement? = element
        while let candidate = current {
            switch attribute(kAXRoleAttribute, of: candidate) as? String {
            case "AXLink": return attribute(kAXURLAttribute, of: candidate) as? URL
            case "AXWebArea", nil: return nil
            default: current = self.element(kAXParentAttribute, of: candidate)
            }
        }
        return nil
    }

    private static func attribute(_ name: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyAttributeValue(element, name as CFString, &value)
        return value
    }

    private static func attribute(
        _ name: String, of element: AXUIElement, for parameter: CFTypeRef
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        AXUIElementCopyParameterizedAttributeValue(element, name as CFString, parameter, &value)
        return value
    }

    private static func element(_ name: String, of element: AXUIElement) -> AXUIElement? {
        asElement(attribute(name, of: element))
    }

    private static func asElement(_ value: CFTypeRef?) -> AXUIElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
