import Foundation

/// Removes tracking parameters from a URL.
public enum URLTrackerStripper {
    public static let defaultParameters: [String] = [
        "utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content",
        "utm_cid", "utm_reader", "utm_name", "utm_social", "utm_social-type",
        "fbclid", "gclid", "gclsrc", "dclid", "gbraid", "wbraid",
        "msclkid", "twclkid", "li_fat_id",
        "mc_cid", "mc_eid", "_hsenc", "_hsmi", "hsCtaTracking",
        "oly_enc_id", "oly_anon_id", "__s", "vero_id",
        "ref", "ref_", "referrer", "source"
    ]

    /// `parameters` holds lowercased names. Every other query item keeps its
    /// original encoding: re-encoding turns `%2B` into `+` and breaks signed URLs.
    public static func strip(_ url: URL, parameters: Set<String>) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
              let query = components.percentEncodedQuery else { return url }
        let items = query.split(separator: "&", omittingEmptySubsequences: false)
        let kept = items.filter { item in
            let encodedName = String(item.prefix { $0 != "=" })
            let name = encodedName.removingPercentEncoding ?? encodedName
            return !parameters.contains(name.lowercased())
        }
        guard kept.count < items.count else { return url }
        components.percentEncodedQuery = kept.isEmpty ? nil : kept.joined(separator: "&")
        return components.url ?? url
    }
}
