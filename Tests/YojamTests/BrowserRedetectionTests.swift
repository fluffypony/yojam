import XCTest
@testable import Yojam
import YojamCore

@MainActor
final class BrowserRedetectionTests: IsolatedSettingsTestCase {
    func testRedetectDropsManualEntriesAndSavesTheNewList() {
        let store = makeSettingsStore()
        let manager = BrowserManager(settingsStore: store)
        manager.addBrowser(BrowserEntry(
            bundleIdentifier: "com.example.manual", displayName: "Manual", source: .manual))

        manager.redetect()

        XCTAssertFalse(manager.browsers.contains { $0.bundleIdentifier == "com.example.manual" })
        XCTAssertEqual(store.loadBrowsers().map(\.id), manager.browsers.map(\.id))
    }

    func testLaunchKeepsAHandWrittenProfileEntryWithoutAProfileName() {
        let store = makeSettingsStore()
        store.saveBrowsers([
            BrowserEntry(bundleIdentifier: "org.mozilla.firefox", displayName: "Work", profileId: "work"),
            BrowserEntry(bundleIdentifier: "org.mozilla.firefox", displayName: "Blank", profileId: "blank", profileName: ""),
        ])

        let manager = BrowserManager(settingsStore: store)

        XCTAssertEqual(manager.browsers.map(\.displayName), ["Work"])
    }
}
