import Foundation

/// Parses and builds `yojam://` URLs.
///
/// Supported grammar:
/// ```
/// yojam://route?url=<percent-encoded>&source=<bundle-id>&browser=<bundle-id>&pick=1&private=1
/// yojam://open?url=<percent-encoded>           // alias for route
/// yojam://settings                             // open Preferences window
/// ```
/// Always Route in the Firefox extension adds `auto=1`. The native messaging host
/// adds `auto=returned` to a link that Yojam may have opened in Firefox.
public enum YojamCommand: Sendable {
    case route(IncomingLinkRequest)
    case openSettings

    /// Parse a `yojam://` URL into a command.
    /// Returns `nil` for malformed or unrecognized commands.
    public static func parse(_ url: URL) -> YojamCommand? {
        guard url.scheme?.lowercased() == "yojam" else { return nil }
        let host = url.host?.lowercased() ?? ""

        switch host {
        case "settings":
            return .openSettings

        case "route", "open":
            guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  let queryItems = components.queryItems,
                  let urlParam = queryItems.first(where: { $0.name == "url" })?.value
            else { return nil }
            let normalizedURLParam: String
            if urlParam.lowercased().hasPrefix("tel:") {
                normalizedURLParam = urlParam
                    .replacingOccurrences(of: "%2B", with: "+")
                    .replacingOccurrences(of: "%2b", with: "+")
            } else {
                normalizedURLParam = urlParam
            }
            guard let targetURL = URL(string: normalizedURLParam) else { return nil }

            // Reject recursive yojam:// URLs.
            guard targetURL.scheme?.lowercased() != "yojam" else { return nil }

            // Only route http, https, mailto, tel.
            guard let scheme = targetURL.scheme?.lowercased(),
                  ["http", "https", "mailto", "tel"].contains(scheme)
            else { return nil }

            let rawSource = queryItems.first(where: { $0.name == "source" })?.value
            // Only trusted sentinels pass through; untrusted input falls back
            // to .urlScheme to prevent source spoofing from external callers.
            let source: String
            if let rawSource, SourceAppSentinel.all.contains(rawSource) {
                source = rawSource
            } else {
                source = SourceAppSentinel.urlScheme
            }
            let browser = queryItems.first(where: { $0.name == "browser" })?.value
            let pick = queryItems.first(where: { $0.name == "pick" })?.value == "1"
            let priv = queryItems.first(where: { $0.name == "private" })?.value == "1"
            let container = queryItems.first(where: { $0.name == "container" })?.value

            var metadata: [String: String] = [:]
            if let container, !container.isEmpty { metadata["container"] = container }
            metadata["automatic"] = queryItems.first(where: { $0.name == "auto" })?.value

            let request = IncomingLinkRequest(
                url: targetURL,
                sourceAppBundleId: source,
                origin: .urlScheme,
                metadata: metadata,
                forcedBrowserBundleId: browser,
                forcePicker: pick,
                forcePrivateWindow: priv
            )
            return .route(request)

        default:
            return nil
        }
    }

    /// Build a `yojam://route?...` URL for forwarding a link to the main app.
    /// Used by the Share Extension, browser extensions, and automation.
    public static func buildRoute(
        target: URL,
        source: String? = nil,
        browser: String? = nil,
        pick: Bool = false,
        privateWindow: Bool = false,
        container: String? = nil,
        auto: String? = nil
    ) -> URL? {
        var components = URLComponents()
        components.scheme = "yojam"
        components.host = "route"
        // URLQueryItem escapes `%` and leaves `+` alone, which `parse` reads
        // back unchanged. Escaping `+` here would double-encode it.
        var items: [URLQueryItem] = [
            URLQueryItem(name: "url", value: target.absoluteString)
        ]
        if let source { items.append(URLQueryItem(name: "source", value: source)) }
        if let browser { items.append(URLQueryItem(name: "browser", value: browser)) }
        if pick { items.append(URLQueryItem(name: "pick", value: "1")) }
        if privateWindow { items.append(URLQueryItem(name: "private", value: "1")) }
        if let container, !container.isEmpty {
            items.append(URLQueryItem(name: "container", value: container))
        }
        if let auto { items.append(URLQueryItem(name: "auto", value: auto)) }
        components.queryItems = items
        return components.url
    }
}
