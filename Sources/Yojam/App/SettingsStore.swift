import AppKit
import Foundation
import Combine
import ServiceManagement
import YojamCore

enum PickerLayout: String, Codable, CaseIterable, Identifiable, Sendable {
    case auto, smallHorizontal, bigHorizontal, smallVertical, bigVertical
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .auto: "Auto"
        case .smallHorizontal: "Small Horizontal"
        case .bigHorizontal: "Big Horizontal"
        case .smallVertical: "Small Vertical"
        case .bigVertical: "Big Vertical"
        }
    }
    var isVertical: Bool {
        switch self {
        case .smallVertical, .bigVertical: true
        default: false
        }
    }
    var isHorizontal: Bool {
        switch self {
        case .smallHorizontal, .bigHorizontal: true
        default: false
        }
    }
    var isBig: Bool {
        switch self {
        case .bigHorizontal, .bigVertical: true
        default: false
        }
    }
}

enum RecentURLRetention: String, Codable, CaseIterable, Identifiable, Sendable {
    case never, timed, forever
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .never: "Never save"
        case .timed: "Auto-delete after..."
        case .forever: "Keep forever"
        }
    }
}

enum PickerDirectionOverride: String, Codable, CaseIterable, Identifiable, Sendable {
    case system, ltr, rtl, topToBottom, bottomToTop
    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .system: "Automatic (follow system)"
        case .ltr: "Left to Right"
        case .rtl: "Right to Left"
        case .topToBottom: "Top to Bottom"
        case .bottomToTop: "Bottom to Top"
        }
    }
}

/// Typed navigation route used by Quick Start deep-linking.
struct PreferencesRoute: Equatable {
    let tab: String        // PreferencesTab rawValue
    let sectionId: String
    let controlId: String?
}

@MainActor
final class SettingsStore: ObservableObject {
    /// App-only settings (launch at login, Quick Start, clipboard, Sparkle, etc.)
    private let defaults: UserDefaults
    private let defaultsDomainName: String?
    private let updateLoginItem: (Bool) throws -> Void
    /// Routing-relevant settings shared via App Group with extensions.
    /// Per hard-cut policy: no fallback to .standard for routing data.
    let sharedStore: SharedRoutingStore
    private var sharedDefaults: UserDefaults { sharedStore.defaults }
    private var isRevertingLaunchAtLogin = false
    private let loginItemIsEnabled: () -> Bool
    private var isCanonicalisingShortlinkHosts = false

    private enum Keys {
        static let isFirstLaunch = "isFirstLaunch"
        static let isEnabled = "isEnabled"
        static let activationMode = "activationMode"
        static let defaultSelection = "defaultSelection"
        static let verticalThreshold = "verticalThreshold"
        static let soundEffects = "soundEffects"
        static let launchAtLogin = "launchAtLogin"
        static let globalUTMStripping = "globalUTMStripping"
        static let clipboardMonitoring = "clipboardMonitoring"
        static let iCloudSync = "iCloudSync"
        static let debugLogging = "debugLogging"
        static let periodicRescanInterval = "periodicRescanInterval"
        static let browsers = "browsers"
        static let emailClients = "emailClients"
        static let phoneClients = "phoneClients"
        static let rules = "rules"
        static let globalRewriteRules = "globalRewriteRules"
        static let utmStripList = "utmStripList"
        static let suppressedClipboardDomains = "suppressedClipboardDomains"
        static let pickerLayout = "pickerLayout"
        static let pickerDirectionOverride = "pickerDirectionOverride"
        static let recentURLRetention = "recentURLRetention"
        static let recentURLRetentionMinutes = "recentURLRetentionMinutes"
        static let hasDismissedQuickStart = "hasDismissedQuickStart"
        static let quickStartVisitedActivation = "quickStartVisitedActivation"
        static let quickStartVisitedBrowsers = "quickStartVisitedBrowsers"
        static let quickStartVisitedTester = "quickStartVisitedTester"
        static let completedImporterOfferVersion = "completedImporterOfferVersion"
        // User-deleted built-in rule UUIDs (distinct from BuiltInRules.removedIds).
        static let deletedBuiltInRuleIds = SharedRoutingStore.Keys.deletedBuiltInRuleIds
        // Last-used editor app for the flat-file config (bundle identifier).
        static let configFileEditorBundleId = "configFileEditorBundleId"
        // User-selected location for the live JSON config mirror. App-local:
        // do not include it in SettingsExport, because paths vary per Mac.
        static let configFilePath = "configFilePath"
        // Desired manifest fingerprint last reconciled successfully. Keeps
        // unchanged launches out of browser directories protected by TCC.
        static let lastNativeMessagingRegistrationKey = "lastNativeMessagingRegistrationKey"
        // Install location + version for which we last asked pbs to rescan
        // Services. Keeps NSUpdateDynamicServices() to one call per install.
        static let lastServicesRegistrationKey = "lastServicesRegistrationKey"
        // Apps removed from the browser list on this Mac. Detection only
        // suggests these, so a removal survives the next scan.
        static let removedBrowserBundleIds = "removedBrowserBundleIds"
    }

    private struct RewriteRuleDeduplicationKey: Hashable {
        let name: String
        let enabled: Bool
        let matchPattern: String
        let replacement: String
        let isRegex: Bool
        let scope: RewriteScope
        let urlNormalization: URLNormalizationMode
        let importedFrom: String?
        let finickyWebOnly: String?

        init(_ rule: URLRewriteRule) {
            name = rule.name
            enabled = rule.enabled
            matchPattern = rule.matchPattern
            replacement = rule.replacement
            isRegex = rule.isRegex
            scope = rule.scope
            urlNormalization = rule.urlNormalization
            importedFrom = rule.metadata?["importedFrom"]
            finickyWebOnly = rule.metadata?["finickyWebOnly"]
        }
    }

