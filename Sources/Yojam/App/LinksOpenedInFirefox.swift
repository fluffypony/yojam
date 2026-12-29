import Foundation
import YojamCore

/// Links that Yojam has just opened in Firefox. Always Route in the Firefox
/// extension catches them there and sends them back. The tab loads the link
/// anyway, so there is nothing left to ask.
struct LinksOpenedInFirefox {
    private static let window: TimeInterval = 5
    private var opened: [String: Date] = [:]

    mutating func add(_ url: URL, bundleIdentifier: String?, at now: Date = Date()) {
        guard let bundleIdentifier,
              BrowserProfileCatalog.configuration(for: bundleIdentifier)?.engine == .firefox
        else { return }
        opened = opened.filter { now.timeIntervalSince($0.value) < Self.window }
        opened[Self.address(url)] = now
    }

    func sendsBack(_ request: IncomingLinkRequest, at now: Date = Date()) -> Bool {
        guard request.metadata["automatic"] != nil,
              let date = opened[Self.address(request.url)] else { return false }
        return now.timeIntervalSince(date) < Self.window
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
