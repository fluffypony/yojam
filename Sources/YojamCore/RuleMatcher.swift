import Foundation

/// Canonical URL-to-rule matcher. All callers (RoutingService, RuleEngine,
/// Preferences URL Tester, decision previews) must go through this type so
/// semantics never drift between the real routing pipeline and diagnostic
/// surfaces.
public enum RuleMatcher {

    /// Evaluate a `Rule` against a URL with an optional source-app context.
    /// Returns a structured result that describes both whether the rule matched
    /// and why.
    public static func evaluate(
        url: URL,
        against rule: Rule,
        sourceApp: String? = nil,
        machineIdentifier: String? = nil
    ) -> RuleMatchResult {
        let urlString = rule.urlNormalization.normalize(url.absoluteString)
        let matchingURL = URL(string: urlString) ?? url
        let normalizedURL = normalizeURL(urlString)

        // Match any listed source, then apply the URL and machine filters.
        if !rule.sourceApps.isEmpty,
           !rule.sourceApps.contains(where: { $0.bundleId == sourceApp }) {
            let requiredSources = rule.sourceApps.map(\.bundleId).joined(separator: ", ")
            return RuleMatchResult(
                matched: false,
                matcherFired: nil,
                normalizedURL: normalizedURL,
                explanation: "Source must be one of: \(requiredSources). Got \(sourceApp ?? "<none>")."
            )
        }

        let allowedMachines = (rule.machineScopeIdentifiers ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if !allowedMachines.isEmpty {
            guard let machineIdentifier, allowedMachines.contains(machineIdentifier) else {
                let names = allowedMachines.map {
                    rule.machineScopeNames?[$0] ?? $0
                }.joined(separator: ", ")
                return RuleMatchResult(
                    matched: false,
                    matcherFired: nil,
                    normalizedURL: normalizedURL,
                    explanation: "Machine filter requires \(names); got \(machineIdentifier ?? "<none>")."
                )
            }
        }

        let host = canonicalHost(matchingURL.host ?? "")
        let pattern = rule.pattern
        let patternLower = pattern.lowercased()

        switch rule.matchType {
        case .all:
            return RuleMatchResult(
                matched: true,
                matcherFired: .all,
                normalizedURL: normalizedURL,
                explanation: "All URLs match."
            )

        case .domain:
            let domain = canonicalHost(pattern)
            let matched = host == domain
            let explanation = matched
                ? "Host \"\(host)\" equals \"\(domain)\"."
                : "Host \"\(host)\" does not equal \"\(domain)\"."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .domain : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)

        case .domainSuffix:
            let suffix = canonicalHost(pattern)
            let matched = host == suffix || host.hasSuffix(".\(suffix)")
            let explanation = matched
                ? "Host \"\(host)\" matches suffix \"\(suffix)\"."
                : "Host \"\(host)\" does not end with \".\(suffix)\"."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .domainSuffix : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)

        case .urlPrefix:
            // Case-insensitive prefix match: lowercase both URL and pattern.
            let prefix = stripScheme(patternLower)
            let scheme = matchingURL.scheme?.lowercased()
            let matched = scheme == "http" || scheme == "https"
                ? webURL(normalizedURL.lowercased(), hasPrefix: prefix)
                : path(normalizedURL.lowercased(), hasPrefix: prefix)
            let explanation = matched
                ? "Normalized URL starts with \"\(prefix)\"."
                : "Normalized URL \"\(normalizedURL)\" does not start with \"\(prefix)\"."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .urlPrefix : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)