    @Published var isFirstLaunch: Bool {
        didSet { defaults.set(isFirstLaunch, forKey: Keys.isFirstLaunch) }
    }
    @Published var isEnabled: Bool {
        didSet { sharedDefaults.set(isEnabled, forKey: Keys.isEnabled) }
    }
    @Published var activationMode: ActivationMode {
        didSet { sharedDefaults.set(activationMode.rawValue, forKey: Keys.activationMode); routingDataDidChange.send() }
    }
    @Published var defaultSelectionBehavior: DefaultSelectionBehavior {
        didSet { sharedDefaults.set(defaultSelectionBehavior.rawValue, forKey: Keys.defaultSelection); routingDataDidChange.send() }
    }
    @Published var verticalThreshold: Int {
        didSet { sharedDefaults.set(verticalThreshold, forKey: Keys.verticalThreshold); routingDataDidChange.send() }
    }
    @Published var soundEffectsEnabled: Bool {
        didSet { sharedDefaults.set(soundEffectsEnabled, forKey: Keys.soundEffects); routingDataDidChange.send() }
    }
    @Published var launchAtLogin: Bool {
        didSet {
            guard !isRevertingLaunchAtLogin else { return }
            do {
                try updateLoginItem(launchAtLogin)
                defaults.set(launchAtLogin, forKey: Keys.launchAtLogin)
                configMirrorDataDidChange.send()
            } catch {
                YojamLogger.shared.log("SMAppService \(launchAtLogin ? "register" : "unregister") failed: \(error)")
                isRevertingLaunchAtLogin = true
                launchAtLogin = oldValue
                isRevertingLaunchAtLogin = false
            }
        }
    }
    @Published var globalUTMStrippingEnabled: Bool {
        didSet { sharedDefaults.set(globalUTMStrippingEnabled, forKey: Keys.globalUTMStripping); routingDataDidChange.send() }
    }
    @Published var clipboardMonitoringEnabled: Bool {
        didSet {
            defaults.set(clipboardMonitoringEnabled, forKey: Keys.clipboardMonitoring)
            configMirrorDataDidChange.send()
            routingDataDidChange.send()
        }
    }
    @Published var iCloudSyncEnabled: Bool {
        didSet {
            defaults.set(iCloudSyncEnabled, forKey: Keys.iCloudSync)
            configMirrorDataDidChange.send()
        }
    }
    @Published var debugLoggingEnabled: Bool {
        didSet {
            defaults.set(debugLoggingEnabled, forKey: Keys.debugLogging)
            configMirrorDataDidChange.send()
            routingDataDidChange.send()
        }
    }
    @Published var periodicRescanInterval: TimeInterval {
        didSet {
            defaults.set(periodicRescanInterval, forKey: Keys.periodicRescanInterval)
            configMirrorDataDidChange.send()
            routingDataDidChange.send()
        }
    }
    @Published var utmStripList: [String] {
        didSet { sharedDefaults.set(utmStripList, forKey: Keys.utmStripList); routingDataDidChange.send() }
    }
    @Published var suppressedClipboardDomains: [String] {
        didSet {
            defaults.set(suppressedClipboardDomains, forKey: Keys.suppressedClipboardDomains)
            configMirrorDataDidChange.send()
        }
    }
    @Published var pickerLayout: PickerLayout {
        didSet {
            sharedDefaults.set(pickerLayout.rawValue, forKey: Keys.pickerLayout)
            configMirrorDataDidChange.send()
        }
    }
    @Published var pickerDirectionOverride: PickerDirectionOverride {
        didSet {
            sharedDefaults.set(pickerDirectionOverride.rawValue, forKey: Keys.pickerDirectionOverride)
            configMirrorDataDidChange.send()
        }
    }
    @Published var recentURLRetention: RecentURLRetention {
        didSet {
            sharedDefaults.set(recentURLRetention.rawValue, forKey: Keys.recentURLRetention)
            configMirrorDataDidChange.send()
        }
    }
    @Published var recentURLRetentionMinutes: Int {
        didSet {
            sharedDefaults.set(recentURLRetentionMinutes, forKey: Keys.recentURLRetentionMinutes)
            configMirrorDataDidChange.send()
        }
    }
    @Published var shortlinkResolutionEnabled: Bool {
        didSet {
            sharedDefaults.set(
                shortlinkResolutionEnabled,
                forKey: SharedRoutingStore.Keys.shortlinkResolutionEnabled)
            routingDataDidChange.send()
        }
    }
    @Published var shortlinkResolutionHosts: Set<String> {
        didSet {
            let canonical = ShortlinkResolver.canonicalHostAllowlist(
                shortlinkResolutionHosts)
            if canonical != shortlinkResolutionHosts {
                isCanonicalisingShortlinkHosts = true
                shortlinkResolutionHosts = canonical
                isCanonicalisingShortlinkHosts = false
            }
            guard !isCanonicalisingShortlinkHosts else { return }
            sharedDefaults.set(
                canonical.sorted(),
                forKey: SharedRoutingStore.Keys.shortlinkResolutionHosts)
            routingDataDidChange.send()
        }
    }
    @Published var shortlinkResolutionMode: ShortlinkResolutionMode {
        didSet {
            sharedDefaults.set(
                shortlinkResolutionMode.rawValue,
                forKey: SharedRoutingStore.Keys.shortlinkResolutionMode)
            routingDataDidChange.send()
        }
    }
    @Published var hasDismissedQuickStart: Bool {
        didSet { defaults.set(hasDismissedQuickStart, forKey: Keys.hasDismissedQuickStart) }
    }
    @Published var quickStartVisitedActivation: Bool {
        didSet { defaults.set(quickStartVisitedActivation, forKey: Keys.quickStartVisitedActivation) }
    }
    @Published var quickStartVisitedBrowsers: Bool {
        didSet { defaults.set(quickStartVisitedBrowsers, forKey: Keys.quickStartVisitedBrowsers) }
    }
    @Published var quickStartVisitedTester: Bool {
        didSet { defaults.set(quickStartVisitedTester, forKey: Keys.quickStartVisitedTester) }
    }
    /// The latest importer offer that the user completed or declined.
    /// A version lets a corrected importer reach users who handled an older offer.
    @Published private(set) var completedImporterOfferVersion: Int {
        didSet {
            defaults.set(
                completedImporterOfferVersion,
                forKey: Keys.completedImporterOfferVersion)
        }
    }
    /// Desired manifests last reconciled successfully, including extension IDs.
    @Published var lastNativeMessagingRegistrationKey: String? {
        didSet {
            if let key = lastNativeMessagingRegistrationKey, !key.isEmpty {
                defaults.set(key, forKey: Keys.lastNativeMessagingRegistrationKey)
            } else {
                defaults.removeObject(forKey: Keys.lastNativeMessagingRegistrationKey)
            }
        }
    }

    /// Install location and version for which Yojam last asked pbs to rescan
    /// the Services menu. See ServicesMenuRegistration.
    @Published var lastServicesRegistrationKey: String? {
        didSet {
            if let key = lastServicesRegistrationKey, !key.isEmpty {
                defaults.set(key, forKey: Keys.lastServicesRegistrationKey)
            } else {
                defaults.removeObject(forKey: Keys.lastServicesRegistrationKey)
            }
        }
    }

    /// Bundle identifier of the editor the user last picked via
    /// "Edit With..." in Advanced > Settings Data. `nil` means no custom
    /// editor has been chosen yet.
    @Published var configFileEditorBundleId: String? {
        didSet {
            if let id = configFileEditorBundleId, !id.isEmpty {
                defaults.set(id, forKey: Keys.configFileEditorBundleId)
            } else {
                defaults.removeObject(forKey: Keys.configFileEditorBundleId)
            }
        }
    }

    @Published var configFilePath: String? {
        didSet {
            if let path = configFilePath?.trimmingCharacters(in: .whitespacesAndNewlines),
               !path.isEmpty {
                defaults.set((path as NSString).expandingTildeInPath, forKey: Keys.configFilePath)
            } else {
                defaults.removeObject(forKey: Keys.configFilePath)
            }
        }
    }

    /// Transient: set by menu bar actions to scroll PreferencesView to a section after opening.
    @Published var pendingScrollToSection: String?
    /// Typed deep-link route pushed by Quick Start steps.
    @Published var pendingRoute: PreferencesRoute?
    /// Transient control ID that the UI should highlight briefly.
    @Published var highlightedControlId: String?

    // Dedicated publisher for routing data and settings stored in iCloud.
    // It excludes local and transient UI state.
    let routingDataDidChange = PassthroughSubject<Void, Never>()

    /// Changes stored in the live JSON mirror but not in iCloud.
    /// ConfigFileManager merges this with routingDataDidChange.
    let configMirrorDataDidChange = PassthroughSubject<Void, Never>()

    // P2: Cached decoded results to avoid re-deserializing JSON on every routing call
    private var cachedRules: [Rule]?
    private var cachedGlobalRewriteRules: [URLRewriteRule]?
    /// Items of a hand edit, as the editor saved them. Each got a new date, but an
    /// editor that still has the file open saves them again with the old one.
    private var handEdits: [UUID: Any] = [:]

    static let currentImporterOfferVersion = 1

    var hasCompletedCurrentImporterOffer: Bool {
        completedImporterOfferVersion >= Self.currentImporterOfferVersion
    }

    func completeCurrentImporterOffer() {
        completedImporterOfferVersion = max(
            completedImporterOfferVersion,
            Self.currentImporterOfferVersion)
    }

