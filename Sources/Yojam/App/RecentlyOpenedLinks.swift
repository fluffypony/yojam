import Foundation
import YojamCore

/// Links that Yojam has just opened. In Firefox, Always Route catches them and
/// sends them back. The tab loads the link anyway, so there is nothing left to ask.
struct RecentlyOpenedLinks {
    private var opened: [(address: String, date: Date)] = []

    mutating func add(_ url: URL, in payload: LaunchPayload, appURL: URL, at now: Date = Date()) {
        // A Finicky rule can start the browser without the link.
        if case .arguments(let arguments) = payload,
           !arguments.contains(where: { $0.contains(url.absoluteString) }) { return }
        guard !Self.keepsLinks(appURL) else { return }
        opened.append((Self.address(url), now))
    }

    /// Whether the request is a link on its way back. Each one comes back once.
    mutating func takeReturn(_ request: IncomingLinkRequest, at now: Date = Date()) -> Bool {
        func age(_ date: Date) -> TimeInterval { now.timeIntervalSince(date) }
        // The extension remembers a link that it gave to Yojam for a minute.
        opened.removeAll { age($0.date) >= 60 }
        guard let automatic = request.metadata["automatic"] else { return false }
        // It has seen a "returned" link in another tab. Any other link can be a
        // click, so it counts as a return only for a short time.
        let address = Self.address(request.url)
        guard let index = opened.firstIndex(where: {
            $0.address == address && (automatic == "returned" || age($0.date) < 5)
        }) else { return false }
        opened.remove(at: index)
        return true
    }

    /// A browser keeps a link, but another app or a script can pass it on to Firefox.
    /// Without a record the link would then go to and fro for ever.
    private static func keepsLinks(_ appURL: URL) -> Bool {
        // Firefox and all its forks have this library.
        let library = appURL.appendingPathComponent("Contents/MacOS/XUL")
        guard !FileManager.default.fileExists(atPath: library.path),
              let bundleIdentifier = Bundle(url: appURL)?.bundleIdentifier else { return false }
        return KnownAppAllowlist.browsers.contains(bundleIdentifier)
    }

    /// Firefox reports `HTTPS://Example.com:443` as `https://example.com/`.
    private static func address(_ url: URL) -> String {
        URLNormalizationMode.whatwg.normalize(url.absoluteString)
    }
}
