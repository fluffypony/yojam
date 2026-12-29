import AppKit
import YojamCore

/// A thin, silent Share Extension that forwards a shared URL to the main
/// Yojam app via the `yojam://route?url=...` scheme. No routing logic
/// lives here: the main app is the single place where decisions happen.
@MainActor
final class ShareViewController: NSViewController {
    override func loadView() { view = NSView(frame: .zero) }

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = extensionContext?.inputItems as? [NSExtensionItem] ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        if let provider = providers.first(where: { $0.canLoadObject(ofClass: URL.self) }) {
            _ = provider.loadObject(ofClass: URL.self) { [weak self] url, _ in
                Task { @MainActor in self?.finish(opening: url) }
            }
        } else if let url = items.lazy.compactMap(\.attributedContentText)
            .compactMap(Self.firstLink).first {
            // Selected text arrives as the item's own text, without attachments.
            finish(opening: url)
        } else if let provider = providers.first(where: { $0.canLoadObject(ofClass: String.self) }) {
            _ = provider.loadObject(ofClass: String.self) { [weak self] text, _ in
                let url = text.flatMap { Self.firstLink(in: NSAttributedString(string: $0)) }
                Task { @MainActor in self?.finish(opening: url) }
            }
        } else {
            finish(opening: nil)
        }
    }

    private nonisolated static func firstLink(in text: NSAttributedString) -> URL? {
        let range = NSRange(location: 0, length: text.length)
        var link: URL?
        text.enumerateAttribute(.link, in: range) { value, _, stop in
            link = value as? URL ?? (value as? String).flatMap(URL.init(string:))
            if link != nil { stop.pointee = true }
        }
        if let link { return link }
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.firstMatch(in: text.string, range: range)?.url
    }

    private func finish(opening url: URL?) {
        if let url, let yojamURL = YojamCommand.buildRoute(
            target: url, source: SourceAppSentinel.shareExtension) {
            NSWorkspace.shared.open(yojamURL)
        }
        extensionContext?.completeRequest(returningItems: nil)
    }
}
