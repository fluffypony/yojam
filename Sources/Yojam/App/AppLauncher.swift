import AppKit

enum LaunchPayload: Equatable {
    /// macOS delivers the link to the app.
    case link(URL)
    /// The app finds the link among its command-line arguments.
    case arguments([String])
}

/// Hands links to other apps.
///
/// macOS ignores the arguments of a launch request for an app that is still
/// starting. A profile launch carries its link in those arguments, so the link
/// would be lost. While an app starts, later links for it wait here.
@MainActor
final class AppLauncher {
    private let system: any LaunchSystem
    private let pollInterval: Duration
    private var launches: [URL: (id: Int, task: Task<Void, Never>)] = [:]
    private var lastID = 0

    init(
        system: any LaunchSystem = WorkspaceLaunchSystem(),
        pollInterval: Duration = .milliseconds(50)
    ) {
        self.system = system
        self.pollInterval = pollInterval
    }

    /// Evaluates `payload` at delivery, because the arguments that reach a
    /// browser profile depend on the instances that run by then.
    func launch(
        _ payload: @autoclosure @escaping @MainActor () -> LaunchPayload,
        appURL: URL,
        asNewInstance: Bool = false
    ) {
        // Every new instance is a start of its own, so nothing can get lost.
        guard !asNewInstance else {
            Task { await system.start(payload(), appURL: appURL, asNewInstance: true) }
            return
        }
        let previous = launches[appURL]?.task
        lastID += 1
        let id = lastID
        let task = Task {
            await previous?.value
            await deliver(payload, appURL: appURL)
            if launches[appURL]?.id == id { launches[appURL] = nil }
        }
        launches[appURL] = (id, task)
    }

    private func deliver(
        _ payload: @MainActor () -> LaunchPayload, appURL: URL
    ) async {
        // The user or another app may have started it a moment ago.
        await waitWhileStarting(appURL)
        guard system.state(of: appURL) == .stopped else {
            system.forward(payload(), appURL: appURL)
            return
        }
        await system.start(payload(), appURL: appURL, asNewInstance: false)
        await waitWhileStarting(appURL)
    }

    private func waitWhileStarting(_ appURL: URL) async {
        while system.state(of: appURL) == .starting {
            try? await Task.sleep(for: pollInterval)
        }
    }
}

enum AppRunState {
    case stopped, starting, running
}

/// The parts of macOS that a launch needs.
@MainActor
protocol LaunchSystem {
    func state(of appURL: URL) -> AppRunState
    /// Starts the app with the payload through Launch Services, and returns when
    /// macOS has accepted it. A browser executable that Yojam runs directly can
    /// hold its link back until the user opens the browser.
    func start(_ payload: LaunchPayload, appURL: URL, asNewInstance: Bool) async
    /// Hands the payload to an app that runs.
    func forward(_ payload: LaunchPayload, appURL: URL)
}

struct WorkspaceLaunchSystem: LaunchSystem {
    /// Some apps never report that they have finished launching.
    private static let longestStart: TimeInterval = 15

    func state(of appURL: URL) -> AppRunState {
        // Only app bundles start through Launch Services.
        guard Self.isAppBundle(appURL) else { return .running }
        let apps = Self.runningApps(at: appURL)
        guard !apps.isEmpty else { return .stopped }
        let isStarting = apps.contains { app in
            // A process that Launch Services did not start has no launch date
            // and never counts as finished.
            guard !app.isFinishedLaunching, let launchDate = app.launchDate else { return false }
            return -launchDate.timeIntervalSinceNow < Self.longestStart
        }
        return isStarting ? .starting : .running
    }

    func start(_ payload: LaunchPayload, appURL: URL, asNewInstance: Bool) async {
        guard Self.isAppBundle(appURL) else {
            forward(payload, appURL: appURL)
            return
        }
        let configuration = Self.configuration(asNewInstance: asNewInstance)
        let begin = ContinuousClock.now
        do {
            switch payload {
            case .link(let url):
                try await NSWorkspace.shared.open(
                    [url], withApplicationAt: appURL, configuration: configuration)
            case .arguments(let arguments):
                configuration.arguments = arguments
                try await NSWorkspace.shared.openApplication(
                    at: appURL, configuration: configuration)
            }
            Self.logHandOver("Started", appURL, since: begin)
        } catch {
            Self.logFailure(appURL, error)
        }
    }

    func forward(_ payload: LaunchPayload, appURL: URL) {
        switch payload {
        case .link(let url):
            // macOS delivers links only to apps.
            guard Self.isAppBundle(appURL) else {
                run([url.absoluteString], appURL: appURL)
                return
            }
            let begin = ContinuousClock.now
            NSWorkspace.shared.open(
                [url], withApplicationAt: appURL,
                configuration: Self.configuration(asNewInstance: false)
            ) { _, error in
                if let error {
                    Self.logFailure(appURL, error)
                } else {
                    Self.logHandOver("Handed a link to", appURL, since: begin)
                }
            }
        case .arguments(let arguments):
            run(arguments, appURL: appURL)
        }
    }

    /// A browser that runs takes arguments only from a second process of its
    /// own executable, which passes them on and exits.
    private func run(_ arguments: [String], appURL: URL) {
        let begin = ContinuousClock.now
        let process = Process()
        process.executableURL = Bundle(url: appURL)?.executableURL ?? appURL
        process.arguments = arguments
        process.terminationHandler = { process in
            if process.terminationStatus == 0 {
                Self.logHandOver("Passed arguments to", appURL, since: begin)
            } else {
                YojamLogger.shared.log(
                    "\(appURL.lastPathComponent) exited with status \(process.terminationStatus)")
            }
        }
        do {
            try process.run()
        } catch {
            Self.logFailure(appURL, error)
            return
        }
        // With several instances, only the app knows which one took the link.
        let apps = Self.runningApps(at: appURL)
        if apps.count == 1 { apps[0].activate() }
    }

    private static func configuration(asNewInstance: Bool) -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.addsToRecentItems = false
        configuration.createsNewApplicationInstance = asNewInstance
        return configuration
    }

    private static func isAppBundle(_ appURL: URL) -> Bool {
        appURL.pathExtension.caseInsensitiveCompare("app") == .orderedSame
    }

    private static func runningApps(at appURL: URL) -> [NSRunningApplication] {
        guard isAppBundle(appURL),
              let bundleID = Bundle(url: appURL)?.bundleIdentifier else { return [] }
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
    }

    private nonisolated static func logHandOver(
        _ action: String, _ appURL: URL, since begin: ContinuousClock.Instant
    ) {
        let elapsed = (ContinuousClock.now - begin) / .milliseconds(1)
        YojamLogger.shared.log("\(action) \(appURL.lastPathComponent) in \(Int(elapsed)) ms")
    }

    private nonisolated static func logFailure(_ appURL: URL, _ error: any Error) {
        YojamLogger.shared.log(
            "Failed to open a link in \(appURL.lastPathComponent): \(error.localizedDescription)")
    }
}
