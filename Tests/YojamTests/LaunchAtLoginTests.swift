import XCTest
@testable import Yojam

@MainActor
final class LaunchAtLoginTests: IsolatedSettingsTestCase {
    private struct NotRegistered: Error {}

    /// `unregister()` throws when there is no login item to remove.
    func testResetLeavesLaunchAtLoginOff() {
        let store = makeSettingsStore { enabled in
            if !enabled { throw NotRegistered() }
        }

        store.resetToDefaults()

        XCTAssertFalse(store.launchAtLogin)
    }

    func testRefreshFollowsSystemSettingsWithoutRegistering() {
        var calls: [Bool] = []
        var systemState = true
        let store = makeSettingsStore(
            updateLoginItem: { calls.append($0) },
            loginItemIsEnabled: { systemState })

        store.refreshLaunchAtLogin()
        XCTAssertTrue(store.launchAtLogin)
        systemState = false
        store.refreshLaunchAtLogin()

        XCTAssertFalse(store.launchAtLogin)
        XCTAssertFalse(makeSettingsStore().launchAtLogin)
        XCTAssertEqual(calls, [])
    }
}