    init(
        defaults: UserDefaults = .standard,
        defaultsDomainName: String? = Bundle.main.bundleIdentifier,
        sharedStore: SharedRoutingStore = SharedRoutingStore(),
        updateLoginItem: @escaping (Bool) throws -> Void = { enabled in
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        },
        loginItemIsEnabled: @escaping () -> Bool = {
            SMAppService.mainApp.status == .enabled
        }
    ) {
        self.defaults = defaults
        self.defaultsDomainName = defaultsDomainName
        self.sharedStore = sharedStore
        self.updateLoginItem = updateLoginItem
        self.loginItemIsEnabled = loginItemIsEnabled
        // App-only defaults
        let d = defaults
        d.register(defaults: [
            Keys.isFirstLaunch: true,
            Keys.periodicRescanInterval: 1800.0,
        ])

        // Routing defaults (App Group suite)
        let s = sharedStore.defaults
        s.register(defaults: [
            Keys.isEnabled: true,
            Keys.activationMode: ActivationMode.always.rawValue,
            Keys.defaultSelection: DefaultSelectionBehavior.alwaysFirst.rawValue,
            Keys.verticalThreshold: 8,
            Keys.soundEffects: false,
            Keys.pickerLayout: PickerLayout.bigHorizontal.rawValue,
            Keys.pickerDirectionOverride: PickerDirectionOverride.system.rawValue,
        ])

        // App-only settings from .standard
        self.isFirstLaunch = d.object(forKey: Keys.isFirstLaunch) as? Bool ?? true
        self.launchAtLogin = d.bool(forKey: Keys.launchAtLogin)
        self.clipboardMonitoringEnabled = d.bool(forKey: Keys.clipboardMonitoring)
        self.iCloudSyncEnabled = d.bool(forKey: Keys.iCloudSync)
        self.debugLoggingEnabled = d.bool(forKey: Keys.debugLogging)
        self.periodicRescanInterval = d.object(forKey: Keys.periodicRescanInterval)
            as? TimeInterval ?? 1800
        self.suppressedClipboardDomains = d.stringArray(forKey: Keys.suppressedClipboardDomains) ?? []
        self.hasDismissedQuickStart = d.bool(forKey: Keys.hasDismissedQuickStart)
        self.quickStartVisitedActivation = d.bool(forKey: Keys.quickStartVisitedActivation)
        self.quickStartVisitedBrowsers = d.bool(forKey: Keys.quickStartVisitedBrowsers)
        self.quickStartVisitedTester = d.bool(forKey: Keys.quickStartVisitedTester)
        self.completedImporterOfferVersion = max(
            0,
            d.integer(forKey: Keys.completedImporterOfferVersion))
        self.configFileEditorBundleId = d.string(forKey: Keys.configFileEditorBundleId)
        self.configFilePath = d.string(forKey: Keys.configFilePath)
        // The old path-only marker cannot establish current manifest content.
        // Discard it and any cached fingerprint after an older app has run.
        // Remove this migration once path-only releases can no longer upgrade.
        if d.object(forKey: "lastNativeMessagingBundlePath") != nil {
            d.removeObject(forKey: "lastNativeMessagingBundlePath")
            d.removeObject(forKey: Keys.lastNativeMessagingRegistrationKey)
        }
        self.lastNativeMessagingRegistrationKey = d.string(forKey: Keys.lastNativeMessagingRegistrationKey)
        self.lastServicesRegistrationKey = d.string(forKey: Keys.lastServicesRegistrationKey)

        // Routing settings from App Group suite
        self.isEnabled = s.object(forKey: Keys.isEnabled) as? Bool ?? true
        self.activationMode = ActivationMode(
            rawValue: s.string(forKey: Keys.activationMode) ?? "") ?? .always
        self.defaultSelectionBehavior = DefaultSelectionBehavior(
            rawValue: s.string(forKey: Keys.defaultSelection) ?? "") ?? .alwaysFirst
        self.verticalThreshold = s.object(forKey: Keys.verticalThreshold) as? Int ?? 8
        self.soundEffectsEnabled = s.object(forKey: Keys.soundEffects) as? Bool ?? false
        self.globalUTMStrippingEnabled = s.bool(forKey: Keys.globalUTMStripping)
        self.utmStripList = s.stringArray(forKey: Keys.utmStripList)
            ?? URLTrackerStripper.defaultParameters
        self.pickerLayout = PickerLayout(
            rawValue: s.string(forKey: Keys.pickerLayout) ?? "") ?? .auto
        // Migrate legacy pickerInvertOrder bool defaults to the new direction
        // override enum on first launch after upgrade.
        let legacyInvertKey = "pickerInvertOrder"
        let resolvedDirection: PickerDirectionOverride
        if s.object(forKey: Keys.pickerDirectionOverride) == nil,
           let legacyInvert = s.object(forKey: legacyInvertKey) as? Bool {
            resolvedDirection = legacyInvert ? .rtl : .system
            s.set(resolvedDirection.rawValue, forKey: Keys.pickerDirectionOverride)
            s.removeObject(forKey: legacyInvertKey)
        } else {
            resolvedDirection = PickerDirectionOverride(
                rawValue: s.string(forKey: Keys.pickerDirectionOverride) ?? "") ?? .system
        }
        self.pickerDirectionOverride = resolvedDirection
        self.recentURLRetention = RecentURLRetention(
            rawValue: s.string(forKey: Keys.recentURLRetention) ?? "") ?? .forever
        self.recentURLRetentionMinutes = s.object(forKey: Keys.recentURLRetentionMinutes) as? Int ?? 30
        self.shortlinkResolutionEnabled = s.bool(forKey: SharedRoutingStore.Keys.shortlinkResolutionEnabled)
        self.shortlinkResolutionHosts = s.object(
            forKey: SharedRoutingStore.Keys.shortlinkResolutionHosts) == nil
            ? ShortlinkResolver.defaultShortenerHosts
            : ShortlinkResolver.canonicalHostAllowlist(
                s.stringArray(
                    forKey: SharedRoutingStore.Keys.shortlinkResolutionHosts) ?? [])
        self.shortlinkResolutionMode = ShortlinkResolutionMode(rawValue: s.string(
            forKey: SharedRoutingStore.Keys.shortlinkResolutionMode) ?? "")
            ?? .exactHostHTTPAndHTTPS
    }

    /// Show what macOS will really do: the user can remove the login item in
    /// System Settings. Registers and unregisters nothing.
    func refreshLaunchAtLogin() {
        let enabled = loginItemIsEnabled()
        guard enabled != launchAtLogin else { return }
        isRevertingLaunchAtLogin = true
        launchAtLogin = enabled
        isRevertingLaunchAtLogin = false
        defaults.set(enabled, forKey: Keys.launchAtLogin)
        configMirrorDataDidChange.send()
    }

    // MARK: - User-deleted built-in rules tracking

    func deletedBuiltInRuleIds() -> Set<UUID> {
        guard let arr = sharedDefaults.stringArray(forKey: Keys.deletedBuiltInRuleIds) else { return [] }
        return Set(arr.compactMap { UUID(uuidString: $0) })
    }

    func addDeletedBuiltInRuleId(_ id: UUID) {
        var ids = deletedBuiltInRuleIds()
        guard ids.insert(id).inserted else { return }
        sharedDefaults.set(ids.map(\.uuidString), forKey: Keys.deletedBuiltInRuleIds)
        configMirrorDataDidChange.send()
    }

    func clearDeletedBuiltInRuleIds() {
        guard !deletedBuiltInRuleIds().isEmpty else { return }
        sharedDefaults.removeObject(forKey: Keys.deletedBuiltInRuleIds)
        configMirrorDataDidChange.send()
    }

    // MARK: - Complex Data Persistence

    var removedBrowserBundleIds: Set<String> {
        Set(defaults.stringArray(forKey: Keys.removedBrowserBundleIds) ?? [])
    }

