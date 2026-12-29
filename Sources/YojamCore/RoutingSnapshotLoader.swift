import CoreServices
import Foundation

/// Loads a `RoutingConfiguration` snapshot from `SharedRoutingStore` without
/// requiring AppKit or `@MainActor`. Usable from the main app, native host,
/// CLI, and extensions.
public enum RoutingSnapshotLoader {
    public static func loadConfiguration(
        from store: SharedRoutingStore,
        isInstalled: (String) -> Bool = RoutingSnapshotLoader.isInstalled
    ) -> RoutingConfiguration? {
        let defaults = store.defaults
        let decoder = JSONDecoder()

        let browsers: [BrowserEntry] =
            (try? decoder.decode([BrowserEntry].self,
                from: defaults.data(forKey: SharedRoutingStore.Keys.browsers) ?? Data())) ?? []
        let emailClients: [BrowserEntry] =
            (try? decoder.decode([BrowserEntry].self,
                from: defaults.data(forKey: SharedRoutingStore.Keys.emailClients) ?? Data())) ?? []
        let phoneClients: [BrowserEntry] =
            (try? decoder.decode([BrowserEntry].self,
                from: defaults.data(forKey: SharedRoutingStore.Keys.phoneClients) ?? Data())) ?? []
        let savedRules = defaults.data(forKey: SharedRoutingStore.Keys.rules).flatMap {
            try? decoder.decode([Rule].self, from: $0)
        }
        let deletedRuleIds = Set(
            (defaults.stringArray(forKey: SharedRoutingStore.Keys.deletedBuiltInRuleIds) ?? [])
                .compactMap(UUID.init(uuidString:)))
        let rules = BuiltInRules.merged(saved: savedRules, deletedIds: deletedRuleIds)
        let globalRewrites: [URLRewriteRule] =
            (try? decoder.decode([URLRewriteRule].self,
                from: defaults.data(forKey: SharedRoutingStore.Keys.globalRewriteRules) ?? Data())) ?? []
        // Stored format is [String: [String: Int]] (domain → {entryId: count}).
        // Flatten to [String: String] (domain → entryId) using the same
        // confidence logic as RoutingSuggestionEngine.allSuggestions().
        let learned: [String: String]
        if let rawData = defaults.data(forKey: SharedRoutingStore.Keys.learnedDomainPreferences),
           let full = try? decoder.decode([String: [String: Int]].self, from: rawData) {
            var flat: [String: String] = [:]
            for (domain, prefs) in full {
                let total = prefs.values.reduce(0, +)
                guard total >= 3 else { continue }
                if let (entryId, count) = prefs.max(by: { $0.value < $1.value }),
                   Double(count) / Double(total) > 0.7 {
                    flat[domain] = entryId
                }
            }
            learned = flat
        } else {
            learned = [:]
        }

        let utm = Set((defaults.stringArray(forKey: SharedRoutingStore.Keys.utmStripList)
            ?? URLTrackerStripper.defaultParameters)
            .map { $0.lowercased() })
        let activation = ActivationMode(rawValue: defaults.string(forKey: SharedRoutingStore.Keys.activationMode) ?? "")
            ?? .always
        let defaultSelection = DefaultSelectionBehavior(
            rawValue: defaults.string(forKey: SharedRoutingStore.Keys.defaultSelection) ?? "")
            ?? .alwaysFirst
        let isEnabled = (defaults.object(forKey: SharedRoutingStore.Keys.isEnabled) as? Bool) ?? true
        let globalUTMStripping = (defaults.object(forKey: SharedRoutingStore.Keys.globalUTMStripping) as? Bool) ?? false
        let shortlinkEnabled = (defaults.object(forKey: SharedRoutingStore.Keys.shortlinkResolutionEnabled) as? Bool) ?? false
        // A missing host key identifies an existing Yojam installation. Keep
        // the catalogue that those users opted into before policies were stored.
        let shortlinkHosts = defaults.object(
            forKey: SharedRoutingStore.Keys.shortlinkResolutionHosts) == nil
            ? ShortlinkResolver.defaultShortenerHosts
            : ShortlinkResolver.canonicalHostAllowlist(
                defaults.stringArray(
                    forKey: SharedRoutingStore.Keys.shortlinkResolutionHosts) ?? [])
        let shortlinkMode = ShortlinkResolutionMode(rawValue: defaults.string(
            forKey: SharedRoutingStore.Keys.shortlinkResolutionMode) ?? "")
            ?? .exactHostHTTPAndHTTPS
        let lastUsedBrowserIdStr = defaults.string(forKey: SharedRoutingStore.Keys.lastUsedBrowserId)
        let lastUsedEmailIdStr = defaults.string(forKey: SharedRoutingStore.Keys.lastUsedEmailId)
        let lastUsedPhoneIdStr = defaults.string(forKey: SharedRoutingStore.Keys.lastUsedPhoneId)

        let filterEntry: (BrowserEntry) -> Bool = { $0.enabled && $0.isInstalled }
        let filteredRules = RuleOrdering.enabled(rules)
            .filter { isInstalled($0.targetBundleId) }
            .map { $0.retargeted(among: browsers) }

        return RoutingConfiguration(
            browsers: browsers.filter(filterEntry),
            disabledBrowsers: browsers.filter { !$0.enabled },
            emailClients: emailClients.filter(filterEntry),
            phoneClients: phoneClients.filter(filterEntry),
            rules: filteredRules,
            globalRewriteRules: globalRewrites.map(BuiltInRewriteRules.current)
                .filter { $0.enabled && $0.scope == .global },
            utmStripParameters: utm,
            globalUTMStrippingEnabled: globalUTMStripping,
            activationMode: activation,
            defaultSelectionBehavior: defaultSelection,
            isEnabled: isEnabled,
            learnedDomainPreferences: learned,
            lastUsedBrowserId: lastUsedBrowserIdStr.flatMap(UUID.init(uuidString:)),
            lastUsedEmailClientId: lastUsedEmailIdStr.flatMap(UUID.init(uuidString:)),
            lastUsedPhoneClientId: lastUsedPhoneIdStr.flatMap(UUID.init(uuidString:)),
            shortlinkResolutionEnabled: shortlinkEnabled,
            shortlinkResolutionHosts: shortlinkHosts,
            shortlinkResolutionMode: shortlinkMode,
            currentMachineIdentifier: store.localMachineIdentifier
        )
    }

    /// Whether a rule target (bundle identifier or executable path) is on this Mac.
    public static func isInstalled(_ target: String) -> Bool {
        if target.hasPrefix("/") {
            return FileManager.default.isExecutableFile(atPath: target)
        }
        return LSCopyApplicationURLsForBundleIdentifier(target as CFString, nil)?
            .takeRetainedValue() != nil
    }
}
