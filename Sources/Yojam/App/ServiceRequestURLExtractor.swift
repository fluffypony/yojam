import AppKit

/// Reads the link destination when a browser supplies its title as plain text
/// and its hyperlink as RTF or HTML through the Services menu.
enum ServiceRequestURLExtractor {
    static func urls(from pasteboard: NSPasteboard) -> [URL] {
        let objects = (pasteboard.readObjects(forClasses: [NSURL.self]) as? [URL]) ?? []
        if !objects.isEmpty { return objects }

        if let items = pasteboard.pasteboardItems, !items.isEmpty {
            return items.flatMap {
                urls(rtf: $0.data(forType: .rtf), html: $0.string(forType: .html),
                     text: $0.string(forType: .string))
            }
        }
        return urls(rtf: pasteboard.data(forType: .rtf), html: pasteboard.string(forType: .html),
                    text: pasteboard.string(forType: .string))
    }

    /// The selected text, if the app sent it without anything that can hold
    /// the address of a link.
    static func bareText(from pasteboard: NSPasteboard) -> String? {
        guard pasteboard.availableType(from: [.URL, .rtf, .html]) == nil else { return nil }
        return pasteboard.string(forType: .string)
    }

    private static func urls(rtf: Data?, html: String?, text: String?) -> [URL] {
        if let rtf, let attributed = NSAttributedString(rtf: rtf, documentAttributes: nil) {
            return urls(in: pieces(of: attributed))
        }
        if let html, let document = try? XMLDocument(xmlString: html, options: .documentTidyHTML) {
            let pieces = pieces(of: document)
            // The plain text has every address whole. It lacks only the
            // addresses of hyperlinks.
            let hasLinks = pieces.contains { if case .link = $0 { true } else { false } }
            if hasLinks || text == nil { return urls(in: pieces) }
        }
        return urls(in: text)
    }

    /// Detects links in selected text, including bare hosts such as `example.com`.
    static func urls(in text: String?) -> [URL] {
        urls(in: text.map { [.text($0)] } ?? [])
    }

    /// A hyperlink, or the text up to the next hyperlink or block.
    private enum Piece {
        case link(URL)
        case text(String)
    }

    private static func urls(in pieces: [Piece]) -> [URL] {
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        var found: [URL] = []
        var words: [String] = []
        for piece in pieces {
            switch piece {
            case .link(let url):
                found.append(url)
            case .text(let text):
                let range = NSRange(text.startIndex..., in: text)
                found += detector?.matches(in: text, range: range).compactMap(\.url) ?? []
                words += text.split(whereSeparator: \.isWhitespace).map(String.init)
            }
        }
        if !found.isEmpty { return found }
        // Any word with a dot can be a host, but only if it is all of the selection.
        guard words.count == 1, let host = words.first, host.contains("."), !host.contains("://"),
              let url = URL(string: "https://" + host) else { return [] }
        return [url]
    }

    private static func pieces(of attributed: NSAttributedString) -> [Piece] {
        var result: [Piece] = []
        attributed.enumerateAttribute(.link, in: NSRange(location: 0, length: attributed.length)) {
            link, range, _ in
            if let url = link as? URL ?? (link as? String).flatMap(URL.init(string:)) {
                result.append(.link(url))
            } else {
                result.append(.text(attributed.attributedSubstring(from: range).string))
            }
        }
        return result
    }

    /// `NSAttributedString` would load the images of the page.
    private static func pieces(of document: XMLDocument) -> [Piece] {
        var result: [Piece] = []
        var text = ""
        func endText() {
            if !text.isEmpty { result.append(.text(text)) }
            text = ""
        }
        func read(_ node: XMLNode) {
            if node.kind == .text { text += node.stringValue ?? "" }
            guard let element = node as? XMLElement, let name = element.localName else {
                node.children?.forEach(read)
                return
            }
            if ["head", "script", "style"].contains(name) { return }
            // Formatting inside an address does not end it.
            let endsText = !formatting.contains(name) || isBlock(element)
            if endsText { endText() }
            if name == "a", let address = element.attribute(forName: "href")?.stringValue {
                if let url = URL(string: address) { result.append(.link(url)) }
            } else {
                element.children?.forEach(read)
            }
            if endsText { endText() }
        }
        read(document)
        return result
    }

    /// Pages also lay out lines with elements such as `span`.
    private static func isBlock(_ element: XMLElement) -> Bool {
        let style = element.attribute(forName: "style")?.stringValue ?? ""
        return style.lowercased().split(separator: ";").contains { declaration in
            let parts = declaration.split(separator: ":").map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return parts.count == 2 && parts[0] == "display"
                && !parts[1].hasPrefix("inline") && !parts[1].hasPrefix("contents")
        }
    }

    private static let formatting: Set = [
        "b", "big", "code", "em", "font", "i", "mark", "s", "small", "span", "strike", "strong",
        "sub", "sup", "tt", "u", "wbr"
    ]
}