    func forgetRemovedBrowsers() {
        defaults.removeObject(forKey: Keys.removedBrowserBundleIds)
    }

    func saveBrowsers(_ browsers: [BrowserEntry]) {
        let kept = Set(browsers.map(\.bundleIdentifier))
        let removed = removedBrowserBundleIds
            .union(loadBrowsers().map(\.bundleIdentifier))
            .subtracting(kept)
        defaults.set(removed.sorted(), forKey: Keys.removedBrowserBundleIds)
        do {
            let data = try JSONEncoder().encode(browsers)
            sharedDefaults.set(data, forKey: Keys.browsers)
            objectWillChange.send()
            routingDataDidChange.send()
        } catch {
            YojamLogger.shared.log("Failed to encode browsers: \(error.localizedDescription)")
        }
    }

    func loadBrowsers() -> [BrowserEntry] {
        guard let data = sharedDefaults.data(forKey: Keys.browsers) else { return [] }
        do {
            return try JSONDecoder().decode([BrowserEntry].self, from: data)
        } catch {
            YojamLogger.shared.log("Failed to decode browsers: \(error.localizedDescription)")
            return []
        }
    }

    func saveEmailClients(_ clients: [BrowserEntry]) {
        do {
            let data = try JSONEncoder().encode(clients)
            sharedDefaults.set(data, forKey: Keys.emailClients)
            objectWillChange.send()
            routingDataDidChange.send()
        } catch {
            YojamLogger.shared.log("Failed to encode email clients: \(error.localizedDescription)")
        }
    }

    func loadEmailClients() -> [BrowserEntry] {
        guard let data = sharedDefaults.data(forKey: Keys.emailClients) else { return [] }
        do {
            return try JSONDecoder().decode([BrowserEntry].self, from: data)
        } catch {
            YojamLogger.shared.log("Failed to decode email clients: \(error.localizedDescription)")
            return []
        }
    }

    func savePhoneClients(_ clients: [BrowserEntry]) {
        do {
            let data = try JSONEncoder().encode(clients)
            sharedDefaults.set(data, forKey: Keys.phoneClients)
            objectWillChange.send()
            routingDataDidChange.send()
        } catch {
            YojamLogger.shared.log("Failed to encode phone clients: \(error.localizedDescription)")
        }
    }

    func loadPhoneClients() -> [BrowserEntry] {
        guard let data = sharedDefaults.data(forKey: Keys.phoneClients) else { return [] }
        do {
            return try JSONDecoder().decode([BrowserEntry].self, from: data)
        } catch {
            YojamLogger.shared.log("Failed to decode phone clients: \(error.localizedDescription)")
            return []
        }
    }

    func saveRules(_ rules: [Rule]) {
        do {
            let data = try JSONEncoder().encode(rules)
            sharedDefaults.set(data, forKey: Keys.rules)
            cachedRules = nil // invalidate cache
            objectWillChange.send()
            routingDataDidChange.send()
        } catch {
            YojamLogger.shared.log("Failed to encode rules: \(error.localizedDescription)")
        }
    }

    /// Loads rules. Preserves user edits to built-in rules; inserts any
    /// built-in rules that are missing from saved data (unless the user
    /// has explicitly deleted them).
    func loadRules() -> [Rule] {
        if let cached = cachedRules { return cached }
        let deletedIds = deletedBuiltInRuleIds()
        var saved: [Rule]?
        if let data = sharedDefaults.data(forKey: Keys.rules) {
            do {
                saved = try JSONDecoder().decode([Rule].self, from: data)
            } catch {
                YojamLogger.shared.log("Failed to decode rules: \(error.localizedDescription)")
            }
        }
        let rules = BuiltInRules.merged(saved: saved, deletedIds: deletedIds)
        cachedRules = rules
        return rules
    }

    func saveGlobalRewriteRules(_ rules: [URLRewriteRule]) {
        cachedGlobalRewriteRules = nil
        do {
            let data = try JSONEncoder().encode(rules)
            sharedDefaults.set(data, forKey: Keys.globalRewriteRules)
            routingDataDidChange.send()
            objectWillChange.send()
        } catch {
            YojamLogger.shared.log("Failed to encode rewrite rules: \(error.localizedDescription)")
        }
    }

    func loadGlobalRewriteRules() -> [URLRewriteRule] {
        if let cached = cachedGlobalRewriteRules { return cached }
        guard let data = sharedDefaults.data(forKey: Keys.globalRewriteRules) else {
            return BuiltInRewriteRules.all
        }
        let savedRules: [URLRewriteRule]
        do {
            savedRules = try JSONDecoder().decode([URLRewriteRule].self, from: data)
                .map(BuiltInRewriteRules.current)
        } catch {
            YojamLogger.shared.log("Failed to decode rewrite rules: \(error.localizedDescription)")
            return BuiltInRewriteRules.all
        }
        // Deduplicate exact rewrite behaviour while ignoring IDs. This cleans up
        // built-ins from earlier builds that used random UUIDs without dropping
        // distinct rules that happen to share text fields.
        var seen = Set<RewriteRuleDeduplicationKey>()
        var deduped: [URLRewriteRule] = []
        for rule in savedRules {
            let key = RewriteRuleDeduplicationKey(rule)
            if seen.insert(key).inserted {
                deduped.append(rule)
            }
        }
        let savedIds = Set(deduped.map(\.id))
        let newBuiltIns = BuiltInRewriteRules.all.filter { !savedIds.contains($0.id) }
        // Also skip equivalent built-ins with old random IDs.
        let finalNew = newBuiltIns.filter { rule in
            !seen.contains(RewriteRuleDeduplicationKey(rule))
        }
        let result = deduped + finalNew
        cachedGlobalRewriteRules = result
        return result
    }

    // MARK: - Import / Export

    func exportJSON() throws -> Data {
        try encodeExport(makeSettingsExport())
    }

    /// The live config mirror is shared between Macs, so installation state
    /// must not depend on whichever Mac wrote the file last. Keep full-fidelity
    /// JSON for manual backups, while normalising runtime-only browser fields
    /// in the continuously synced mirror.
    func exportConfigMirrorJSON() throws -> Data {
        var export = makeSettingsExport()
        export.browsers = export.browsers.map(Self.portableBrowserEntry)
        export.emailClients = export.emailClients.map(Self.portableBrowserEntry)
        export.phoneClients = export.phoneClients.map(Self.portableBrowserEntry)
        return try encodeExport(export)
    }

    private func makeSettingsExport() -> SettingsExport {
        SettingsExport(
            version: SettingsExport.currentVersion,
            activationMode: activationMode,
            defaultSelection: defaultSelectionBehavior,
            verticalThreshold: verticalThreshold,
            soundEffects: soundEffectsEnabled,
            launchAtLogin: launchAtLogin,
            globalUTMStripping: globalUTMStrippingEnabled,
            shortlinkResolutionEnabled: shortlinkResolutionEnabled,
            shortlinkResolutionHosts: shortlinkResolutionHosts.sorted(),
            shortlinkResolutionMode: shortlinkResolutionMode,
            clipboardMonitoring: clipboardMonitoringEnabled,
            iCloudSync: iCloudSyncEnabled,
            debugLoggingEnabled: debugLoggingEnabled,
            periodicRescanInterval: periodicRescanInterval,
            browsers: loadBrowsers(),
            emailClients: loadEmailClients(),
            phoneClients: loadPhoneClients(),
            // Include built-in overrides so round-trip preserves user edits.
            rules: loadRules(),
            globalRewriteRules: loadGlobalRewriteRules(),
            utmStripList: utmStripList,
            suppressedClipboardDomains: suppressedClipboardDomains,
            pickerLayout: pickerLayout,
            pickerDirectionOverride: pickerDirectionOverride,
            recentURLRetention: recentURLRetention,
            recentURLRetentionMinutes: recentURLRetentionMinutes,
            deletedBuiltInRuleIds: deletedBuiltInRuleIds()
                .map(\.uuidString)
                .sorted(),
            learnedDomainPreferences: {
                guard let data = sharedDefaults.data(forKey: SharedRoutingStore.Keys.learnedDomainPreferences),
                      let decoded = try? JSONDecoder().decode([String: [String: Int]].self, from: data)
                else { return [:] }
                return decoded
            }()
        )
    }

