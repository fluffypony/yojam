import AppKit
import YojamCore

/// Snapshots the live app state for `RoutingService.decide`. Real routing and
/// the URL tester both build through this type, so they see the same browsers,
/// rules and rewrites. Every installed-app lookup for routing happens here.
@MainActor
final class RoutingConfigurationBuilder {
    private let settingsStore: SettingsStore
    private let browserManager: BrowserManager
    private let ruleEngine: RuleEngine
    private let routingSuggestionEngine: RoutingSuggestionEngine
    private let isInstalled: (String) -> Bool

    init(
        settingsStore: SettingsStore,
        browserManager: BrowserManager,
        ruleEngine: RuleEngine,
        routingSuggestionEngine: RoutingSuggestionEngine,
        isInstalled: @escaping (String) -> Bool = RoutingConfigurationBuilder.isInstalledOnThisMac
    ) {
        self.settingsStore = settingsStore
        self.browserManager = browserManager
        self.ruleEngine = ruleEngine
        self.routingSuggestionEngine = routingSuggestionEngine
        self.isInstalled = isInstalled
    }

    /// A target is a bundle identifier or the path of an executable.
    nonisolated static func isInstalledOnThisMac(_ target: String) -> Bool {
        target.hasPrefix("/")
            ? FileManager.default.isExecutableFile(atPath: target)
            : NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) != nil
    }

    func build() -> RoutingConfiguration {
        let usable = { (entry: BrowserEntry) in
            entry.enabled && self.isInstalled(entry.bundleIdentifier)
        }
        // RoutingService has no NSWorkspace, so drop missing targets here.
        let rules = RuleOrdering.enabled(ruleEngine.rules)
            .filter { isInstalled($0.targetBundleId) }
            .map { $0.retargeted(among: browserManager.browsers) }
        let globalRules = settingsStore.loadGlobalRewriteRules().filter {
            $0.enabled && $0.scope == .global
        }

        return RoutingConfiguration(
            browsers: browserManager.browsers.filter(usable),
            disabledBrowsers: browserManager.browsers.filter { !$0.enabled },
            emailClients: browserManager.emailClients.filter(usable),
            phoneClients: browserManager.phoneClients.filter(usable),
            rules: rules,
            globalRewriteRules: globalRules,
            utmStripParameters: Set(settingsStore.utmStripList.map { $0.lowercased() }),
            globalUTMStrippingEnabled: settingsStore.globalUTMStrippingEnabled,
            activationMode: settingsStore.activationMode,
            defaultSelectionBehavior: settingsStore.defaultSelectionBehavior,
            isEnabled: settingsStore.isEnabled,
            learnedDomainPreferences: routingSuggestionEngine.allSuggestions(),
            lastUsedBrowserId: browserManager.lastUsedId(isEmail: false),
            lastUsedEmailClientId: browserManager.lastUsedId(isEmail: true),
            lastUsedPhoneClientId: browserManager.lastUsedPhoneId(),
            shortlinkResolutionEnabled: settingsStore.shortlinkResolutionEnabled,
            shortlinkResolutionHosts: settingsStore.shortlinkResolutionHosts,
            shortlinkResolutionMode: settingsStore.shortlinkResolutionMode,
            currentMachineIdentifier: settingsStore.sharedStore.localMachineIdentifier
        )
    }
}
