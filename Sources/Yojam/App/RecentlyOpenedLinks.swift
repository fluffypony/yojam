import Foundation
import YojamCore

/// Links that Yojam has just opened. In Firefox, Always Route catches them and
/// sends them back. The tab loads the link anyway, so there is nothing left to ask.
struct RecentlyOpenedLinks {
    /// Long enough for a wrapper app or a script to pass the link on to Firefox.
    private static let window: TimeInterval = 5
    /// Firefox itself can be slow to open the tab.
    private static let firefoxWindow: TimeInterval = 60

    private var opened: [(address: String, date: Date, window: TimeInterval)] = []

    mutating func add(_ url: URL, in payload: LaunchPayload, appURL: URL, at now: Date = Date()) {
        // A Finicky rule can start the browser without the link.
        if case .arguments(let arguments) = payload,
           !arguments.contains(where: { $0.contains(url.absoluteString) }) { return }
        let window = Self.hasFirefoxEngine(appURL) ? Self.firefoxWindow : Self.window
        opened.append((Self.address(url), now, window))
    }

    /// Whether the request is a link on its way back. Each one comes back once.
    mutating func takeReturn(_ request: IncomingLinkRequest, at now: Date = Date()) -> Bool {
        func age(_ date: Date) -> TimeInterval { now.timeIntervalSince(date) }
        opened.removeAll { age($0.date) >= $0.window }
        guard let automatic = request.metadata["automatic"] else { return false }
        // The extension has seen a "returned" link in another tab a moment ago. Any
        // other link can be a click, so it counts as a return only for a short time.
        let isKnown = automatic == "returned"
        let address = Self.address(request.url)
        guard let index = opened.firstIndex(where: {
            $0.address == address && (isKnown || age($0.date) < Self.window)
        }) else { return false }
        opened.remove(at: index)
        return true
    }

    /// Firefox and all its forks have this library.
    private static func hasFirefoxEngine(_ appURL: URL) -> Bool {
        FileManager.default.fileExists(
            atPath: appURL.appendingPathComponent("Contents/MacOS/XUL").path)
    }

    /// Firefox reports `HTTPS://Example.com:443` as `https://example.com/`.
    private static func address(_ url: URL) -> String {
        URLNormalizationMode.whatwg.normalize(url.absoluteString)
    }
}
