import XCTest
@testable import Yojam

final class ChromiumProfileReaderTests: XCTestCase {
    func testCustomUserDataDirectoryDrivesProfileDiscovery() throws {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDirectory) }
        try FileManager.default.createDirectory(
            at: tempDirectory,
            withIntermediateDirectories: true)

        let localState = """
        {
          "profile": {
            "last_used": "Profile 2",
            "info_cache": {
              "Default": {
                "name": "Personal",
                "user_name": "me@example.com"
              },
              "Profile 2": {
                "name": "Work",
                "user_name": "work@example.com"
              }
            }
          }
        }
        """
        try localState.write(
            to: tempDirectory.appendingPathComponent("Local State"),
            atomically: true,
            encoding: .utf8)

        let profiles = ChromiumProfileReader().readProfiles(
            appSupportPath: "Ignored",
            bundleId: "org.chromium.Chromium",
            userDataDirectory: tempDirectory.path)

        XCTAssertEqual(Set(profiles.map(\.id)), ["Default", "Profile 2"])
        XCTAssertEqual(profiles.first(where: { $0.id == "Profile 2" })?.name, "Work")
        XCTAssertEqual(profiles.first(where: { $0.id == "Profile 2" })?.isDefault, true)
    }

    func testOnlyProfileNeedsNoArgumentWhenItsBrowserTakesTheLink() throws {
        let support = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: support) }
        let root = support.appendingPathComponent("Browser", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: root.appendingPathComponent("SingletonLock").path,
            withDestinationPath: "my-mac.local-4711")
        func isOnly(
            _ profile: String, profiles: [String], lastUsed: String? = nil, running: [pid_t] = [4711]
        ) throws -> Bool {
            var section: [String: Any] = ["info_cache": Dictionary(
                uniqueKeysWithValues: profiles.map { ($0, ["name": $0]) })]
            section["last_used"] = lastUsed
            try JSONSerialization.data(withJSONObject: ["profile": section])
                .write(to: root.appendingPathComponent("Local State"))
            return ChromiumProfileReader(applicationSupportDirectory: support)
                .isOnlyProfile(profile, appSupportPath: "Browser", runningInstances: running)
        }

        XCTAssertTrue(try isOnly("Default", profiles: ["Default"]))
        XCTAssertTrue(try isOnly("Default", profiles: ["Default"], lastUsed: "Default", running: []))
        XCTAssertFalse(try isOnly("Default", profiles: ["Default", "Profile 1"], lastUsed: "Default"))
        XCTAssertFalse(try isOnly("Profile 1", profiles: ["Default"]))
        XCTAssertFalse(try isOnly("Default", profiles: ["Default"], lastUsed: "Guest Profile"))
        XCTAssertFalse(try isOnly("Default", profiles: ["Default"], running: [815]))
        XCTAssertFalse(try isOnly("Default", profiles: ["Default"], running: [4711, 815]))
    }
}
