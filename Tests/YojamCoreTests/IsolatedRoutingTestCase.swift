import XCTest
import YojamCore

class IsolatedRoutingTestCase: XCTestCase {
    /// Holds the settings suite, whose name is a path. A suite with a plain name leaves an empty file in
    /// ~/Library/Preferences, and that file comes back after a delete.
    let suiteDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("yojam-core-test-suites-\(UUID().uuidString)", isDirectory: true)
    var routingSuiteName: String { suiteDirectory.appendingPathComponent("routing").path }

    func makeSharedStore() -> SharedRoutingStore {
        SharedRoutingStore(suiteName: routingSuiteName)
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        try FileManager.default.createDirectory(at: suiteDirectory, withIntermediateDirectories: true)
    }

    override func tearDown() {
        UserDefaults(suiteName: routingSuiteName)?.removePersistentDomain(forName: routingSuiteName)
        try? FileManager.default.removeItem(at: suiteDirectory)
        super.tearDown()
    }
}
