import XCTest
@testable import Yojam

/// Behaves like macOS: a start request for an app that is already starting
/// succeeds, but its arguments are dropped.
@MainActor
private final class FakeLaunchSystem: LaunchSystem {
    var state = AppRunState.stopped
    var startDuration = Duration.milliseconds(30)
    private(set) var received: [String] = []
    private(set) var dropped: [LaunchPayload] = []
    var onDelivery: () -> Void = {}

    func state(of appURL: URL) -> AppRunState { state }

    func start(_ payload: LaunchPayload, appURL: URL, asNewInstance: Bool) async {
        if asNewInstance {
            deliver("new instance", payload)
            return
        }
        guard state == .stopped else {
            if case .arguments = payload { dropped.append(payload) } else { deliver("start", payload) }
            return
        }
        // macOS lists a new app only after a moment.
        try? await Task.sleep(for: .milliseconds(5))
        state = .starting
        deliver("start", payload)
        Task {
            try? await Task.sleep(for: startDuration)
            state = .running
        }
    }

    func forward(_ payload: LaunchPayload, appURL: URL) {
        XCTAssertEqual(state, .running)
        deliver("forward", payload)
    }

    private func deliver(_ how: String, _ payload: LaunchPayload) {
        switch payload {
        case .link(let url): received.append("\(how) \(url.absoluteString)")
        case .arguments(let arguments): received.append("\(how) \(arguments.joined(separator: " "))")
        }
        onDelivery()
    }
}

@MainActor
final class AppLauncherTests: XCTestCase {
    private let browser = URL(fileURLWithPath: "/Applications/Example.app")

    private func deliveries(
        _ count: Int, from system: FakeLaunchSystem, _ launch: (AppLauncher) -> Void
    ) async -> [String] {
        let delivered = expectation(description: "delivered")
        delivered.expectedFulfillmentCount = count
        system.onDelivery = { delivered.fulfill() }
        let launcher = AppLauncher(system: system, pollInterval: .milliseconds(2))
        launch(launcher)
        await fulfillment(of: [delivered], timeout: 2)
        XCTAssertEqual(system.dropped, [])
        return system.received
    }

    func testLinksForAnAppThatStartsWaitUntilItHasStarted() async {
        let received = await deliveries(3, from: FakeLaunchSystem()) { launcher in
            launcher.launch(.arguments(["--profile", "Work", "https://a.example"]), appURL: browser)
            launcher.launch(.arguments(["--profile", "Work", "https://b.example"]), appURL: browser)
            launcher.launch(.link(URL(string: "https://c.example")!), appURL: browser)
        }
        XCTAssertEqual(received, [
            "start --profile Work https://a.example",
            "forward --profile Work https://b.example",
            "forward https://c.example",
        ])
    }

    func testAPlainLinkThatStartsTheAppDoesNotSwallowAProfileLaunch() async {
        let received = await deliveries(2, from: FakeLaunchSystem()) { launcher in
            launcher.launch(.link(URL(string: "https://a.example")!), appURL: browser)
            launcher.launch(.arguments(["--profile", "Work", "https://b.example"]), appURL: browser)
        }
        XCTAssertEqual(received, [
            "start https://a.example", "forward --profile Work https://b.example",
        ])
    }

    /// The arguments that reach a profile depend on the instances that run then.
    func testAWaitingLinkIsPreparedWhenItIsDelivered() async {
        let system = FakeLaunchSystem()
        let received = await deliveries(2, from: system) { launcher in
            launcher.launch(.arguments(["--user-data-dir=/work", "https://a.example"]), appURL: browser)
            launcher.launch(
                system.state == .running
                    ? .arguments(["--profile-directory=Default", "https://b.example"])
                    : .link(URL(string: "https://b.example")!),
                appURL: browser)
        }
        XCTAssertEqual(received, [
            "start --user-data-dir=/work https://a.example",
            "forward --profile-directory=Default https://b.example",
        ])
    }

    func testAnAppThatSomebodyElseIsStartingGetsTheLinkOnceItRuns() async {
        let system = FakeLaunchSystem()
        system.state = .starting
        Task {
            try? await Task.sleep(for: .milliseconds(20))
            system.state = .running
        }
        let received = await deliveries(1, from: system) { launcher in
            launcher.launch(.arguments(["--profile", "Work", "https://a.example"]), appURL: browser)
        }
        XCTAssertEqual(received, ["forward --profile Work https://a.example"])
    }

    func testARunningAppGetsLinksInOrder() async {
        let system = FakeLaunchSystem()
        system.state = .running
        let received = await deliveries(3, from: system) { launcher in
            for name in ["a", "b", "c"] {
                launcher.launch(.link(URL(string: "https://\(name).example")!), appURL: browser)
            }
        }
        XCTAssertEqual(received, [
            "forward https://a.example", "forward https://b.example", "forward https://c.example",
        ])
    }

    func testOneAppThatStartsDoesNotHoldUpAnother() async {
        let system = FakeLaunchSystem()
        system.startDuration = .seconds(5)
        let received = await deliveries(2, from: system) { launcher in
            launcher.launch(.arguments(["https://a.example"]), appURL: browser)
            launcher.launch(
                .arguments(["https://b.example"]), appURL: browser, asNewInstance: true)
        }
        XCTAssertEqual(Set(received), ["start https://a.example", "new instance https://b.example"])
    }

    func testABareExecutableGetsALinkAsItsArgument() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = folder.appendingPathComponent("open-link")
        try "#!/bin/sh\nprintf %s \"$1\" > \"$0.txt\"\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let link = "https://a.example/?q=1&r=2"
        func received() -> String? { try? String(contentsOfFile: script.path + ".txt", encoding: .utf8) }

        AppLauncher().launch(.link(URL(string: link)!), appURL: script)

        for _ in 0..<250 where received() != link { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(received(), link)
    }

    func testABareExecutableNeverCountsAsStarting() {
        XCTAssertEqual(
            WorkspaceLaunchSystem().state(of: URL(fileURLWithPath: "/usr/bin/true")), .running)
    }
}