    private func encodeExport(_ export: SettingsExport) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(export)
    }

    static func portableBrowserEntry(_ entry: BrowserEntry) -> BrowserEntry {
        var copy = entry
        // `isInstalled` is retained with a stable value for compatibility
        // with 1.2.0 decoders. Newer clients ignore it when importing a live
        // mirror and resolve availability on the local Mac instead.
        copy.isInstalled = true
        copy.lastSeenAt = nil
        return copy
    }

    func importJSON(_ data: Data) throws {
        let imported = try JSONDecoder().decode(SettingsExport.self, from: data)
        // Every export has these. Other JSON decodes too, as empty settings.
        guard imported.decodedKeys.isSuperset(of: [.version, .browsers, .rules]) else {
            throw Self.notAnExport
        }
        try applyImport(imported)
    }

    private static let notAnExport = DecodingError.dataCorrupted(
        DecodingError.Context(codingPath: [], debugDescription: "Not a Yojam settings export"))

    /// `isEdit` says that the file is known to have changed since Yojam last
    /// wrote or read it. Returns whether a change got a date that the file lacks.
    @discardableResult
    func importConfigMirrorJSON(_ data: Data, isEdit: Bool = false) throws -> Bool {
        let file = try JSONDecoder().decode(SettingsExport.self, from: data)
        guard file.isCompleteConfigMirror else { throw Self.notAnExport }
        var imported = file
        let sourceApps = ICloudSourceAppCompatibility(
            rules: loadRules().filter { $0.sourceApps.count > 1 })
        imported.rules = imported.rules.map {
            sourceApps.restoring(BuiltInRules.current($0), local: nil)
        }
        imported.globalRewriteRules = imported.globalRewriteRules.map(BuiltInRewriteRules.current)
        // Releases up to 1.2.0 wrote version 5 with installation dates, and switched
        // a built-in rule off when its app was missing. In any other file the user
        // switched the rule off, which RuleEngine knows by the date.
        let entries = imported.browsers + imported.emailClients + imported.phoneClients
        let switchesOffMissingApps = imported.version <= 5
            && entries.contains { $0.lastSeenAt != nil }
        for index in imported.rules.indices
            where imported.rules[index].isBuiltIn
                && !imported.rules[index].enabled
                && imported.rules[index].lastModifiedAt == nil {
            if switchesOffMissingApps {
                imported.rules[index].enabled = true
            } else {
                imported.rules[index].lastModifiedAt = Date()
            }
        }
        imported.browsers = preservingLocalBrowserState(
            in: imported.browsers, local: loadBrowsers())
        imported.emailClients = preservingLocalBrowserState(
            in: imported.emailClients, local: loadEmailClients())
        imported.phoneClients = preservingLocalBrowserState(
            in: imported.phoneClients, local: loadPhoneClients())
        if isEdit {
            func dated(_ entries: [BrowserEntry], _ current: [BrowserEntry]) -> [BrowserEntry] {
                datingEdits(
                    \.lastModifiedAt, in: entries.positionedByListOrder(),
                    since: current.positionedByListOrder())
            }
            imported.browsers = dated(imported.browsers, loadBrowsers())
            imported.emailClients = dated(imported.emailClients, loadEmailClients())
            imported.phoneClients = dated(imported.phoneClients, loadPhoneClients())
            imported.rules = datingEdits(
                \.lastModifiedAt, in: imported.rules, since: loadRules())
            imported.globalRewriteRules = datingEdits(
                \.lastModifiedAt, in: imported.globalRewriteRules, since: loadGlobalRewriteRules())
        }
        try applyImport(imported)
        func dates(_ export: SettingsExport) -> [Date?] {
            (export.browsers + export.emailClients + export.phoneClients).map(\.lastModifiedAt)
                + export.rules.map(\.lastModifiedAt)
                + export.globalRewriteRules.map(\.lastModifiedAt)
        }
        return dates(imported) != dates(file)
    }

    /// A hand edit leaves the date of an item as it was. Date it like a change
    /// in the app, or iCloud brings the earlier state back from another Mac.
    private func datingEdits<Item: Identifiable & Equatable>(
        _ date: WritableKeyPath<Item, Date?>, in edited: [Item], since current: [Item]
    ) -> [Item] where Item.ID == UUID {
        let now = Date()
        let current = Dictionary(current.map { ($0.id, $0) }) { first, _ in first }
        return edited.map { item in
            guard let before = current[item.id], item != before else { return item }
            if item[keyPath: date] != before[keyPath: date] {
                guard let lastSaved = handEdits[item.id] as? Item,
                      item[keyPath: date] == lastSaved[keyPath: date] else { return item }
                // Unchanged in the editor. The current state can be newer, from iCloud.
                if item == lastSaved { return before }
            }
            handEdits[item.id] = item
            var dated = item
            dated[keyPath: date] = now
            return dated
        }
    }

    /// Preserve state that describes this Mac, not the shared configuration.
    /// UUID is authoritative; the identity fallback handles older files whose
    /// entry IDs were regenerated while retaining the same app/profile row.
    func preservingLocalBrowserState(
        in incoming: [BrowserEntry], local: [BrowserEntry]
    ) -> [BrowserEntry] {
        var localById: [UUID: BrowserEntry] = [:]
        for entry in local where localById[entry.id] == nil {
            localById[entry.id] = entry
        }
        return incoming.map { entry in
            let matchingIdEntry = localById[entry.id].flatMap { candidate in
                Self.sameAppTarget(candidate, entry) ? candidate : nil
            }
            let localEntry = matchingIdEntry
                ?? local.first(where: { Self.sameBrowserIdentity($0, entry) })
            var copy = entry
            if let localEntry {
                copy.isInstalled = localEntry.isInstalled
                copy.lastSeenAt = localEntry.lastSeenAt
            } else {
                copy.isInstalled = Self.isInstalledOnThisMac(entry)
                copy.lastSeenAt = copy.isInstalled ? Date() : nil
            }
            return copy
        }
    }

    private static func sameBrowserIdentity(
        _ lhs: BrowserEntry, _ rhs: BrowserEntry
    ) -> Bool {
        lhs.bundleIdentifier.caseInsensitiveCompare(rhs.bundleIdentifier) == .orderedSame
            && normalizedIdentityValue(lhs.profileId) == normalizedIdentityValue(rhs.profileId)
            && normalizedIdentityValue(lhs.userDataDirectory)
                == normalizedIdentityValue(rhs.userDataDirectory)
            && normalizedIdentityValue(lhs.customLaunchArgs)
                == normalizedIdentityValue(rhs.customLaunchArgs)
            && lhs.openInPrivateWindow == rhs.openInPrivateWindow
            && lhs.openAsNewInstance == rhs.openAsNewInstance
    }

    private static func sameAppTarget(
        _ lhs: BrowserEntry, _ rhs: BrowserEntry
    ) -> Bool {
        lhs.bundleIdentifier.caseInsensitiveCompare(rhs.bundleIdentifier) == .orderedSame
    }

    private static func normalizedIdentityValue(_ value: String?) -> String {
        let trimmed = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return (trimmed as NSString).expandingTildeInPath
    }

    private static func isInstalledOnThisMac(_ entry: BrowserEntry) -> Bool {
        if entry.bundleIdentifier.hasPrefix("/") {
            return FileManager.default.isExecutableFile(atPath: entry.bundleIdentifier)
        }
        return NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: entry.bundleIdentifier) != nil
    }

    /// A target that runs more than "open this URL in that app".
    private struct LaunchCommand: Hashable {
        let target: String
        let arguments: String?

        init?(_ target: String, _ arguments: String?) {
            guard target.hasPrefix("/") || arguments != nil else { return nil }
            self.target = target
            self.arguments = arguments
        }
    }

    private func enabledLaunchCommands() -> Set<LaunchCommand> {
        let entries = loadBrowsers() + loadEmailClients() + loadPhoneClients()
        return Set(entries.filter(\.enabled).compactMap {
            LaunchCommand($0.bundleIdentifier, $0.customLaunchArgs)
        } + loadRules().filter(\.enabled).compactMap {
            LaunchCommand($0.targetBundleId, $0.ruleCustomLaunchArgs)
        })
    }

    /// An older release did not export all settings. One that is missing in the
    /// file stays as it is.
    private func completed(_ file: SettingsExport) -> SettingsExport {
        let current = makeSettingsExport()
        var result = file
        func keep<Value>(
            _ value: WritableKeyPath<SettingsExport, Value>, _ key: SettingsExport.CodingKeys
        ) {
            if !file.decodedKeys.contains(key) { result[keyPath: value] = current[keyPath: value] }
        }
        keep(\.activationMode, .activationMode)
        keep(\.defaultSelection, .defaultSelection)
        keep(\.verticalThreshold, .verticalThreshold)
        keep(\.soundEffects, .soundEffects)
        keep(\.launchAtLogin, .launchAtLogin)
        keep(\.globalUTMStripping, .globalUTMStripping)
        keep(\.clipboardMonitoring, .clipboardMonitoring)
        keep(\.iCloudSync, .iCloudSync)
        keep(\.debugLoggingEnabled, .debugLoggingEnabled)
        keep(\.periodicRescanInterval, .periodicRescanInterval)
        keep(\.pickerLayout, .pickerLayout)
        if !file.decodedKeys.contains(.pickerInvertOrder) {
            keep(\.pickerDirectionOverride, .pickerDirectionOverride)
        }
        keep(\.recentURLRetention, .recentURLRetention)
        keep(\.recentURLRetentionMinutes, .recentURLRetentionMinutes)
        keep(\.shortlinkResolutionEnabled, .shortlinkResolutionEnabled)
        keep(\.shortlinkResolutionHosts, .shortlinkResolutionHosts)
        keep(\.shortlinkResolutionMode, .shortlinkResolutionMode)
        keep(\.emailClients, .emailClients)
        keep(\.phoneClients, .phoneClients)
        keep(\.globalRewriteRules, .globalRewriteRules)
        keep(\.utmStripList, .utmStripList)
        keep(\.suppressedClipboardDomains, .suppressedClipboardDomains)
        keep(\.deletedBuiltInRuleIds, .deletedBuiltInRuleIds)
        keep(\.learnedDomainPreferences, .learnedDomainPreferences)
        return result
    }

    private func applyImport(_ file: SettingsExport) throws {
        let imported = completed(file)
        if activationMode != imported.activationMode {
            activationMode = imported.activationMode
        }
        if defaultSelectionBehavior != imported.defaultSelection {
            defaultSelectionBehavior = imported.defaultSelection
        }
        // §43: Clamp imported values to valid ranges
        let importedVerticalThreshold = max(4, min(imported.verticalThreshold, 20))
        if verticalThreshold != importedVerticalThreshold {
            verticalThreshold = importedVerticalThreshold
        }
        if soundEffectsEnabled != imported.soundEffects {
            soundEffectsEnabled = imported.soundEffects
        }
        if launchAtLogin != imported.launchAtLogin {
            launchAtLogin = imported.launchAtLogin
        }
        if globalUTMStrippingEnabled != imported.globalUTMStripping {
            globalUTMStrippingEnabled = imported.globalUTMStripping
        }
        if shortlinkResolutionHosts != Set(imported.shortlinkResolutionHosts) {
            shortlinkResolutionHosts = ShortlinkResolver.canonicalHostAllowlist(
                imported.shortlinkResolutionHosts)
        }
        if shortlinkResolutionMode != imported.shortlinkResolutionMode {
            shortlinkResolutionMode = imported.shortlinkResolutionMode
        }
        if shortlinkResolutionEnabled != imported.shortlinkResolutionEnabled {
            shortlinkResolutionEnabled = imported.shortlinkResolutionEnabled
        }
        if clipboardMonitoringEnabled != imported.clipboardMonitoring {
            clipboardMonitoringEnabled = imported.clipboardMonitoring
        }
        if iCloudSyncEnabled != imported.iCloudSync {
            iCloudSyncEnabled = imported.iCloudSync
        }
        if debugLoggingEnabled != imported.debugLoggingEnabled {
            debugLoggingEnabled = imported.debugLoggingEnabled
        }
        let importedRescanInterval = max(60, min(imported.periodicRescanInterval, 86400))
        if periodicRescanInterval != importedRescanInterval {
            periodicRescanInterval = importedRescanInterval
        }
        if pickerLayout != imported.pickerLayout {
            pickerLayout = imported.pickerLayout
        }
        if pickerDirectionOverride != imported.pickerDirectionOverride {
            pickerDirectionOverride = imported.pickerDirectionOverride
        }
        if recentURLRetention != imported.recentURLRetention {
            recentURLRetention = imported.recentURLRetention
        }
        let importedRetentionMinutes = max(1, min(imported.recentURLRetentionMinutes, 1440))
        if recentURLRetentionMinutes != importedRetentionMinutes {
            recentURLRetentionMinutes = importedRetentionMinutes
        }
        // Restore user-deleted built-in tombstones from the export payload.
        let importedDeletedIds = Set(imported.deletedBuiltInRuleIds.compactMap { UUID(uuidString: $0) })
        if deletedBuiltInRuleIds() != importedDeletedIds {
            if importedDeletedIds.isEmpty {
                clearDeletedBuiltInRuleIds()
            } else {
                sharedDefaults.set(
                    importedDeletedIds.map(\.uuidString),
                    forKey: Keys.deletedBuiltInRuleIds)
                configMirrorDataDidChange.send()
            }
        }
        // Security: a path-based target or custom launch arguments run a command,
        // so an imported file must not switch one on by itself. A command that is
        // already enabled on this Mac keeps the state the file gives it.
        let approved = enabledLaunchCommands()
        func sanitized(_ entries: [BrowserEntry]) -> [BrowserEntry] {
            entries.positionedByListOrder().map { entry in
                var e = entry
                if let command = LaunchCommand(e.bundleIdentifier, e.customLaunchArgs),
                   !approved.contains(command) {
                    e.enabled = false
                }
                return e
            }
        }
        let sanitizedBrowsers = sanitized(imported.browsers)
        let sanitizedEmailClients = sanitized(imported.emailClients)
        let sanitizedPhoneClients = sanitized(imported.phoneClients)
        if loadBrowsers() != sanitizedBrowsers {
            saveBrowsers(sanitizedBrowsers)
        }
        if loadEmailClients() != sanitizedEmailClients {
            saveEmailClients(sanitizedEmailClients)
        }
        if loadPhoneClients() != sanitizedPhoneClients {
            savePhoneClients(sanitizedPhoneClients)
        }
        // Disable imported rules with an invalid regex, and rules that can execute
        // arbitrary commands. Users can re-enable them manually after review.
        // Rules with absolute-path `targetBundleId` are a code-execution vector
        // because RuleEngine supports bare paths; ruleCustomLaunchArgs can also
        // invoke command-line behavior through a trusted browser bundle.
        // An invalid rule stays in the list, so the text the user wrote is not lost.
        let validatedImportedRules: [Rule] = imported.rules.map { rule in
            var sanitized = rule
            if rule.matchType == .regex,
               !RegexMatcher.isValid(pattern: rule.pattern) {
                sanitized.enabled = false
            }
            if let command = LaunchCommand(sanitized.targetBundleId, sanitized.ruleCustomLaunchArgs),
               !approved.contains(command) {
                sanitized.enabled = false
            }
            return sanitized
        }
        // Save imported rules verbatim; loadRules() will insert fresh built-ins
        // for any UUIDs that are missing and not tombstoned.
        if loadRules() != validatedImportedRules {
            saveRules(validatedImportedRules)
        }
        if loadGlobalRewriteRules() != imported.globalRewriteRules {
            saveGlobalRewriteRules(imported.globalRewriteRules)
        }
        if utmStripList != imported.utmStripList {
            utmStripList = imported.utmStripList
        }
        if suppressedClipboardDomains != imported.suppressedClipboardDomains {
            // Clamp to prevent clipboard-check O(n) blow-up
            suppressedClipboardDomains = Array(imported.suppressedClipboardDomains.prefix(1000))
        }
        // Always restore learned domain preferences, even when empty, so
        // importing a config with `{}` clears stale state.
        let currentLearnedPreferences: [String: [String: Int]] = {
            guard let data = sharedDefaults.data(
                forKey: SharedRoutingStore.Keys.learnedDomainPreferences),
                  let decoded = try? JSONDecoder().decode(
                    [String: [String: Int]].self, from: data) else {
                return [:]
            }
            return decoded
        }()
        if currentLearnedPreferences != imported.learnedDomainPreferences,
           let data = try? JSONEncoder().encode(imported.learnedDomainPreferences) {
            sharedDefaults.set(
                data, forKey: SharedRoutingStore.Keys.learnedDomainPreferences)
            configMirrorDataDidChange.send()
        }
    }

    func resetToDefaults() {
        // Clear app-only settings
        if let domain = defaultsDomainName {
            defaults.removePersistentDomain(forName: domain)
        }
        // Clear shared routing settings
        sharedStore.removeAll()
        self.isEnabled = true
        self.activationMode = .always
        self.defaultSelectionBehavior = .alwaysFirst
        self.globalUTMStrippingEnabled = false
        self.soundEffectsEnabled = false
        self.clipboardMonitoringEnabled = false
        self.iCloudSyncEnabled = false
        self.launchAtLogin = false
        self.verticalThreshold = 8
        self.isFirstLaunch = true
        self.debugLoggingEnabled = false
        self.periodicRescanInterval = 1800
        self.utmStripList = URLTrackerStripper.defaultParameters
        self.suppressedClipboardDomains = []
        self.pickerLayout = .auto
        self.pickerDirectionOverride = .system
        self.recentURLRetention = .forever
        self.recentURLRetentionMinutes = 30
        self.shortlinkResolutionEnabled = false
        self.shortlinkResolutionHosts = ShortlinkResolver.defaultShortenerHosts
        self.shortlinkResolutionMode = .exactHostHTTPAndHTTPS
        self.hasDismissedQuickStart = false
        self.quickStartVisitedActivation = false
        self.quickStartVisitedBrowsers = false
        self.quickStartVisitedTester = false
        self.completedImporterOfferVersion = 0
        self.configFilePath = nil
        self.lastNativeMessagingRegistrationKey = nil
        saveBrowsers([])
        saveEmailClients([])
        savePhoneClients([])
        saveRules(BuiltInRules.all)
        saveGlobalRewriteRules(BuiltInRewriteRules.all)
        clearDeletedBuiltInRuleIds()
        objectWillChange.send()
    }
}

