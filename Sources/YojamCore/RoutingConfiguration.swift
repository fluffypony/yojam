import Foundation

/// A snapshot of all routing-relevant state needed by `RoutingService.decide()`.
/// Built by the main app from its live subsystems before each routing decision.
public struct RoutingConfiguration: Sendable {
    /// Enabled, installed browsers in display order.
    public let browsers: [BrowserEntry]
    /// Browsers that are switched off. They are not offered, but a rule can
    /// still name a profile in one.
    public let disabledBrowsers: [BrowserEntry]
    /// Enabled, installed email clients in display order.
    public let emailClients: [BrowserEntry]
    /// Enabled, installed phone-link clients in display order.
    public let phoneClients: [BrowserEntry]
    /// Enabled rules sorted by priority (user rules first, then built-in).
    /// Caller should pre-filter for rules whose targets are installed.
    public let rules: [Rule]
    /// Enabled global rewrite rules.
    public let globalRewriteRules: [URLRewriteRule]
    /// Lowercased UTM parameter names to strip.
    public let utmStripParameters: Set<String>
    /// Whether global UTM stripping is enabled.
    public let globalUTMStrippingEnabled: Bool
    /// Current activation mode.
    public let activationMode: ActivationMode
    /// How to pick the default selection in the picker.
    public let defaultSelectionBehavior: DefaultSelectionBehavior
    /// Whether Yojam routing is enabled at all.
    public let isEnabled: Bool
    /// Learned domain → entry UUID string mapping from RoutingSuggestionEngine.
    public let learnedDomainPreferences: [String: String]
    /// UUID of the last-used browser (for lastUsed selection behavior).
    public let lastUsedBrowserId: UUID?
    /// UUID of the last-used email client.
    public let lastUsedEmailClientId: UUID?
    /// UUID of the last-used phone client.
    public let lastUsedPhoneClientId: UUID?
    /// Whether shortlink resolution is enabled (opt-in async pre-stage).
    public let shortlinkResolutionEnabled: Bool
    /// Canonical lowercased hosts which can make shortlink network requests.
    public let shortlinkResolutionHosts: Set<String>
    public let shortlinkResolutionMode: ShortlinkResolutionMode
    /// Stable local ID for this Mac, used by machine-scoped rules.
    public let currentMachineIdentifier: String?

    public init(
        browsers: [BrowserEntry],
        disabledBrowsers: [BrowserEntry] = [],
        emailClients: [BrowserEntry],
        phoneClients: [BrowserEntry] = [],
        rules: [Rule],
        globalRewriteRules: [URLRewriteRule],
        utmStripParameters: Set<String>,
        globalUTMStrippingEnabled: Bool,
        activationMode: ActivationMode,
        defaultSelectionBehavior: DefaultSelectionBehavior,
        isEnabled: Bool,
        learnedDomainPreferences: [String: String],
        lastUsedBrowserId: UUID?,
        lastUsedEmailClientId: UUID?,
        lastUsedPhoneClientId: UUID? = nil,
        shortlinkResolutionEnabled: Bool = false,
        shortlinkResolutionHosts: Set<String> = ShortlinkResolver.defaultShortenerHosts,
        shortlinkResolutionMode: ShortlinkResolutionMode = .exactHostHTTPAndHTTPS,
        currentMachineIdentifier: String? = nil
    ) {
        self.browsers = browsers
        self.disabledBrowsers = disabledBrowsers
        self.emailClients = emailClients
        self.phoneClients = phoneClients
        self.rules = rules
        self.globalRewriteRules = globalRewriteRules
        self.utmStripParameters = utmStripParameters
        self.globalUTMStrippingEnabled = globalUTMStrippingEnabled
        self.activationMode = activationMode
        self.defaultSelectionBehavior = defaultSelectionBehavior
        self.isEnabled = isEnabled
        self.learnedDomainPreferences = learnedDomainPreferences
        self.lastUsedBrowserId = lastUsedBrowserId
        self.lastUsedEmailClientId = lastUsedEmailClientId
        self.lastUsedPhoneClientId = lastUsedPhoneClientId
        self.shortlinkResolutionEnabled = shortlinkResolutionEnabled
        self.shortlinkResolutionHosts = ShortlinkResolver.canonicalHostAllowlist(
            shortlinkResolutionHosts)
        self.shortlinkResolutionMode = shortlinkResolutionMode
        self.currentMachineIdentifier = currentMachineIdentifier
    }
}
