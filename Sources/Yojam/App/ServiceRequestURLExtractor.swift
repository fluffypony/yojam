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
            return urls(in: attributed)
        }
        if let html, let document = try? XMLDocument(xmlString: html, options: .documentTidyHTML) {
            // Formatting can cut an address in the page into pieces. The plain
            // text has it whole, and lacks only the addresses of hyperlinks.
            let hasLinks = (try? document.nodes(forXPath: linkAddresses))?.isEmpty == false
            return hasLinks || text == nil ? urls(in: document) : urls(in: text)
        }
        return urls(in: text)
    }

    private static let linkAddresses = "//*[local-name()='a']/@href"

    private static func urls(in attributed: NSAttributedString) -> [URL] {
        var result: [URL] = []
        attributed.enumerateAttribute(.link, in: NSRange(location: 0, length: attributed.length)) {
            link, range, _ in
            if let url = link as? URL {
                result.append(url)
            } else if let link = link as? String, let url = URL(string: link) {
                result.append(url)
            } else {
                result.append(contentsOf: urls(in: attributed.attributedSubstring(from: range).string))
            }
        }
        return result
    }

    /// Reads the page's own links, then any address in the text around them.
    /// `NSAttributedString` would load the images of the page.
    private static func urls(in document: XMLDocument) -> [URL] {
        let textOutsideLinks = "//text()[not(ancestor::*[local-name()='a'][@href])]"
        let nodes = (try? document.nodes(forXPath: "\(linkAddresses) | \(textOutsideLinks)")) ?? []
        return nodes.flatMap { node in
            guard node.kind == .attribute else { return urls(in: node.stringValue) }
            return [node.stringValue.flatMap(URL.init(string:))].compactMap { $0 }
        }
    }

    /// Detects links in selected text, including bare hosts such as `example.com`.
    static func urls(in text: String?) -> [URL] {
        guard let text else { return [] }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        let range = NSRange(text.startIndex..., in: text)
        let detected = detector?.matches(in: text, range: range).compactMap(\.url) ?? []
        if !detected.isEmpty { return detected }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.contains("."), !trimmed.contains(" "), !trimmed.contains("://"),
              let url = URL(string: "https://" + trimmed) else { return [] }
        return [url]
    }
}