struct SettingsExport: Codable {
    static let currentVersion = 6

    let version: Int
    let hasExplicitVersion: Bool
    let decodedKeys: Set<CodingKeys>
    var activationMode: ActivationMode
    var defaultSelection: DefaultSelectionBehavior
    var verticalThreshold: Int
    var soundEffects: Bool
    var launchAtLogin: Bool
    var globalUTMStripping: Bool
    var shortlinkResolutionEnabled: Bool
    var shortlinkResolutionHosts: [String]
    var shortlinkResolutionMode: ShortlinkResolutionMode
    var clipboardMonitoring: Bool
    var iCloudSync: Bool
    var debugLoggingEnabled: Bool
    var periodicRescanInterval: TimeInterval
    var browsers: [BrowserEntry]
    var emailClients: [BrowserEntry]
    var phoneClients: [BrowserEntry]
    var rules: [Rule]
    var globalRewriteRules: [URLRewriteRule]
    var utmStripList: [String]
    var suppressedClipboardDomains: [String]
    var pickerLayout: PickerLayout
    var pickerDirectionOverride: PickerDirectionOverride
    var recentURLRetention: RecentURLRetention
    var recentURLRetentionMinutes: Int
    var deletedBuiltInRuleIds: [String]
    var learnedDomainPreferences: [String: [String: Int]]

