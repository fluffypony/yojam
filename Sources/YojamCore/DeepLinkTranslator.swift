import Foundation

/// Rewrites a web link into an app's own URL scheme when that app ignores
/// plain `https` links handed to it by Launch Services.
///
/// Discord and Slack are the known cases. Their desktop apps activate when they
/// receive a web link but never navigate, because their `open-url` handlers
/// only act on their own schemes.
///
/// - `discord://` mirrors the web paths under the `-` placeholder host, so
///   `discord://-/channels/<guild>/<channel>/<message>` lands on the message.
/// - `slack://permalink?url=<web link>` lets Slack find the workspace, channel,
///   message or thread. Slack sends a link that it cannot open to the default
///   browser, so `RoutingService` must not return it.
///
/// Translation happens at launch time only. Routing decisions, Link History,
/// and the URL tester keep the original web link.
public enum DeepLinkTranslator {
    /// Returns the URL Yojam should hand to the app identified by
    /// `targetBundleId`. Unchanged when no translation applies.
    public static func translate(_ url: URL, targetBundleId: String) -> URL {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else { return url }
        if isDiscord(targetBundleId) {
            return discordDeepLink(for: url) ?? url
        }
        if targetBundleId == slackBundleIdentifier {
            return slackDeepLink(for: url) ?? url
        }
        return url
    }

    /// True when the app receives a different URL than the web link.
    public static func translates(_ url: URL, targetBundleId: String) -> Bool {
        translate(url, targetBundleId: targetBundleId) != url
    }

    // MARK: - Discord

    static let discordBundleIdentifiers: Set<String> = [
        "com.hnc.Discord",
        "com.hnc.DiscordPTB",
        "com.hnc.DiscordCanary",
    ]

    private static let discordWebHosts: Set<String> = [
        "discord.com", "www.discord.com",
        "ptb.discord.com", "canary.discord.com",
        "discordapp.com", "www.discordapp.com",
    ]

    private static let discordInviteHosts: Set<String> = [
        "discord.gg", "www.discord.gg",
    ]

    static func isDiscord(_ bundleId: String) -> Bool {
        discordBundleIdentifiers.contains(bundleId)
    }

    static func discordDeepLink(for url: URL) -> URL? {
        guard let host = url.host?.lowercased(),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        let path: String
        if discordWebHosts.contains(host) {
            path = components.percentEncodedPath
        } else if discordInviteHosts.contains(host) {
            // discord.gg/<code> is shorthand for discord.com/invite/<code>.
            let code = components.percentEncodedPath
            guard code.count > 1 else { return nil }
            path = "/invite" + code
        } else {
            return nil
        }

        components.scheme = "discord"
        components.host = "-"
        components.port = nil
        components.user = nil
        components.password = nil
        components.percentEncodedPath = path.isEmpty ? "/" : path
        return components.url
    }

    // MARK: - Slack

    static let slackBundleIdentifier = "com.tinyspeck.slackmacgap"

    private static let slackDomains = ["slack.com", "slack-gov.com"]

    static func slackDeepLink(for url: URL) -> URL? {
        guard let host = url.host?.lowercased(),
              slackDomains.contains(where: { host == $0 || host.hasSuffix("." + $0) }),
              var link = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        // Slack takes only https links without credentials.
        link.scheme = "https"
        link.user = nil
        link.password = nil
        // Encode "+" too, because Slack reads it as a space.
        let unreserved = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
        guard let value = link.string?.addingPercentEncoding(withAllowedCharacters: unreserved)
        else { return nil }
        return URL(string: "slack://permalink?url=" + value)
    }
}
