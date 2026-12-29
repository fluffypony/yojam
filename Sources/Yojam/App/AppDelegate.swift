import AppKit
import Combine
import SwiftUI
import TipKit
import YojamCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The running delegate, for App Intents. `NSApp.delegate` is SwiftUI's
    /// own wrapper under `@NSApplicationDelegateAdaptor`.
    private(set) static weak var shared: AppDelegate?

    // MARK: - Core Subsystems
    let settingsStore = SettingsStore()
    let browserManager: BrowserManager
    let ruleEngine: RuleEngine
    let urlRewriter: URLRewriter
    let utmStripper: UTMStripper
    let recentURLsManager = RecentURLsManager()
    let routingSuggestionEngine: RoutingSuggestionEngine
    let routingConfigurationBuilder: RoutingConfigurationBuilder
    private let appLauncher = AppLauncher()

    // MARK: - Auto Update (Sparkle)
    let updateCenter = UpdateCenter()

    /// Bridged from YojamApp so we can open the preferences window from
    /// AppKit code without the deprecated showSettingsWindow: selector.
    /// Typed as a plain closure because we now use a Window scene with
    /// `openWindow(id:)` rather than the Settings scene's OpenSettingsAction.
    var openSettingsAction: (() -> Void)?

    // MARK: - Detection
    private var appInstallMonitor: AppInstallMonitor!
    private var workspaceObserver: WorkspaceObserver!
    private var periodicScanner: PeriodicScanner!
    private var changeReconciler: ChangeReconciler!

    // MARK: - UI
    private var statusBarController: StatusBarController!
    private var pickerPanel: PickerPanel?
    private let pickerQueue = PickerQueue()
    private var preferencesWindowWasExplicitlyOpened = false

    // MARK: - Optional subsystems
    private var clipboardMonitor: ClipboardMonitor?
    private var iCloudSyncManager: ICloudSyncManager?
    private var authenticationSessionHandler: AuthenticationSessionHandler?
    var configFileManager: ConfigFileManager?

    // MARK: - State
    private var cancellables = Set<AnyCancellable>()
    private var recentlyRoutedURLs: [String: Date] = [:]
    private var recentlyOpenedLinks = RecentlyOpenedLinks()
    private var activeAuthenticationSessionIDs = Set<UUID>()
    private var pickerAuthenticationSessionID: UUID?
    private let deduplicationWindow: TimeInterval = 0.5
    private var pendingRequests: [IncomingLinkRequest] = []
    private var requestRoutingTail: Task<Void, Never>?
    private var authenticationPreparationTasks: [
        UUID: (generation: Int, task: Task<Void, Never>)
    ] = [:]
    private var requestRoutingGeneration = 0
    private var pendingFirstLaunchPreferencesWorkItem: DispatchWorkItem?
    private var isFinishedLaunching = false
    private var wasLaunchedByAuthenticationServices = false
    // P14: Scheduled cleanup instead of per-click filter+copy
    private var dedupCleanupTimer: Timer?

    override init() {
        let store = settingsStore
        browserManager = BrowserManager(settingsStore: store)
        ruleEngine = RuleEngine(settingsStore: store)
        urlRewriter = URLRewriter(settingsStore: store)
        utmStripper = UTMStripper(settingsStore: store)
        routingSuggestionEngine = RoutingSuggestionEngine {
            store.configMirrorDataDidChange.send()
        }
        routingConfigurationBuilder = RoutingConfigurationBuilder(
            settingsStore: store,
            browserManager: browserManager,
            ruleEngine: ruleEngine,
            routingSuggestionEngine: routingSuggestionEngine)
        super.init()
        Self.shared = self
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        let application = notification.object as? NSApplication ?? NSApplication.shared
        application.servicesProvider = self

        // AuthenticationServices can deliver its request as soon as the app
        // starts. Install the handler before any launch-time registration work.
        let authenticationSessionHandler = AuthenticationSessionHandler(
            onRequest: { [weak self] id, request in
                self?.beginAuthenticationSession(id: id, request: request)
            },
            onCancel: { [weak self] id in
                self?.cancelAuthenticationSession(id: id)
            })
        self.authenticationSessionHandler = authenticationSessionHandler
        wasLaunchedByAuthenticationServices = authenticationSessionHandler.install()

        // Updating Yojam can add or change Launch Services declarations. Force
        // their refresh so AuthenticationServices does not need a login or
        // restart before it recognises Yojam as an authentication browser.
        let registrationStatus = LaunchServicesRegistration.refresh()
        if registrationStatus != noErr {
            YojamLogger.shared.log(
                "Launch Services registration failed with status \(registrationStatus)")
        }

        // Prevent Yojam from appearing in Cmd+Tab and the Dock.
        // Two-step: .prohibited first to avoid a brief Dock icon flash,
        // then .accessory in didFinishLaunching so we can show windows.
        application.setActivationPolicy(.prohibited)

        // Register URL handler early so cold-launch URLs aren't lost.
        // URLs arriving before didFinishLaunching are queued in pendingRequests.
        NSAppleEventManager.shared().setEventHandler(
            self,
            andSelector: #selector(handleGetURL(event:reply:)),
            forEventClass: AEEventClass(kInternetEventClass),
            andEventID: AEEventID(kAEGetURL))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        // Every NSWindow gets inspected as it appears so the preferences
        // Window scene's NSWindow picks up our minSize floor even when it
        // was created by SwiftUI before showPreferences() ran. Relying on
        // identifySettingsWindow() inside showPreferences() misses the
        // scene-autoopened window entirely.
        // Selector-based observer — AppDelegate is @MainActor, and AppKit
        // posts window notifications on the main thread, so the callback
        // is main-actor-isolated without needing a Sendable-note hop.
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(windowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nil)

        // TipKit
        try? Tips.configure([
            .displayFrequency(.daily),
            .datastoreLocation(.applicationDefault)
        ])

        // iCloud sync
        if settingsStore.iCloudSyncEnabled {
            iCloudSyncManager = ICloudSyncManager(
                settingsStore: settingsStore)
            iCloudSyncManager?.browserManager = browserManager
            iCloudSyncManager?.ruleEngine = ruleEngine
            iCloudSyncManager?.startSync()
        }

        // @Published notifies before the value changes. Sync reads the setting
        // when it starts, so deliver on the next run loop turn.
        settingsStore.$iCloudSyncEnabled.dropFirst().receive(on: RunLoop.main).sink { [weak self] enabled in
            guard let self else { return }
            if enabled {
                self.iCloudSyncManager = ICloudSyncManager(settingsStore: self.settingsStore)
                self.iCloudSyncManager?.browserManager = self.browserManager
                self.iCloudSyncManager?.ruleEngine = self.ruleEngine
                self.iCloudSyncManager?.startSync()
            } else {
                self.iCloudSyncManager?.stopSync()
                self.iCloudSyncManager = nil
            }
        }.store(in: &cancellables)

        // Flat-file config sync. Mirror every exported settings change.
        // Runs after the first iCloud merge, so that a file edited while Yojam
        // was closed wins over the cloud copy, and before detection, so that
        // the import cannot drop a browser that detection just found.
        configFileManager = ConfigFileManager(settingsStore: settingsStore) { [weak self] in
            guard let self else { return }
            self.browserManager.browsers = self.settingsStore.loadBrowsers()
            self.browserManager.emailClients = self.settingsStore.loadEmailClients()
            self.browserManager.phoneClients = self.settingsStore.loadPhoneClients()
            self.ruleEngine.reloadRules()
            self.routingSuggestionEngine.reloadFromDefaults()
        }
        configFileManager?.start()

        // Detection layer
        changeReconciler = ChangeReconciler(browserManager: browserManager)
        appInstallMonitor = AppInstallMonitor(
            reconciler: changeReconciler)
        workspaceObserver = WorkspaceObserver(
            reconciler: changeReconciler)
        periodicScanner = PeriodicScanner(
            reconciler: changeReconciler,
            interval: settingsStore.periodicRescanInterval)

        appInstallMonitor.startMonitoring()
        workspaceObserver.startObserving()
        periodicScanner.start()

        // Menu bar
        statusBarController = StatusBarController(
            browserManager: browserManager,
            recentURLsManager: recentURLsManager,
            settingsStore: settingsStore,
            updateCenter: updateCenter,
            onReopen: { [weak self] url in
                let request = IncomingLinkRequest(url: url, origin: .clipboard)
                self?.enqueueOrHandle(request)
            },
            onOpenPreferences: { [weak self] in self?.showPreferences() },
            onToggleEnabled: { [weak self] in
                self?.settingsStore.isEnabled.toggle()
            },
            onShowQuickStart: { [weak self] in
                guard let self else { return }
                self.settingsStore.hasDismissedQuickStart = false
                self.showPreferences()
            },
            onShowKeyboardShortcuts: { [weak self] in
                guard let self else { return }
                self.settingsStore.pendingScrollToSection = "Picker"
                self.showPreferences()
            })

        // Sparkle starts once the status item exists, so a check that finishes
        // right away has something to badge.
        updateCenter.start()

        // Recent URL retention
        recentURLsManager.configure(
            retention: settingsStore.recentURLRetention,
            retentionMinutes: settingsStore.recentURLRetentionMinutes)

        settingsStore.$recentURLRetention.dropFirst().sink { [weak self] retention in
            guard let self else { return }
            self.recentURLsManager.configure(
                retention: retention,
                retentionMinutes: self.settingsStore.recentURLRetentionMinutes)
        }.store(in: &cancellables)

        settingsStore.$recentURLRetentionMinutes.dropFirst().sink { [weak self] minutes in
            guard let self else { return }
            self.recentURLsManager.configure(
                retention: self.settingsStore.recentURLRetention,
                retentionMinutes: minutes)
        }.store(in: &cancellables)

        // Clipboard
        if settingsStore.clipboardMonitoringEnabled {
            startClipboardMonitor()
        }

        // Dynamic service toggles
        settingsStore.$clipboardMonitoringEnabled.dropFirst().sink { [weak self] enabled in
            if enabled { self?.startClipboardMonitor() }
            else { self?.clipboardMonitor?.stop(); self?.clipboardMonitor = nil }
        }.store(in: &cancellables)

        // R4: Debounce scanner recreation to avoid rapid teardown/setup cycles
        settingsStore.$periodicRescanInterval.dropFirst()
            .debounce(for: .seconds(2), scheduler: RunLoop.main)
            .sink { [weak self] interval in
                guard let self else { return }
                self.periodicScanner.stop()
                self.periodicScanner = PeriodicScanner(
                    reconciler: self.changeReconciler, interval: interval)
                self.periodicScanner.start()
            }.store(in: &cancellables)

        // First launch
        let isFirst = settingsStore.isFirstLaunch
        if isFirst && !wasLaunchedByAuthenticationServices {
            DefaultBrowserManager.promptSetDefault()
            settingsStore.isFirstLaunch = false
            // Auto-open Preferences so the user sees the Quick Start card
            if pendingRequests.isEmpty {
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.pendingFirstLaunchPreferencesWorkItem = nil
                    guard self.pendingRequests.isEmpty else { return }
                    self.showPreferences()
                }
                pendingFirstLaunchPreferencesWorkItem = workItem
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
            }
        }

        // The preferences Window scene may auto-open at launch. Close it
        // on launches where we don't explicitly want it visible, including
        // Finder document opens that queue pending routing requests.
        if !isFirst || !pendingRequests.isEmpty || wasLaunchedByAuthenticationServices {
            closeAutoOpenedPreferencesWindow(retryCount: pendingRequests.isEmpty ? 3 : 8)
        }

        // Update manifests when their content or installed browser set changes.
        // Unchanged launches avoid browser directories that can require TCC access.
        NativeMessagingInstaller.reconcileInstalled(settingsStore: settingsStore)

        // Belt-and-suspenders: if the user later trashes Yojam.app without
        // using the in-app Uninstall flow, a periodic LaunchAgent sweeps
        // remaining user state. This only rewrites/reloads files when the
        // helper is missing, drifted, or tracking a moved app bundle.
        SelfCleanupInstaller.installOrRefresh()

        // pbs caches the path it found our Services entry in. Make it rescan
        // once per install location and version so "Open in Yojam" never
        // points at a copy that no longer exists (issue #37).
        ServicesMenuRegistration.refreshIfNeeded(settingsStore: settingsStore)

        drainPendingLaunchRequests()
    }

    func applicationWillTerminate(_ notification: Notification) {
        requestRoutingTail?.cancel()
        appInstallMonitor.stopMonitoring()
        workspaceObserver.stopObserving()
        periodicScanner.stop()
        clipboardMonitor?.stop()
        iCloudSyncManager?.stopSync()
    }

    // MARK: - Unified Ingress Coordinator

    /// Public entry point for AppIntents and other in-process callers
    /// that need to route an IncomingLinkRequest through the unified pipeline.
    func routeIncomingRequest(_ request: IncomingLinkRequest) {
        enqueueOrHandle(request)
    }

    /// Single entry point for all ingress paths. Queues requests during cold
    /// launch, then routes them once subsystems are ready.
    private func enqueueOrHandle(_ request: IncomingLinkRequest) {
        guard authenticationSessionIsActive(for: request) else { return }
        guard !recentlyOpenedLinks.takeReturn(request) else {
            // Yojam became the active app when the tab opened its yojam:// link. A
            // "returned" link comes from the native messaging host, in the background.
            if request.metadata["automatic"] != "returned", NSApp.isActive, pickerPanel == nil {
                workspaceObserver?.previousApp?.activate()
            }
            return
        }
        prepareForExternalRoutingRequest()

        guard isFinishedLaunching else {
            pendingRequests.append(request)
            return
        }
        schedulePreparedRequest(request)
    }

    /// Adds a request to one serial preparation chain. A slow short-link lookup
    /// cannot let a later cold-launch or live request overtake it.
    private func schedulePreparedRequest(_ request: IncomingLinkRequest) {
        let predecessor = requestRoutingTail
        let authenticationSessionID = authenticationSessionID(for: request)
        requestRoutingGeneration += 1
        let generation = requestRoutingGeneration
        let task = Task { @MainActor [weak self] in
            await predecessor?.value
            guard let self else { return }
            defer {
                if let authenticationSessionID,
                   self.authenticationPreparationTasks[authenticationSessionID]?.generation
                    == generation {
                    self.authenticationPreparationTasks.removeValue(
                        forKey: authenticationSessionID)
                }
                if self.requestRoutingGeneration == generation {
                    self.requestRoutingTail = nil
                }
            }
            guard !Task.isCancelled else { return }
            await self.routePreparedRequest(request)
        }
        requestRoutingTail = task
        if let authenticationSessionID {
            authenticationPreparationTasks[authenticationSessionID] = (generation, task)
        }
    }

    /// Routes a request after cold-launch preparation has completed.
    /// Both live and queued requests use the same short-link pre-stage.
    private func routePreparedRequest(_ request: IncomingLinkRequest) async {
        // Authentication cancellation can occur while this request waits for
        // an earlier short-link lookup. Do not make a later network request.
        guard authenticationSessionIsActive(for: request) else { return }
        let shiftHeld = (request.modifierFlags & (1 << 17)) != 0
        // Opt-in shortlink resolution: async pre-stage before routing.
        if !shiftHeld,
           settingsStore.shortlinkResolutionEnabled,
           ShortlinkResolver.isConfiguredShortlinkURL(
            request.url,
            allowlist: settingsStore.shortlinkResolutionHosts,
            mode: settingsStore.shortlinkResolutionMode) {
            let resolved = await ShortlinkResolver.shared.resolve(
                request.url,
                allowlist: settingsStore.shortlinkResolutionHosts,
                mode: settingsStore.shortlinkResolutionMode)
            guard !Task.isCancelled else { return }
            let resolvedRequest = IncomingLinkRequest(
                url: resolved,
                sourceAppBundleId: request.sourceAppBundleId,
                origin: request.origin,
                modifierFlags: request.modifierFlags,
                receivedAt: request.receivedAt,
                metadata: request.metadata,
                forcedBrowserBundleId: request.forcedBrowserBundleId,
                forcePicker: request.forcePicker,
                forcePrivateWindow: request.forcePrivateWindow
            )
            handleIncomingRequest(resolvedRequest)
            return
        }
        handleIncomingRequest(request)
    }

    private func drainPendingLaunchRequests() {
        let requests = pendingRequests
        pendingRequests.removeAll()
        isFinishedLaunching = true
        for request in requests {
            schedulePreparedRequest(request)
        }
    }

    /// Process an incoming link request through the routing pipeline.
    /// Calls `RoutingService.decide()` from YojamCore and executes the result.
    private func handleIncomingRequest(_ request: IncomingLinkRequest) {
        guard authenticationSessionIsActive(for: request) else { return }
        let config = routingConfigurationBuilder.build()
        let decision = RoutingService.decide(request: request, configuration: config)
        let elapsed = Int(Date().timeIntervalSince(request.receivedAt) * 1000)
        YojamLogger.shared.log("Routed a link \(elapsed) ms after it arrived")
        executeRouteDecision(decision, request: request)
    }

    /// External routing should never leave SwiftUI's auto-created settings
    /// window visible behind the picker. Explicit user-opened preferences are
    /// tracked separately and left alone.
    private func prepareForExternalRoutingRequest() {
        pendingFirstLaunchPreferencesWorkItem?.cancel()
        pendingFirstLaunchPreferencesWorkItem = nil
        closeAutoOpenedPreferencesWindow(retryCount: 4)
    }

    /// Execute a RouteDecision from RoutingService via app-only executors.
    private func executeRouteDecision(_ decision: RouteDecision, request: IncomingLinkRequest) {
        // Hoist deduplication to top so ALL decision paths are deduped,
        // including .openSystemMailHandler (prevents mailto loop when
        // Yojam is the default mail handler and routing is disabled).
        let deduplicationURL: URL
        switch decision {
        case .openDirect(_, let url, _, _, _): deduplicationURL = url
        case .showPicker(_, _, let url, _, _, _, _): deduplicationURL = url
        case .openSystemDefault(let url): deduplicationURL = url
        case .openSystemMailHandler(let url): deduplicationURL = url
        case .openSystemPhoneHandler(let url): deduplicationURL = url
        }
        let urlKey = Self.routingDeduplicationKey(
            url: deduplicationURL,
            request: request)
        let now = Date()
        if let lastRouted = recentlyRoutedURLs[urlKey],
           now.timeIntervalSince(lastRouted) < deduplicationWindow { return }
        recentlyRoutedURLs[urlKey] = now

        let requestAuthenticationSessionID = authenticationSessionID(for: request)
        var keepAuthenticationSessionForPicker = false
        defer {
            if !keepAuthenticationSessionForPicker,
               let requestAuthenticationSessionID {
                finishAuthenticationSessionRouting(id: requestAuthenticationSessionID)
            }
        }

        // P14: Schedule periodic cleanup instead of filtering on every route
        if dedupCleanupTimer == nil {
            dedupCleanupTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let now = Date()
                    self.recentlyRoutedURLs = self.recentlyRoutedURLs.filter { now.timeIntervalSince($0.value) < 5 }
                    if self.recentlyRoutedURLs.isEmpty {
                        self.dedupCleanupTimer?.invalidate()
                        self.dedupCleanupTimer = nil
                    }
                }
            }
        }

        // Structured decision log
        DecisionTrace.shared.log(inputURL: request.url, decision: decision, request: request)

        if let url = Self.historyURL(for: decision, routingEnabled: settingsStore.isEnabled) {
            recentURLsManager.add(
                url,
                retention: settingsStore.recentURLRetention,
                origin: request.origin)
        }

        switch decision {
        case .openDirect(let entry, let finalURL, let privateWindow, _, let matchedRule):

            if let domain = finalURL.host?.lowercased() {
                routingSuggestionEngine.recordChoice(domain: domain, entryId: entry.id.uuidString)
            }

            let container = matchedRule?.firefoxContainer
                ?? request.metadata["container"]
            let targetDisplayUUID = matchedRule?.targetDisplayUUID
                ?? matchedRule?.targetDisplayIndex.flatMap { indexToUUID($0) }

            // Container routing: open via a bridge URL that the Yojam
            // WebExtension intercepts in webNavigation.onBeforeNavigate
            // and re-opens in the requested contextual identity. If the
            // extension is absent the bridge URL fails to resolve (invalid TLD),
            // so there is no silent misroute.
            let effectiveURL = Self.containerRoutedURL(
                target: finalURL,
                container: container,
                browserBundleId: entry.bundleIdentifier)

            guard let resolvedAppURL = appURL(for: entry.bundleIdentifier) else {
                YojamLogger.shared.log("Cannot open \(entry.displayName): application not found at \(entry.bundleIdentifier)")
                return
            }

            // Rule-level overrides: a matching custom rule can pin the
            // profile, private-window state, or launch args regardless of
            // how the BrowserEntry is configured on the Browsers tab. nil
            // fields fall back to the entry's defaults.
            let exactFinickyAction = matchedRule?.metadata?["finickyExactBrowserAction"] == "true"
            let effectiveProfile = exactFinickyAction
                ? matchedRule?.ruleProfileId
                : (matchedRule?.ruleProfileId ?? entry.profileId)
            let effectivePrivate = Self.effectivePrivateWindow(
                exactFinickyAction: exactFinickyAction,
                rulePrivateWindow: matchedRule?.ruleOpenInPrivateWindow,
                routedPrivateWindow: privateWindow,
                forcePrivateWindow: request.forcePrivateWindow)
            let effectiveArgs = exactFinickyAction
                ? matchedRule?.ruleCustomLaunchArgs
                : (matchedRule?.ruleCustomLaunchArgs ?? entry.customLaunchArgs)
            let effectiveNewInstance = exactFinickyAction
                ? (matchedRule?.ruleOpenAsNewInstance ?? false)
                : (matchedRule?.ruleOpenAsNewInstance ?? entry.openAsNewInstance)
            let appendURLToCustomArguments = matchedRule?.metadata?["finickySuppressAutomaticURL"] != "true"

            openURL(effectiveURL, withAppAt: resolvedAppURL,
                    profile: effectiveProfile,
                    bundleId: entry.bundleIdentifier,
                    privateWindow: effectivePrivate,
                    userDataDirectory: exactFinickyAction ? nil : entry.userDataDirectory,
                    customLaunchArgs: effectiveArgs,
                    appendURLToCustomArguments: appendURLToCustomArguments,
                    usesFinickyArgumentSemantics: exactFinickyAction,
                    openAsNewInstance: effectiveNewInstance)

            moveWindow(of: entry, toDisplay: targetDisplayUUID)

        case .showPicker(
            let entries,
            let preselectedIndex,
            let finalURL,
            let isEmail,
            let reason,
            let matchedRule,
            let bypassTransformations
        ):
            let isPhone = finalURL.scheme?.lowercased() == "tel"

            // Compute smart routing reason when none was provided
            var effectiveReason = reason
            if effectiveReason == nil,
               settingsStore.defaultSelectionBehavior == .smart,
               let domain = finalURL.host?.lowercased(),
               routingSuggestionEngine.suggestion(for: domain) != nil {
                effectiveReason = "Suggested based on your history for \(finalURL.host ?? domain)"
            }

            guard !entries.isEmpty else {
                if isEmail || isPhone { NSWorkspace.shared.open(finalURL) }
                else { openInDefaultBrowser(finalURL) }
                return
            }
            keepAuthenticationSessionForPicker = true
            let pickerRequest = PickerRequest(
                link: request,
                url: finalURL,
                entries: entries,
                preselectedIndex: min(max(preselectedIndex, 0), entries.count - 1),
                isEmail: isEmail,
                matchReason: effectiveReason,
                matchedRule: matchedRule,
                bypassTransformations: bypassTransformations,
                authenticationSessionID: requestAuthenticationSessionID,
                deduplicationKey: urlKey)
            if let next = pickerQueue.add(pickerRequest) { showPicker(next) }

        case .openSystemDefault(let url):
            openInDefaultBrowser(url)

        case .openSystemMailHandler(let url):
            NSWorkspace.shared.open(url)

        case .openSystemPhoneHandler(let url):
            openWithSystemPhoneHandler(url)
        }
    }

    private func showPicker(_ request: PickerRequest) {
        pickerAuthenticationSessionID = request.authenticationSessionID
        // After Esc or a copy, the user goes on in the app that was active before.
        var returnsFocus = true
        let panel = PickerPanel(
            request: request,
            queue: pickerQueue,
            settingsStore: settingsStore,
            onSelect: { [weak self] entry in
                returnsFocus = false
                guard let self else { return }
                if let sessionID = request.authenticationSessionID,
                   self.pickerAuthenticationSessionID == sessionID {
                    self.pickerAuthenticationSessionID = nil
                    self.finishAuthenticationSessionRouting(id: sessionID)
                }
                self.handlePickerSelection(entry: entry, request: request)
            },
            onCopy: { [weak self] in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(request.url.absoluteString, forType: .string)
                self?.clipboardMonitor?.updateExpectedChangeCount()
            },
            onLeave: { [weak self] in
                returnsFocus = false
                for waiting in self?.pickerQueue.removeWaiting() ?? [] {
                    guard let sessionID = waiting.authenticationSessionID else { continue }
                    self?.cancelAuthenticationSessionFromPicker(id: sessionID)
                }
            },
            onDismiss: { [weak self] in self?.pickerDidClose(returnsFocus: returnsFocus) })
        pickerPanel = panel
        panel.showAtCursor()
    }

    private func pickerDidClose(returnsFocus: Bool) {
        let cancelledSessionID = pickerAuthenticationSessionID
        pickerPanel = nil
        pickerAuthenticationSessionID = nil
        if let cancelledSessionID {
            cancelAuthenticationSessionFromPicker(id: cancelledSessionID)
        }
        if let next = pickerQueue.advance() {
            showPicker(next)
            return
        }
        let prefsOpen = NSApp.windows.contains { window in
            window.identifier == AppDelegate.settingsWindowIdentifier
                && window.isVisible
        }
        guard !prefsOpen else { return }
        if NSApp.activationPolicy() == .regular { NSApp.setActivationPolicy(.accessory) }
        if returnsFocus, NSApp.isActive { workspaceObserver?.previousApp?.activate() }
    }

    private func beginAuthenticationSession(id: UUID, request: IncomingLinkRequest) {
        activeAuthenticationSessionIDs.insert(id)
        enqueueOrHandle(request)
    }

    private func cancelAuthenticationSession(id: UUID) {
        activeAuthenticationSessionIDs.remove(id)
        pendingRequests.removeAll { authenticationSessionID(for: $0) == id }
        authenticationPreparationTasks.removeValue(forKey: id)?.task.cancel()
        pickerQueue.cancel(authenticationSessionID: id)

        if pickerAuthenticationSessionID == id {
            pickerAuthenticationSessionID = nil
            pickerPanel?.close()
        }
    }

    private func cancelAuthenticationSessionFromPicker(id: UUID) {
        authenticationSessionHandler?.cancelSourceRequest(id: id)
        cancelAuthenticationSession(id: id)
    }

    private func finishAuthenticationSessionRouting(id: UUID) {
        activeAuthenticationSessionIDs.remove(id)
        authenticationSessionHandler?.discardSourceRequest(id: id)
    }

    private func authenticationSessionIsActive(for request: IncomingLinkRequest) -> Bool {
        guard request.origin == .authenticationSession else { return true }
        guard let id = authenticationSessionID(for: request) else { return false }
        return activeAuthenticationSessionIDs.contains(id)
    }

    static func routingDeduplicationKey(
        url: URL,
        request: IncomingLinkRequest
    ) -> String {
        // The same link with other options is another request.
        let options = [
            request.forcedBrowserBundleId.map { "browser:\($0)" },
            request.metadata["container"].map { "container:\($0)" },
            request.forcePrivateWindow ? "private" : nil,
            request.forcePicker ? "picker" : nil,
            request.origin == .authenticationSession
                ? request.metadata[AuthenticationSessionHandler.requestIDMetadataKey]
                    .map { "authentication-session:\($0)" }
                : nil,
        ]
        return ([url.absoluteString] + options.compactMap { $0 }).joined(separator: "\u{0}")
    }

    private func authenticationSessionID(for request: IncomingLinkRequest) -> UUID? {
        guard request.origin == .authenticationSession,
              let rawID = request.metadata[AuthenticationSessionHandler.requestIDMetadataKey]
        else { return nil }
        return UUID(uuidString: rawID)
    }

    // MARK: - URL Handling (Apple Events)

    @objc private func handleGetURL(
        event: NSAppleEventDescriptor,
        reply: NSAppleEventDescriptor
    ) {
        // A GURL Apple event does not reliably preserve the originating
        // click's modifiers. Sample the current global state immediately;
        // callers should keep Shift held until Yojam receives the request.
        let modifiers = NSEvent.modifierFlags
        let sourceAppBundleId = SourceAppResolver.resolveSourceApp(from: event)
        for link in Self.links(in: event) {
            handleLink(link, sourceAppBundleId: sourceAppBundleId, modifiers: modifiers)
        }
    }

    /// macOS sends one event for each link, but another sender can put several
    /// into one event as a list.
    nonisolated static func links(in event: NSAppleEventDescriptor) -> [URL] {
        guard let object = event.paramDescriptor(forKeyword: keyDirectObject) else { return [] }
        let items = object.descriptorType == typeAEList
            ? (0..<object.numberOfItems).map { object.atIndex($0 + 1) }
            : [object]
        return items.compactMap { $0?.stringValue }.compactMap { URL(string: $0) }
    }

    private func handleLink(
        _ url: URL, sourceAppBundleId: String?, modifiers: NSEvent.ModifierFlags
    ) {
        // Handle yojam:// scheme before anything else
        if url.scheme?.lowercased() == "yojam" {
            guard let command = YojamCommand.parse(url) else {
                YojamLogger.shared.log(
                    "Rejected malformed yojam:// URL: \(YojamLogger.sanitize(url))")
                return
            }
            switch command {
            case .route(let request):
                enqueueOrHandle(request)
            case .openSettings:
                showPreferences()
            }
            return
        }

        enqueueOrHandle(IncomingLinkRequest(
            url: url,
            sourceAppBundleId: sourceAppBundleId,
            origin: .defaultHandler,
            modifierFlags: modifiers.rawValue))
    }

    /// Handles file open events from Finder (e.g. double-clicking an .html
    /// file when Yojam is the default handler for that type), AirDropped
    /// .webloc files, and other internet-location files.
    func application(_ application: NSApplication, open urls: [URL]) {
        let modifiers = NSEvent.modifierFlags

        let sourceAppBundleId: String? = NSAppleEventManager.shared()
            .currentAppleEvent
            .flatMap { SourceAppResolver.resolveSourceApp(from: $0) }

        for incoming in urls {
            // Normalize through IncomingLinkExtractor for .webloc/.url support
            guard let normalized = IncomingLinkExtractor.normalize(incoming) else {
                YojamLogger.shared.log("Refused inbound file: \(incoming.path)")
                continue
            }

            // Determine origin. Internet-location files (.webloc/.inetloc/.url)
            // could come from AirDrop or from Finder double-click. We tag as
            // .airdrop only when the source app is the AirDrop/Sharing agent;
            // otherwise it's a normal file open.
            let origin: IngressOrigin
            let isInternetLocationFile: Bool
            if incoming.isFileURL {
                let ext = incoming.pathExtension.lowercased()
                isInternetLocationFile = ["webloc", "inetloc", "url"].contains(ext)
                // Only mark as airdrop when source is the sharing daemon.
                // A nil source with an internet-location file is more likely
                // a normal Finder open, not AirDrop.
                let isFromAirDrop = sourceAppBundleId == "com.apple.sharingd"
                origin = isFromAirDrop ? .airdrop : .fileOpen
            } else {
                isInternetLocationFile = false
                origin = .fileOpen
            }

            let effectiveSource: String?
            if origin == .airdrop {
                effectiveSource = SourceAppSentinel.airdrop
            } else if isInternetLocationFile {
                // Internet-location file opened from Finder — preserve
                // the actual source app if we have one.
                effectiveSource = sourceAppBundleId
            } else {
                effectiveSource = sourceAppBundleId
            }

            let request = IncomingLinkRequest(
                url: normalized,
                sourceAppBundleId: effectiveSource,
                origin: origin,
                modifierFlags: modifiers.rawValue
            )
            enqueueOrHandle(request)
        }
    }

    // MARK: - Handoff

    func application(_ application: NSApplication,
                     willContinueUserActivityWithType userActivityType: String) -> Bool {
        return userActivityType == NSUserActivityTypeBrowsingWeb
    }

    func application(_ application: NSApplication,
                     continue userActivity: NSUserActivity,
                     restorationHandler: @escaping ([any NSUserActivityRestoring]) -> Void) -> Bool {
        guard userActivity.activityType == NSUserActivityTypeBrowsingWeb,
              let url = userActivity.webpageURL else { return false }
        let modifiers = NSEvent.modifierFlags
        let request = IncomingLinkRequest(
            url: url,
            sourceAppBundleId: SourceAppSentinel.handoff,
            origin: .handoff,
            modifierFlags: modifiers.rawValue
        )
        enqueueOrHandle(request)
        return true
    }

    func application(_ application: NSApplication,
                     didFailToContinueUserActivityWithType userActivityType: String,
                     error: any Error) {
        YojamLogger.shared.log("Handoff continuation failed for \(userActivityType): \(error)")
    }

    // MARK: - Services Menu

    @objc func openURLViaService(_ pasteboard: NSPasteboard,
                                 userData: String?,
                                 error: AutoreleasingUnsafeMutablePointer<NSString>) {
        let urls = ServiceRequestURLExtractor.urls(from: pasteboard)
        let modifiers = NSEvent.modifierFlags
        guard let text = ServiceRequestURLExtractor.bareText(from: pasteboard),
              let browser = Self.browserInFront() else {
            openServiceURLs(urls, modifiers: modifiers)
            return
        }
        // The browser waits for this method to return before it can answer.
        Task {
            let link = await SelectedLinkReader.link(
                in: browser.processIdentifier, selectedText: text)
            openServiceURLs(link.map { [$0] } ?? urls, modifiers: modifiers, browser: browser)
        }
    }

    private func openServiceURLs(
        _ urls: [URL], modifiers: NSEvent.ModifierFlags, browser: NSRunningApplication? = nil
    ) {
        let urls = urls.compactMap(URLSanitizer.sanitize)
        guard !urls.isEmpty else {
            ServiceRequestAlert.show(browser: browser)
            return
        }
        for url in urls {
            let request = IncomingLinkRequest(
                url: url,
                sourceAppBundleId: SourceAppSentinel.servicesMenu,
                origin: .servicesMenu,
                modifierFlags: modifiers.rawValue
            )
            enqueueOrHandle(request)
        }
    }

    /// The browser that sent a service request, if a browser did. macOS makes
    /// Yojam the active app first, so this looks for the first window of
    /// another app.
    private static func browserInFront() -> NSRunningApplication? {
        let windows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        let owner = windows.lazy
            .filter { $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }
            .first { $0 != ProcessInfo.processInfo.processIdentifier }
        guard let owner, let app = NSRunningApplication(processIdentifier: owner),
              let path = app.bundleURL?.standardizedFileURL.path else { return nil }
        let browsers = NSWorkspace.shared.urlsForApplications(
            toOpen: URL(string: "https://example.com")!)
        return browsers.contains { $0.standardizedFileURL.path == path } ? app : nil
    }

    // MARK: - Legacy Routing (thin wrapper around unified pipeline)

    /// Legacy entry point. Constructs an `IncomingLinkRequest` and routes
    /// through the unified `RoutingService.decide` pipeline.
    func routeURL(
        _ url: URL, sourceAppBundleId: String? = nil,
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags,
        forcePicker: Bool = false,
        forcePrivateWindow: Bool = false,
        forcedBrowserBundleId: String? = nil
    ) {
        let request = IncomingLinkRequest(
            url: url,
            sourceAppBundleId: sourceAppBundleId,
            origin: .defaultHandler,
            modifierFlags: modifiers.rawValue,
            forcedBrowserBundleId: forcedBrowserBundleId,
            forcePicker: forcePicker,
            forcePrivateWindow: forcePrivateWindow
        )
        enqueueOrHandle(request)
    }

    private func handlePickerSelection(entry: BrowserEntry, request: PickerRequest) {
        let matchedRule = request.matchedRule
        let isPhone = request.url.scheme?.lowercased() == "tel"
        let finalURL = Self.pickerSelectionURL(
            target: request.url,
            browser: entry,
            isEmail: request.isEmail,
            bypassTransformations: request.bypassTransformations,
            globalUTMStrippingEnabled: settingsStore.globalUTMStrippingEnabled,
            applyBrowserRewrites: { [urlRewriter = self.urlRewriter] target, browser in
                urlRewriter.applyBrowserRewrites(to: target, browser: browser)
            },
            stripUTM: { [utmStripper = self.utmStripper] target in
                utmStripper.strip(target)
            })

        guard let appURL = appURL(for: entry.bundleIdentifier) else {
            YojamLogger.shared.log("Cannot open \(entry.displayName): application not found at \(entry.bundleIdentifier)")
            return
        }

        if isPhone {
            browserManager.recordLastUsedPhone(entry)
        } else {
            browserManager.recordLastUsed(entry, isEmail: request.isEmail)
        }

        if let domain = finalURL.host?.lowercased() {
            routingSuggestionEngine.recordChoice(
                domain: domain, entryId: entry.id.uuidString)
        }

        // Apply rule-attached overrides only when the user keeps the browser
        // entry that the matched rule targeted.
        let ruleTargetsThisEntry = rule(matchedRule, targets: entry)
        let container = (ruleTargetsThisEntry ? matchedRule?.firefoxContainer : nil)
            ?? request.link.metadata["container"]
        let targetDisplayUUID = ruleTargetsThisEntry
            ? (matchedRule?.targetDisplayUUID
               ?? matchedRule?.targetDisplayIndex.flatMap { indexToUUID($0) })
            : nil

        let effectiveURL = Self.containerRoutedURL(
            target: finalURL,
            container: container,
            browserBundleId: entry.bundleIdentifier)

        let exactFinickyAction = ruleTargetsThisEntry
            && matchedRule?.metadata?["finickyExactBrowserAction"] == "true"
        let effectiveProfile = exactFinickyAction
            ? matchedRule?.ruleProfileId
            : (ruleTargetsThisEntry
                ? (matchedRule?.ruleProfileId ?? entry.profileId)
                : entry.profileId)
        let effectivePrivate = Self.effectivePrivateWindow(
            exactFinickyAction: exactFinickyAction,
            rulePrivateWindow: ruleTargetsThisEntry ? matchedRule?.ruleOpenInPrivateWindow : nil,
            routedPrivateWindow: request.link.forcePrivateWindow || entry.openInPrivateWindow,
            forcePrivateWindow: request.link.forcePrivateWindow)
        let effectiveArgs = exactFinickyAction
            ? matchedRule?.ruleCustomLaunchArgs
            : (ruleTargetsThisEntry
                ? (matchedRule?.ruleCustomLaunchArgs ?? entry.customLaunchArgs)
                : entry.customLaunchArgs)
        let effectiveNewInstance = exactFinickyAction
            ? (matchedRule?.ruleOpenAsNewInstance ?? false)
            : (ruleTargetsThisEntry
                ? (matchedRule?.ruleOpenAsNewInstance ?? entry.openAsNewInstance)
                : entry.openAsNewInstance)
        let appendURLToCustomArguments = !ruleTargetsThisEntry
            || matchedRule?.metadata?["finickySuppressAutomaticURL"] != "true"

        openURL(
            effectiveURL, withAppAt: appURL,
            profile: effectiveProfile,
            bundleId: entry.bundleIdentifier,
            privateWindow: effectivePrivate,
            userDataDirectory: exactFinickyAction ? nil : entry.userDataDirectory,
            customLaunchArgs: effectiveArgs,
            appendURLToCustomArguments: appendURLToCustomArguments,
            usesFinickyArgumentSemantics: exactFinickyAction,
            openAsNewInstance: effectiveNewInstance)

        moveWindow(of: entry, toDisplay: targetDisplayUUID)
    }

    /// Moves the browser's window to the display that a rule names, if macOS
    /// lets Yojam do so.
    private func moveWindow(of entry: BrowserEntry, toDisplay uuid: String?) {
        guard let uuid, !uuid.isEmpty else { return }
        Task {
            if await !DisplayManager.moveFrontWindow(
                ofBundleId: entry.bundleIdentifier, toDisplayUUID: uuid) {
                YojamLogger.shared.log(
                    "Could not move \(entry.displayName) to display \(uuid). "
                    + "Accessibility access: \(DisplayManager.isAXTrusted)")
            }
        }
    }

    nonisolated static func pickerSelectionURL(
        target: URL,
        browser: BrowserEntry,
        isEmail: Bool,
        bypassTransformations: Bool,
        globalUTMStrippingEnabled: Bool,
        applyBrowserRewrites: (URL, BrowserEntry) -> URL,
        stripUTM: (URL) -> URL
    ) -> URL {
        let isPhone = target.scheme?.lowercased() == "tel"
        guard !bypassTransformations, !isEmail, !isPhone else { return target }

        let rewritten = applyBrowserRewrites(target, browser)
        if browser.stripUTMParams || globalUTMStrippingEnabled {
            return stripUTM(rewritten)
        }
        return rewritten
    }

    /// The URL the target app actually receives. See `DeepLinkTranslator`.
    nonisolated static func launchURL(for url: URL, targetBundleId: String?) -> URL {
        guard let targetBundleId else { return url }
        return DeepLinkTranslator.translate(url, targetBundleId: targetBundleId)
    }

    nonisolated static func effectivePrivateWindow(
        exactFinickyAction: Bool,
        rulePrivateWindow: Bool?,
        routedPrivateWindow: Bool,
        forcePrivateWindow: Bool
    ) -> Bool {
        if exactFinickyAction {
            return forcePrivateWindow || (rulePrivateWindow ?? false)
        }
        return rulePrivateWindow ?? routedPrivateWindow
    }

    private func rule(_ rule: Rule?, targets entry: BrowserEntry) -> Bool {
        guard let rule else { return false }
        if let targetId = rule.targetBrowserEntryId {
            return targetId == entry.id
        }
        return rule.targetBundleId == entry.bundleIdentifier
    }

    /// Resolve a `targetDisplayIndex` (1-based) fallback to a persistent display UUID.
    private func indexToUUID(_ index: Int) -> String? {
        let displays = DisplayManager.availableDisplays()
        let zeroBased = index - 1
        guard displays.indices.contains(zeroBased) else { return nil }
        return displays[zeroBased].id
    }

    /// Whether the browser exposes containers through the WebExtension
    /// contextualIdentities API used by Yojam's bridge.
    nonisolated static func supportsContainerRouting(browserBundleId: String) -> Bool {
        switch browserBundleId {
        case "org.mozilla.firefox",
             "org.mozilla.firefoxdeveloperedition",
             "org.mozilla.nightly",
             "com.kagi.kagimacOS",
             "com.kagi.kagimacOS.RC":
            return true
        default:
            return false
        }
    }

    /// Return a bridge URL for a named container when the target browser
    /// supports it, otherwise leave the target URL unchanged.
    nonisolated static func containerRoutedURL(
        target: URL,
        container: String?,
        browserBundleId: String
    ) -> URL {
        guard let container, !container.isEmpty,
              supportsContainerRouting(browserBundleId: browserBundleId),
              let bridge = firefoxContainerBridgeURL(container: container, target: target)
        else {
            return target
        }
        return bridge
    }

    /// Build the bridge URL used to route a link into a Firefox or Orion
    /// contextual identity. The historic name is retained for compatibility.
    /// See Extensions/shared/background.js.
    nonisolated static func firefoxContainerBridgeURL(container: String, target: URL) -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "yojam-container.invalid"
        components.path = "/open"
        components.queryItems = [
            URLQueryItem(name: "c", value: container),
            URLQueryItem(name: "u", value: target.absoluteString),
        ]
        // The extension's URLSearchParams reads a literal "+" as a space.
        components.percentEncodedQuery = components.percentEncodedQuery?
            .replacingOccurrences(of: "+", with: "%2B")
        return components.url
    }

    func openURL(
        _ url: URL, withAppAt appURL: URL,
        profile: String? = nil, bundleId: String? = nil,
        privateWindow: Bool = false,
        userDataDirectory: String? = nil,
        customLaunchArgs: String? = nil,
        appendURLToCustomArguments: Bool = true,
        usesFinickyArgumentSemantics: Bool = false,
        openAsNewInstance: Bool = false
    ) {
        // Some apps ignore a plain web link and only navigate for their own
        // scheme. Translate at the last moment so Link History and the
        // decision trace keep the web URL.
        let url = Self.launchURL(
            for: url,
            targetBundleId: bundleId ?? Bundle(url: appURL)?.bundleIdentifier)

        // Runs at delivery, because a link can wait until the browser has started.
        func recorded(_ payload: LaunchPayload) -> LaunchPayload {
            recentlyOpenedLinks.add(url, in: payload, appURL: appURL)
            return payload
        }

        // AppleScript-based private window for Safari/Orion
        // Run off-main to avoid beachballing UI (the script has a 0.3s delay).
        // Falls back to normal open if AppleScript fails (permissions, locale).
        if privateWindow, let bundleId,
           ProfileLaunchHelper.appleScriptPrivateWindowApps.contains(bundleId),
           let appName = ProfileLaunchHelper.appName(forBundleId: bundleId) {
            Task.detached {
                let success = ProfileLaunchHelper.openPrivateWindowViaAppleScript(
                    url: url, appName: appName)
                if !success {
                    await self.appLauncher.launch(.link(url), appURL: appURL)
                }
            }
            return
        }

        if let template = customLaunchArgs, !template.isEmpty {
            let args = Self.customLaunchArguments(
                template: template,
                url: url,
                profile: profile,
                bundleId: bundleId,
                privateWindow: privateWindow,
                userDataDirectory: userDataDirectory,
                appendURLIfMissing: appendURLToCustomArguments,
                usesFinickyArgumentSemantics: usesFinickyArgumentSemantics)
            appLauncher.launch(
                recorded(.arguments(args)), appURL: appURL, asNewInstance: openAsNewInstance)
            return
        }

        appLauncher.launch(
            recorded(Self.launchPayload(
                for: url,
                profile: profile,
                bundleId: bundleId,
                privateWindow: privateWindow,
                userDataDirectory: userDataDirectory)),
            appURL: appURL,
            asNewInstance: openAsNewInstance)
    }

    /// Combines the profile and private window arguments with the link.
    private static func launchPayload(
        for url: URL,
        profile: String?,
        bundleId: String?,
        privateWindow: Bool,
        userDataDirectory: String?
    ) -> LaunchPayload {
        var arguments: [String] = []
        if let bundleId {
            if let profile, !ProfileLaunchHelper.isOnlyProfile(
                profile, browserBundleId: bundleId, userDataDirectory: userDataDirectory) {
                arguments.append(contentsOf: ProfileLaunchHelper.launchArguments(
                    forProfile: profile,
                    browserBundleId: bundleId,
                    userDataDirectory: userDataDirectory))
            } else {
                arguments.append(contentsOf: ProfileLaunchHelper.dataDirectoryArguments(
                    userDataDirectory: userDataDirectory,
                    browserBundleId: bundleId))
            }
        }
        if privateWindow, let bundleId {
            arguments.append(contentsOf: ProfileLaunchHelper.privateWindowArguments(
                browserBundleId: bundleId))
        }

        return arguments.isEmpty ? .link(url) : .arguments(arguments + [url.absoluteString])
    }

    static func customLaunchArguments(
        template: String,
        url: URL,
        profile: String?,
        bundleId: String?,
        privateWindow: Bool,
        userDataDirectory: String? = nil,
        appendURLIfMissing: Bool = true,
        usesFinickyArgumentSemantics: Bool = false
    ) -> [String] {
        var args = shellSplitArguments(template)
            .map {
                expandLaunchArgument(
                    $0,
                    url: url,
                    expandHomeReferences: !usesFinickyArgumentSemantics)
            }
        let templateHasUserDataDirectory = args.contains {
            $0.hasPrefix("--user-data-dir")
        }

        var profileArguments: [String] = []
        if let bundleId {
            if let profile {
                profileArguments.append(contentsOf: ProfileLaunchHelper.launchArguments(
                    forProfile: profile,
                    browserBundleId: bundleId,
                    userDataDirectory: templateHasUserDataDirectory ? nil : userDataDirectory))
            } else if !templateHasUserDataDirectory {
                profileArguments.append(contentsOf: ProfileLaunchHelper.dataDirectoryArguments(
                    userDataDirectory: userDataDirectory,
                    browserBundleId: bundleId))
            }
        }
        if usesFinickyArgumentSemantics {
            args.insert(contentsOf: profileArguments, at: 0)
        } else {
            args.append(contentsOf: profileArguments)
        }
        if privateWindow, let bundleId {
            args.append(contentsOf: ProfileLaunchHelper.privateWindowArguments(
                browserBundleId: bundleId))
        }
        if appendURLIfMissing, !template.contains("$URL") {
            args.append(url.absoluteString)
        }
        return args
    }

    /// Split a string of command-line arguments respecting single and double quotes.
    private static func shellSplitArguments(_ template: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        var inQuote: Character? = nil
        var tokenStarted = false
        for ch in template {
            if let q = inQuote {
                if ch == q { inQuote = nil } else { current.append(ch) }
            } else if ch == "\"" || ch == "'" {
                inQuote = ch
                tokenStarted = true
            } else if ch == " " {
                if tokenStarted || !current.isEmpty {
                    tokens.append(current)
                    current = ""
                    tokenStarted = false
                }
            } else {
                current.append(ch)
                tokenStarted = true
            }
        }
        if tokenStarted || !current.isEmpty { tokens.append(current) }
        return tokens
    }

    private static func expandLaunchArgument(
        _ argument: String,
        url: URL,
        expandHomeReferences: Bool
    ) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var expanded = argument.replacingOccurrences(
            of: "$URL",
            with: url.absoluteString)
        guard expandHomeReferences else { return expanded }
        expanded = expanded.replacingOccurrences(of: "$HOME", with: home)
        if expanded == "~" {
            expanded = home
        } else if expanded.hasPrefix("~/") {
            expanded = home + String(expanded.dropFirst())
        }
        return expanded
    }

    private func openInDefaultBrowser(_ url: URL) {
        guard let first = browserManager.browsers.first(where: { entry in
            entry.enabled && appURL(for: entry.bundleIdentifier) != nil
        }), let appURL = appURL(for: first.bundleIdentifier) else {
            YojamLogger.shared.log("No enabled browser available. Cannot open URL.")
            return
        }
        let processedURL = Self.defaultBrowserURL(
            target: url,
            browser: first,
            routingEnabled: settingsStore.isEnabled,
            globalUTMStrippingEnabled: settingsStore.globalUTMStrippingEnabled,
            applyBrowserRewrites: { [urlRewriter = self.urlRewriter] target, browser in
                urlRewriter.applyBrowserRewrites(to: target, browser: browser)
            },
            stripUTM: { [utmStripper = self.utmStripper] target in
                utmStripper.strip(target)
            })
        openURL(
            processedURL, withAppAt: appURL,
            profile: first.profileId,
            bundleId: first.bundleIdentifier,
            privateWindow: first.openInPrivateWindow,
            userDataDirectory: first.userDataDirectory,
            customLaunchArgs: first.customLaunchArgs,
            openAsNewInstance: first.openAsNewInstance)
    }

    /// The link to keep in Link History. A disabled Yojam keeps none.
    nonisolated static func historyURL(
        for decision: RouteDecision, routingEnabled: Bool
    ) -> URL? {
        guard routingEnabled else { return nil }
        switch decision {
        case .openDirect(_, let url, _, _, _): return url
        case .showPicker(_, _, let url, _, _, _, _): return url
        case .openSystemDefault(let url): return url
        case .openSystemMailHandler, .openSystemPhoneHandler: return nil
        }
    }

    /// The URL for the fallback browser. A disabled Yojam changes nothing.
    nonisolated static func defaultBrowserURL(
        target: URL,
        browser: BrowserEntry,
        routingEnabled: Bool,
        globalUTMStrippingEnabled: Bool,
        applyBrowserRewrites: (URL, BrowserEntry) -> URL,
        stripUTM: (URL) -> URL
    ) -> URL {
        pickerSelectionURL(
            target: target,
            browser: browser,
            isEmail: false,
            bypassTransformations: !routingEnabled,
            globalUTMStrippingEnabled: globalUTMStrippingEnabled,
            applyBrowserRewrites: applyBrowserRewrites,
            stripUTM: stripUTM)
    }

    private func openWithSystemPhoneHandler(_ url: URL) {
        let yojamBundleId = Bundle.main.bundleIdentifier
        guard let appURL = NSWorkspace.shared.urlsForApplications(toOpen: url)
            .first(where: { Bundle(url: $0)?.bundleIdentifier != yojamBundleId }) else {
            YojamLogger.shared.log("No phone app other than Yojam is available")
            return
        }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        Task {
            do {
                _ = try await NSWorkspace.shared.open(
                    [url], withApplicationAt: appURL, configuration: config)
            } catch {
                YojamLogger.shared.log(
                    "Failed to open phone URL: \(error.localizedDescription)")
            }
        }
    }

    /// Resolve a browser entry's identifier to an app/executable URL.
    func appURL(for bundleId: String) -> URL? {
        if bundleId.hasPrefix("/") {
            let url = URL(fileURLWithPath: bundleId)
            return FileManager.default.isExecutableFile(atPath: bundleId) ? url : nil
        }
        return NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleId)
    }

    // MARK: - Clipboard & Click Monitor

    private func startClipboardMonitor() {
        clipboardMonitor = ClipboardMonitor(
            settingsStore: settingsStore
        ) { [weak self] url in
            self?.statusBarController.showClipboardNotification(
                for: url
            ) {
                let request = IncomingLinkRequest(
                    url: url,
                    origin: .clipboard
                )
                self?.enqueueOrHandle(request)
            }
        }
        clipboardMonitor?.start()
    }

    func showPreferences() {
        preferencesWindowWasExplicitlyOpened = true

        // Show in Cmd+Tab while preferences are open
        NSApp.setActivationPolicy(.regular)

        // openSettingsAction is installed on every scene body evaluation by
        // YojamApp, so by the time any showPreferences caller runs it's set.
        openSettingsAction?()

        // Activate synchronously while we're still inside the user-gesture
        // run-loop tick (status-item menu action). macOS 14+ cooperative
        // activation grants the request inside the gesture context but can
        // refuse it from a deferred async block — the previous bring-to-
        // front-only-after-150ms-asyncAfter path consistently lost the
        // gesture window and left preferences buried behind other apps.
        // If the window already exists from a prior open, promote it now;
        // first-time opens still need bringPreferencesToFront to wait for
        // SwiftUI to instantiate the window.
        NSApp.activate(ignoringOtherApps: true)
        if let existing = identifySettingsWindow() {
            existing.makeKeyAndOrderFront(nil)
        }

        self.bringPreferencesToFront(attempts: 5)
        startWindowCloseObserver()
    }

    /// Stable identifier attached to the SwiftUI Settings window so we can
    /// locate it without relying on frame-size heuristics (which break when
    /// the user resizes the window).
    static let settingsWindowIdentifier = NSUserInterfaceItemIdentifier("YojamPreferences")
    private weak var settingsWindow: NSWindow?

    @objc private func windowDidBecomeKey(_ note: Notification) {
        guard let window = note.object as? NSWindow else { return }
        applyPreferencesWindowConstraintsIfMatching(window)
    }

    private static let preferencesMinSize = NSSize(width: 900, height: 500)

    /// Pin the preferences window to our known-good minimum size. With
    /// the Window scene using the default `.automatic` resizability,
    /// NSWindow.minSize is the sole authority — SwiftUI isn't fighting
    /// us here. We also snap the frame up when the autosaved frame (or
    /// SwiftUI's initial layout) placed the window below the floor.
    private func applyPreferencesWindowConstraintsIfMatching(_ window: NSWindow) {
        guard Self.isPreferencesWindow(window) else { return }
        window.identifier = Self.settingsWindowIdentifier
        window.setFrameAutosaveName("YojamPreferences")
        window.minSize = Self.preferencesMinSize
        // If autosave (or SwiftUI's initial sizing) gave us a frame
        // smaller than the floor, push the frame up now — minSize alone
        // doesn't retroactively enlarge an already-too-small window.
        var frame = window.frame
        var needsResize = false
        if frame.size.width < Self.preferencesMinSize.width {
            frame.size.width = Self.preferencesMinSize.width
            needsResize = true
        }
        if frame.size.height < Self.preferencesMinSize.height {
            frame.size.height = Self.preferencesMinSize.height
            needsResize = true
        }
        if needsResize {
            window.setFrame(frame, display: true, animate: false)
        }
        settingsWindow = window
    }

    /// Close the preferences window if SwiftUI's Window scene auto-opened it.
    /// Retries cover the short delay between AppKit launch and SwiftUI scene
    /// materialization during Finder document opens.
    private func closeAutoOpenedPreferencesWindow(retryCount: Int = 1) {
        guard !preferencesWindowWasExplicitlyOpened else { return }
        if let window = identifySettingsWindow() {
            let wasVisible = window.isVisible
            window.close()
            hideFromCmdTab()
            if wasVisible || retryCount <= 1 { return }
        }

        guard retryCount > 1 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.closeAutoOpenedPreferencesWindow(retryCount: retryCount - 1)
        }
    }

    private func identifySettingsWindow() -> NSWindow? {
        // Already captured on a previous call.
        if let existing = settingsWindow, existing.isVisible { return existing }

        // Match by stable identifier first.
        if let byIdent = NSApp.windows.first(where: { $0.identifier == Self.settingsWindowIdentifier }) {
            settingsWindow = byIdent
            return byIdent
        }

        // Fallback: the SwiftUI Settings scene window has title "Yojam"
        // and is not a panel. Tag it for future lookups.
        if let tagged = NSApp.windows.first(where: { $0.isVisible && Self.isPreferencesWindow($0) }) {
            applyPreferencesWindowConstraintsIfMatching(tagged)
            return tagged
        }
        return nil
    }

    private static func isPreferencesWindow(_ window: NSWindow) -> Bool {
        !UpdateCenter.owns(window) && isPreferencesWindowCandidate(
            identifier: window.identifier,
            title: window.title,
            isPanel: window is NSPanel,
            isSheet: window.sheetParent != nil)
    }

    static func isPreferencesWindowCandidate(
        identifier: NSUserInterfaceItemIdentifier?,
        title: String,
        isPanel: Bool,
        isSheet: Bool
    ) -> Bool {
        // A SwiftUI sheet has an empty title and is not a panel.
        guard !isPanel, !isSheet else { return false }
        if identifier == settingsWindowIdentifier { return true }

        let normalizedTitle = title.lowercased()
        return title.isEmpty
            || normalizedTitle.contains("yojam")
            || normalizedTitle.contains("settings")
            || normalizedTitle.contains("preferences")
    }

    private func bringPreferencesToFront(attempts: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            // Order the window in first so when activate lands the right
            // window is already at the top of the app's window stack and
            // won't end up behind a sheet, About panel, or stale frame.
            // Plain activate() on macOS 14+ is a polite request that's
            // ignored unless the activation was user-initiated in the
            // strict sense, so use the deprecated form here too.
            if let settingsWindow = self.identifySettingsWindow() {
                settingsWindow.makeKeyAndOrderFront(nil)
                NSApp.activate(ignoringOtherApps: true)
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            if attempts > 1 {
                self.bringPreferencesToFront(attempts: attempts - 1)
            }
        }
    }

    private var settingsWindowKVO: NSKeyValueObservation?

    private func startWindowCloseObserver() {
        stopWindowCloseObserver()

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self else { return }
            guard let settingsWindow = self.identifySettingsWindow() else { return }
            self.settingsWindowKVO = settingsWindow.observe(
                \.isVisible, options: [.new]
            ) { [weak self] _, change in
                if change.newValue == false {
                    DispatchQueue.main.async {
                        self?.hideFromCmdTab()
                    }
                }
            }
        }
    }

    private func hideFromCmdTab() {
        preferencesWindowWasExplicitlyOpened = false
        NSApp.setActivationPolicy(.accessory)
        stopWindowCloseObserver()
    }

    private func stopWindowCloseObserver() {
        settingsWindowKVO?.invalidate()
        settingsWindowKVO = nil
    }

    /// Yojam is a menu-bar utility. With the preferences scene migrated
    /// from `Settings` (which doesn't count as a window) to `Window`
    /// (which does), SwiftUI's default "terminate on last window closed"
    /// would quit the app whenever the user closes preferences. Override
    /// so the app keeps running in the menu bar.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication, hasVisibleWindows flag: Bool
    ) -> Bool {
        showPreferences()
        return false
    }
}