    enum CodingKeys: String, CodingKey, CaseIterable, Hashable {
        case version, activationMode, defaultSelection, verticalThreshold
        case soundEffects, launchAtLogin, globalUTMStripping
        case shortlinkResolutionEnabled, shortlinkResolutionHosts
        case shortlinkResolutionMode
        case clipboardMonitoring
        case iCloudSync, debugLoggingEnabled
        case periodicRescanInterval, browsers, emailClients, phoneClients, rules
        case globalRewriteRules, utmStripList, suppressedClipboardDomains
        case pickerLayout, pickerDirectionOverride
        // Legacy key accepted on decode for migration from v4 exports.
        case pickerInvertOrder
        case recentURLRetention, recentURLRetentionMinutes
        case deletedBuiltInRuleIds
        case learnedDomainPreferences
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(activationMode, forKey: .activationMode)
        try c.encode(defaultSelection, forKey: .defaultSelection)
        try c.encode(verticalThreshold, forKey: .verticalThreshold)
        try c.encode(soundEffects, forKey: .soundEffects)
        try c.encode(launchAtLogin, forKey: .launchAtLogin)
        try c.encode(globalUTMStripping, forKey: .globalUTMStripping)
        try c.encode(shortlinkResolutionEnabled, forKey: .shortlinkResolutionEnabled)
        try c.encode(shortlinkResolutionHosts, forKey: .shortlinkResolutionHosts)
        try c.encode(shortlinkResolutionMode, forKey: .shortlinkResolutionMode)
        try c.encode(clipboardMonitoring, forKey: .clipboardMonitoring)
        try c.encode(iCloudSync, forKey: .iCloudSync)
        try c.encode(debugLoggingEnabled, forKey: .debugLoggingEnabled)
        try c.encode(periodicRescanInterval, forKey: .periodicRescanInterval)
        try c.encode(browsers, forKey: .browsers)
        try c.encode(emailClients, forKey: .emailClients)
        try c.encode(phoneClients, forKey: .phoneClients)
        try c.encode(rules, forKey: .rules)
        try c.encode(globalRewriteRules, forKey: .globalRewriteRules)
        try c.encode(utmStripList, forKey: .utmStripList)
        try c.encode(suppressedClipboardDomains, forKey: .suppressedClipboardDomains)
        try c.encode(pickerLayout, forKey: .pickerLayout)
        try c.encode(pickerDirectionOverride, forKey: .pickerDirectionOverride)
        try c.encode(recentURLRetention, forKey: .recentURLRetention)
        try c.encode(recentURLRetentionMinutes, forKey: .recentURLRetentionMinutes)
        try c.encode(deletedBuiltInRuleIds, forKey: .deletedBuiltInRuleIds)
        try c.encode(learnedDomainPreferences, forKey: .learnedDomainPreferences)
    }