        case .urlContains:
            let matched = urlString.lowercased().contains(patternLower)
            let explanation = matched
                ? "URL contains \"\(patternLower)\"."
                : "URL does not contain \"\(patternLower)\"."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .urlContains : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)

        case .hostPathPrefix:
            let components = URLComponents(url: matchingURL, resolvingAgainstBaseURL: false)
            let urlPath = (components?.path ?? "").lowercased()
            let prefix = stripScheme(patternLower)
            let matched = host.isEmpty
                ? path(urlPath, hasPrefix: prefix)
                : hostAndPath(of: matchingURL, host: host, path: urlPath, hasPrefix: prefix)
            let hostPath = host + urlPath
            let explanation = matched
                ? "Host+path \"\(hostPath)\" starts with \"\(prefix)\"."
                : "Host+path \"\(hostPath)\" does not start with \"\(prefix)\"."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .hostPathPrefix : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)

        case .regex:
            let matched = RegexMatcher.matches(urlString, pattern: pattern)
            let explanation = matched
                ? "Regex \"\(pattern)\" matched."
                : "Regex \"\(pattern)\" did not match."
            return RuleMatchResult(matched: matched, matcherFired: matched ? .regex : nil,
                                   normalizedURL: normalizedURL, explanation: explanation)
        }
    }

    /// Convenience used by the URL Tester — evaluates against every rule in
    /// order and returns the first match, or the last non-match for feedback.
    public static func firstMatch(
        url: URL,
        rules: [Rule],
        sourceApp: String? = nil,
        machineIdentifier: String? = nil
    ) -> (rule: Rule, result: RuleMatchResult)? {
        for rule in rules {
            let result = evaluate(
                url: url,
                against: rule,
                sourceApp: sourceApp,
                machineIdentifier: machineIdentifier
            )
            if result.matched { return (rule, result) }
        }
        return nil
    }

    // MARK: - Normalization helpers

    /// Normalizes a URL string by stripping scheme for display/prefix matching.
    /// Preserves path case; only the scheme and host are lowercased.
    public static func normalizeURL(_ urlString: String) -> String {
        var s = urlString
        if s.lowercased().hasPrefix("https://") { s = String(s.dropFirst(8)) }
        else if s.lowercased().hasPrefix("http://") { s = String(s.dropFirst(7)) }
        // Lowercase the host portion (everything before the first slash or end).
        if let slashIdx = s.firstIndex(of: "/") {
            let hostPart = s[..<slashIdx].lowercased()
            let rest = s[slashIdx...]
            s = hostPart + rest
        } else {
            s = s.lowercased()
        }
        return s
    }

    // MARK: - Prefix matching

    /// Lowercased host in the form URLs carry it: punycode for Unicode names,
    /// no brackets around IPv6 addresses.
    private static func canonicalHost(_ host: String) -> String {
        var name = host.lowercased()
        if name.hasPrefix("[") && name.hasSuffix("]") { name = String(name.dropFirst().dropLast()) }
        guard name.contains("%") || !name.allSatisfy(\.isASCII) else { return name }
        let decoded = name.removingPercentEncoding ?? name
        return URL(string: "http://\(decoded)")?.host?.lowercased() ?? name
    }

    /// Splits `host:port/path?query` before the first "/", "?" or "#".
    private static func splitAuthority(_ string: String) -> (authority: String, rest: String) {
        let end = string.firstIndex { "/?#".contains($0) } ?? string.endIndex
        return (String(string[..<end]), String(string[end...]))
    }

    private static func splitPort(_ authority: String) -> (host: String, port: String?) {
        guard let colon = authority.lastIndex(of: ":") else { return (authority, nil) }
        let port = authority[authority.index(after: colon)...]
        guard !port.isEmpty, port.allSatisfy(\.isNumber) else { return (authority, nil) }
        return (String(authority[..<colon]), String(port))
    }

    /// A pattern such as "192.168." or "localhost:" ends mid-host on purpose.
    private static func isPartialHost(_ host: String) -> Bool {
        host.hasSuffix(".") || host.hasSuffix(":")
    }

    /// Literal prefix, except that "a/b/" also matches "a/b" itself.
    private static func path(_ path: String, hasPrefix prefix: String) -> Bool {
        if prefix.isEmpty || path.hasPrefix(prefix) { return true }
        guard prefix.hasSuffix("/") else { return false }
        let exact = String(prefix.dropLast())
        return path == exact || path.hasPrefix(exact + "?") || path.hasPrefix(exact + "#")
    }

    /// Prefix match on a scheme-less web URL that does not run past the host:
    /// "github.com" must not match "github.com.example.org".
    private static func webURL(_ url: String, hasPrefix prefix: String) -> Bool {
        if prefix.isEmpty { return true }
        var (authority, rest) = splitAuthority(url)
        var (wanted, wantedRest) = splitAuthority(prefix)
        if !wanted.contains("@"), let at = authority.lastIndex(of: "@") {
            authority = String(authority[authority.index(after: at)...])
        }
        let actual = splitPort(authority)
        let expected = splitPort(wanted)
        authority = canonicalHost(actual.host) + (actual.port.map { ":\($0)" } ?? "")
        wanted = isPartialHost(expected.host)
            ? expected.host
            : canonicalHost(expected.host) + (expected.port.map { ":\($0)" } ?? "")

        if wantedRest.isEmpty || wantedRest == "/" {
            return authority == wanted
                || authority.hasPrefix(wanted + ":")
                || (isPartialHost(wanted) && authority.hasPrefix(wanted))
        }
        return authority == wanted && path(rest, hasPrefix: wantedRest)
    }

    private static func hostAndPath(
        of url: URL, host: String, path urlPath: String, hasPrefix prefix: String
    ) -> Bool {
        let (authority, rest) = splitAuthority(prefix)
        let expected = splitPort(authority)
        let wantedPath = rest.removingPercentEncoding ?? rest
        if isPartialHost(expected.host) {
            let port = url.port.map { ":\($0)" } ?? ""
            return wantedPath.isEmpty && (host + port).hasPrefix(expected.host)
        }
        guard host == canonicalHost(expected.host) else { return false }
        if let wantedPort = expected.port {
            let port = url.port ?? (url.scheme?.lowercased() == "http" ? 80 : 443)
            guard wantedPort == String(port) else { return false }
        }
        return wantedPath == "/" || path(urlPath, hasPrefix: wantedPath)
    }

    private static func stripScheme(_ pattern: String) -> String {
        if pattern.hasPrefix("https://") { return String(pattern.dropFirst(8)) }
        if pattern.hasPrefix("http://") { return String(pattern.dropFirst(7)) }
        return pattern
    }
}
