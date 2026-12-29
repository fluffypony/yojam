import Foundation

/// Removes tracking parameters from a URL.
public enum URLTrackerStripper {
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