    init(version: Int, activationMode: ActivationMode,
         defaultSelection: DefaultSelectionBehavior, verticalThreshold: Int,
         soundEffects: Bool, launchAtLogin: Bool, globalUTMStripping: Bool,
         shortlinkResolutionEnabled: Bool = false,
         shortlinkResolutionHosts: [String] = ShortlinkResolver.defaultShortenerHosts.sorted(),
         shortlinkResolutionMode: ShortlinkResolutionMode = .exactHostHTTPAndHTTPS,
         clipboardMonitoring: Bool, iCloudSync: Bool,
         debugLoggingEnabled: Bool, periodicRescanInterval: TimeInterval,
         browsers: [BrowserEntry], emailClients: [BrowserEntry],
         phoneClients: [BrowserEntry] = [],
         rules: [Rule], globalRewriteRules: [URLRewriteRule],
         utmStripList: [String], suppressedClipboardDomains: [String] = [],
         pickerLayout: PickerLayout = .auto,
         pickerDirectionOverride: PickerDirectionOverride = .system,
         recentURLRetention: RecentURLRetention = .forever,
         recentURLRetentionMinutes: Int = 30,
         deletedBuiltInRuleIds: [String] = [],
         learnedDomainPreferences: [String: [String: Int]] = [:]) {
        self.version = version
        self.hasExplicitVersion = true
        self.decodedKeys = Set(CodingKeys.allCases)
        self.activationMode = activationMode
        self.defaultSelection = defaultSelection
        self.verticalThreshold = verticalThreshold
        self.soundEffects = soundEffects
        self.launchAtLogin = launchAtLogin
        self.globalUTMStripping = globalUTMStripping
        self.shortlinkResolutionEnabled = shortlinkResolutionEnabled
        self.shortlinkResolutionHosts = ShortlinkResolver.canonicalHostAllowlist(
            shortlinkResolutionHosts).sorted()
        self.shortlinkResolutionMode = shortlinkResolutionMode
        self.clipboardMonitoring = clipboardMonitoring
        self.iCloudSync = iCloudSync
        self.debugLoggingEnabled = debugLoggingEnabled
        self.periodicRescanInterval = periodicRescanInterval
        self.browsers = browsers
        self.emailClients = emailClients
        self.phoneClients = phoneClients
        self.rules = rules
        self.globalRewriteRules = globalRewriteRules
        self.utmStripList = utmStripList
        self.suppressedClipboardDomains = suppressedClipboardDomains
        self.pickerLayout = pickerLayout
        self.pickerDirectionOverride = pickerDirectionOverride
        self.recentURLRetention = recentURLRetention
        self.recentURLRetentionMinutes = recentURLRetentionMinutes
        self.deletedBuiltInRuleIds = deletedBuiltInRuleIds
        self.learnedDomainPreferences = learnedDomainPreferences
    }

    // §52: Use decodeIfPresent for all fields to tolerate version migration
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A null counts as missing, so that it cannot stand for an empty list.
        decodedKeys = Set(try container.allKeys.filter { try !container.decodeNil(forKey: $0) })
        let decodedVersion = try container.decodeIfPresent(Int.self, forKey: .version)
        hasExplicitVersion = decodedVersion != nil
        version = decodedVersion ?? 5
        activationMode = try container.decodeIfPresent(ActivationMode.self, forKey: .activationMode) ?? .always
        defaultSelection = try container.decodeIfPresent(DefaultSelectionBehavior.self, forKey: .defaultSelection) ?? .alwaysFirst
        verticalThreshold = try container.decodeIfPresent(Int.self, forKey: .verticalThreshold) ?? 8
        soundEffects = try container.decodeIfPresent(Bool.self, forKey: .soundEffects) ?? false
        launchAtLogin = try container.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? false
        globalUTMStripping = try container.decodeIfPresent(Bool.self, forKey: .globalUTMStripping) ?? false
        shortlinkResolutionEnabled = try container.decodeIfPresent(
            Bool.self,
            forKey: .shortlinkResolutionEnabled) ?? false
        shortlinkResolutionHosts = ShortlinkResolver.canonicalHostAllowlist(
            try container.decodeIfPresent(
                [String].self,
                forKey: .shortlinkResolutionHosts)
                ?? ShortlinkResolver.defaultShortenerHosts.sorted()).sorted()
        shortlinkResolutionMode = try container.decodeIfPresent(
            ShortlinkResolutionMode.self,
            forKey: .shortlinkResolutionMode) ?? .exactHostHTTPAndHTTPS
        clipboardMonitoring = try container.decodeIfPresent(Bool.self, forKey: .clipboardMonitoring) ?? false
        iCloudSync = try container.decodeIfPresent(Bool.self, forKey: .iCloudSync) ?? false
        debugLoggingEnabled = try container.decodeIfPresent(Bool.self, forKey: .debugLoggingEnabled) ?? false
        periodicRescanInterval = try container.decodeIfPresent(TimeInterval.self, forKey: .periodicRescanInterval) ?? 1800
        browsers = try container.decodeIfPresent([BrowserEntry].self, forKey: .browsers) ?? []
        emailClients = try container.decodeIfPresent([BrowserEntry].self, forKey: .emailClients) ?? []
        phoneClients = try container.decodeIfPresent([BrowserEntry].self, forKey: .phoneClients) ?? []
        rules = try container.decodeIfPresent([Rule].self, forKey: .rules) ?? []
        globalRewriteRules = try container.decodeIfPresent([URLRewriteRule].self, forKey: .globalRewriteRules) ?? []
        utmStripList = try container.decodeIfPresent([String].self, forKey: .utmStripList) ?? URLTrackerStripper.defaultParameters
        suppressedClipboardDomains = try container.decodeIfPresent([String].self, forKey: .suppressedClipboardDomains) ?? []
        pickerLayout = try container.decodeIfPresent(PickerLayout.self, forKey: .pickerLayout) ?? .auto
        // Migrate legacy pickerInvertOrder → pickerDirectionOverride (.rtl if was true).
        if let direction = try container.decodeIfPresent(PickerDirectionOverride.self, forKey: .pickerDirectionOverride) {
            pickerDirectionOverride = direction
        } else if let legacy = try container.decodeIfPresent(Bool.self, forKey: .pickerInvertOrder) {
            pickerDirectionOverride = legacy ? .rtl : .system
        } else {
            pickerDirectionOverride = .system
        }
        recentURLRetention = try container.decodeIfPresent(RecentURLRetention.self, forKey: .recentURLRetention) ?? .forever
        recentURLRetentionMinutes = try container.decodeIfPresent(Int.self, forKey: .recentURLRetentionMinutes) ?? 30
        deletedBuiltInRuleIds = try container.decodeIfPresent([String].self, forKey: .deletedBuiltInRuleIds) ?? []
        learnedDomainPreferences = try container.decodeIfPresent([String: [String: Int]].self, forKey: .learnedDomainPreferences) ?? [:]
    }

    var isCompleteConfigMirror: Bool {
        let required: Set<CodingKeys> = [
            .version, .activationMode, .defaultSelection, .verticalThreshold,
            .soundEffects, .launchAtLogin, .globalUTMStripping,
            .clipboardMonitoring, .iCloudSync, .debugLoggingEnabled,
            .periodicRescanInterval, .browsers, .emailClients, .phoneClients, .rules,
            .globalRewriteRules, .utmStripList, .suppressedClipboardDomains,
            .pickerLayout, .pickerDirectionOverride, .recentURLRetention,
            .recentURLRetentionMinutes, .deletedBuiltInRuleIds,
            .learnedDomainPreferences
        ]
        return decodedKeys.isSuperset(of: required)
    }
}
