import XCTest
@testable import Yojam
import YojamCore

class IsolatedSettingsTestCase: XCTestCase {
    /// Holds the settings suites, whose names are paths. A suite with a plain name leaves an empty file in
    /// ~/Library/Preferences, and that file comes back after a delete.
    let suiteDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("yojam-test-suites-\(UUID().uuidString)", isDirectory: true)
    var appSuiteName: String { suiteDirectory.appendingPathComponent("app").path }
    var routingSuiteName: String { suiteDirectory.appendingPathComponent("routing").path }
    let configDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("yojam-tests-\(UUID().uuidString)", isDirectory: true)

    func makeSharedStore() -> SharedRoutingStore {
        SharedRoutingStore(suiteName: routingSuiteName)
    }

    @MainActor
    func makeSettingsStore(
        updateLoginItem: @escaping (Bool) throws -> Void = { _ in },
        loginItemIsEnabled: @escaping () -> Bool = { false }
    ) -> SettingsStore {
        SettingsStore(defaults: UserDefaults(suiteName: appSuiteName)!,
                      defaultsDomainName: appSuiteName, sharedStore: makeSharedStore(),
                      updateLoginItem: updateLoginItem,
                      loginItemIsEnabled: loginItemIsEnabled)
    }

    @MainActor
    func makeConfigFileManager(
        settingsStore: SettingsStore,
        writeDelay: TimeInterval = 0.3,
        onImport: (() -> Void)? = nil,
        onWrite: (() -> Void)? = nil
    ) -> ConfigFileManager {
        ConfigFileManager(settingsStore: settingsStore,
                          defaultConfigPath: configDirectory.appendingPathComponent("config.json"),
                          writeDelay: writeDelay, onImport: onImport, onWrite: onWrite)
    }

    @MainActor
    func makeRoutingSuggestionEngine(
        saveDelay: TimeInterval = 2.0,
        onPersistedChange: @escaping @MainActor () -> Void = {}
    ) -> RoutingSuggestionEngine {
        RoutingSuggestionEngine(sharedDefaults: makeSharedStore().defaults,
                                saveDelay: saveDelay, onPersistedChange: onPersistedChange)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: suiteDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        UserDefaults(suiteName: appSuiteName)?.removePersistentDomain(forName: appSuiteName)
        UserDefaults(suiteName: routingSuiteName)?.removePersistentDomain(forName: routingSuiteName)
        try? FileManager.default.removeItem(at: suiteDirectory)
        try? FileManager.default.removeItem(at: configDirectory)
        super.tearDown()
    }
}
