import Foundation
import YojamCore

/// Links that Yojam has just opened in Firefox. Always Route in the Firefox
/// extension catches them there and sends them back. The tab loads the link
/// anyway, so there is nothing left to ask.
struct LinksOpenedInFirefox {
    private static let window: TimeInterval = 5
    private var opened: [(address: String, date: Date)] = []

    mutating func add(
        _ url: URL, in payload: LaunchPayload, bundleIdentifier: String?, at now: Date = Date()
    ) {
        guard let bundleIdentifier,
              BrowserProfileCatalog.configuration(for: bundleIdentifier)?.engine == .firefox
        else { return }
        // A Finicky rule can start the browser without the link.
        if case .arguments(let arguments) = payload,
           !arguments.contains(where: { $0.contains(url.absoluteString) }) { return }
        opened.append((Self.address(url), now))
    }

    /// Whether the request is a link on its way back. Each one comes back once.
    mutating func takeReturn(_ request: IncomingLinkRequest, at now: Date = Date()) -> Bool {
        opened.removeAll { now.timeIntervalSince($0.date) >= Self.window }
        guard request.metadata["automatic"] != nil else { return false }
        let address = Self.address(request.url)
        guard let index = opened.firstIndex(where: { $0.address == address }) else { return false }
        opened.remove(at: index)
        return true
    }

    /// Firefox reports `HTTPS://Example.com` as `https://example.com/`.
    private static func address(_ url: URL) -> String {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true)
        else { return url.absoluteString }
        parts.scheme = parts.scheme?.lowercased()
        parts.encodedHost = parts.encodedHost?.lowercased()
        if parts.percentEncodedPath.isEmpty { parts.percentEncodedPath = "/" }
        return parts.string ?? url.absoluteString
    }
}
