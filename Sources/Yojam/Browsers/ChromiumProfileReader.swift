import Foundation

struct ChromiumProfileReader: Sendable {
    private let applicationSupportDirectory: URL

    init(
        applicationSupportDirectory: URL = FileManager.default
            .homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support")
    ) {
        self.applicationSupportDirectory = applicationSupportDirectory
    }

    func readProfiles(
        appSupportPath: String,
        bundleId: String,
        userDataDirectory: String? = nil
    ) -> [BrowserProfile] {
        let root = userDataRoot(
            appSupportPath: appSupportPath,
            userDataDirectory: userDataDirectory)
        let localState = root.appendingPathComponent("Local State").path
        guard FileManager.default.fileExists(atPath: localState) else {
            YojamLogger.shared.log("ChromiumProfileReader: Local State not found at \(localState)")
            return []
        }
        var list = profileList(in: root)
        if list == nil {
            // The browser may have been writing the file.
            usleep(100_000)
            list = profileList(in: root)
        }
        guard let list else {
            YojamLogger.shared.log("ChromiumProfileReader: Failed to parse Local State for \(bundleId)")
            return []
        }
        return list.profiles.map { directory, info in
            let names = [info["name"], info["gaia_name"]].compactMap { $0 as? String }
            return BrowserProfile(
                id: directory,
                name: names.first.flatMap { $0.isEmpty ? nil : $0 } ?? directory,
                email: info["user_name"] as? String,
                browserBundleId: bundleId,
                isDefault: directory == (list.lastUsed ?? "Default"))
        }.sorted { $0.name < $1.name }
    }

    /// Whether a link that names no profile opens in this one: the browser has
    /// no other, and no other instance of it could take the link.
    func isOnlyProfile(
        _ profileId: String,
        appSupportPath: String,
        runningInstances: [pid_t]
    ) -> Bool {
        let root = userDataRoot(appSupportPath: appSupportPath, userDataDirectory: nil)
        guard runningInstances.isEmpty || runningInstances == [instance(using: root)],
              let list = profileList(in: root) else { return false }
        // A guest window makes the guest profile the last one used.
        return Array(list.profiles.keys) == [profileId] && (list.lastUsed ?? profileId) == profileId
    }

    private struct ProfileList {
        let profiles: [String: [String: Any]]
        /// The profile that the browser opens at launch.
        let lastUsed: String?
    }

    private func profileList(in root: URL) -> ProfileList? {
        guard let data = try? Data(contentsOf: root.appendingPathComponent("Local State")),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let section = json["profile"] as? [String: Any],
              let profiles = section["info_cache"] as? [String: [String: Any]] else { return nil }
        return ProfileList(profiles: profiles, lastUsed: section["last_used"] as? String)
    }

    /// While a browser uses a data directory, SingletonLock there is a link to
    /// "host name-process ID".
    private func instance(using root: URL) -> pid_t? {
        let lock = root.appendingPathComponent("SingletonLock").path
        guard let owner = try? FileManager.default.destinationOfSymbolicLink(atPath: lock) else {
            return nil
        }
        return owner.split(separator: "-").last.flatMap { pid_t($0) }
    }

    private func userDataRoot(
        appSupportPath: String,
        userDataDirectory: String?
    ) -> URL {
        if let userDataDirectory,
           !userDataDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: expandedPath(userDataDirectory))
        }
        return applicationSupportDirectory
            .appendingPathComponent(appSupportPath)
    }

    private func expandedPath(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if trimmed == "~" { return home }
        if trimmed.hasPrefix("~/") {
            return home + String(trimmed.dropFirst())
        }
        if trimmed.hasPrefix("$HOME/") {
            return home + String(trimmed.dropFirst("$HOME".count))
        }
        return trimmed
    }
}
