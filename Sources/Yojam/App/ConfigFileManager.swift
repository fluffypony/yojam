import Combine
import CryptoKit
import Foundation

/// Two-way sync between SettingsStore and a flat JSON file at
/// the default config path or a user-selected custom path.
///
/// Power users can check this file into dotfiles, edit it in $EDITOR, and
/// see their changes picked up without restarting Yojam.
///
/// Not intended as the canonical source of truth — App Group `UserDefaults`
/// remains authoritative for performance (extensions read it directly). The
/// file is a human-editable mirror. Writes from the app are debounced and
/// atomic; external edits are detected via `DispatchSource.FileSystemObject`.
/// Repeated events are ignored by comparing their content with the last data
/// written or imported.
@MainActor
final class ConfigFileManager {
    /// On-disk location of the flat-file mirror. Exposed so the
    /// Advanced tab can surface the path and hand it to NSWorkspace/Finder.
    private(set) var configPath: URL
    private var fsSource: DispatchSourceFileSystemObject?
    private let settingsStore: SettingsStore
    private let fallbackConfigPath: URL
    private let onImport: (() -> Void)?
    private var pathSubscription: AnyCancellable?
    private var configSubscription: AnyCancellable?
    private var pendingWrite: DispatchWorkItem?
    /// The file text last written or imported. Its digest is stored with the
    /// routing data, so the next launch can tell an edit from its own mirror.
    private var lastObservedData: Data? {
        didSet { storedDigest = lastObservedData.map(Self.digest) }
    }
    private static let digestKey = "configMirrorDigest"
    private var rejectedData: Data?
    private var isApplyingExternalChange = false
    private let writeDelay: TimeInterval
    private let onWrite: (() -> Void)?

    /// Default on-disk path for the flat-file mirror.
    static var defaultConfigPath: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Yojam/config.json")
    }

    static func configPath(for settingsStore: SettingsStore) -> URL {
        configPath(forRawPath: settingsStore.configFilePath)
    }

    private static func configPath(forRawPath rawPath: String?, fallback: URL = defaultConfigPath) -> URL {
        guard let rawPath = rawPath?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !rawPath.isEmpty else {
            return fallback
        }
        return URL(fileURLWithPath: (rawPath as NSString).expandingTildeInPath)
            .standardizedFileURL
    }

    private static func isCustomPath(_ rawPath: String?) -> Bool {
        guard let rawPath else { return false }
        return !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    init(
        settingsStore: SettingsStore,
        defaultConfigPath: URL = ConfigFileManager.defaultConfigPath,
        writeDelay: TimeInterval = 0.3,
        onImport: (() -> Void)? = nil,
        onWrite: (() -> Void)? = nil
    ) {
        self.settingsStore = settingsStore
        self.fallbackConfigPath = defaultConfigPath
        self.writeDelay = writeDelay
        self.onImport = onImport
        self.onWrite = onWrite
        self.configPath = Self.configPath(forRawPath: settingsStore.configFilePath, fallback: defaultConfigPath)
        self.pathSubscription = settingsStore.$configFilePath
            .dropFirst()
            .sink { [weak self] rawPath in
                self?.switchToConfiguredPath(rawPath)
            }
        self.configSubscription = settingsStore.routingDataDidChange
            .merge(with: settingsStore.configMirrorDataDidChange)
            .sink { [weak self] in
                self?.scheduleWrite()
            }
    }

    deinit {
        fsSource?.cancel()
    }

    func start() {
        let dir = configPath.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if !FileManager.default.fileExists(atPath: configPath.path) || holdsOwnText() {
            // Settings can have moved on since the last write (iCloud,
            // detection, a quit before the write), so the file is stale.
            writeConfig()
        } else if isUsingCustomPath || storedDigest != nil {
            // Someone edited the file while Yojam was closed.
            //
            // One canonical write migrates 1.2.0 mirrors away from local
            // installation timestamps. Byte comparison keeps this a no-op
            // once every writer is using the portable representation.
            if importExistingConfig(isEdit: storedDigest != nil) { writeConfig() }
        } else {
            replaceUnidentifiedFile()
        }
        startWatching()
    }

    /// Releases up to 1.3.1 stored no digest and did not import the default file
    /// at launch. It can be older than the settings, or hold an edit that they
    /// ignored. So the settings replace it, and a copy stays.
    /// Remove once upgrades from 1.3.1 or earlier are no longer supported.
    private func replaceUnidentifiedFile() {
        guard let data = try? Data(contentsOf: configPath) else { return }
        let digest = Self.digest(data)
        let folder = fallbackConfigPath.deletingLastPathComponent()
        var copy = folder.appendingPathComponent("config-before-1.4.0.json")
        if FileManager.default.fileExists(atPath: copy.path),
           (try? Data(contentsOf: copy)) != data {
            copy = folder.appendingPathComponent("config-before-1.4.0-\(digest.prefix(8)).json")
        }
        do {
            try data.write(to: copy, options: .atomic)
        } catch {
            // Without a copy, no write may replace the text.
            rejectedData = data
            YojamLogger.shared.log(
                "ConfigFileManager: cannot copy the config file: \(error.localizedDescription)")
            return
        }
        // A text that does not import stays. Its digest tells a correction from it.
        storedDigest = digest
        writeConfig()
    }

    private func holdsOwnText() -> Bool {
        guard let data = try? Data(contentsOf: configPath) else { return false }
        return Self.digest(data) == storedDigest
    }

    private var storedDigest: String? {
        get { settingsStore.sharedStore.defaults.string(forKey: Self.digestKey) }
        set { settingsStore.sharedStore.defaults.set(newValue, forKey: Self.digestKey) }
    }

    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private var isUsingCustomPath: Bool {
        guard let path = settingsStore.configFilePath?
            .trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }
        return !path.isEmpty
    }

    private func switchToConfiguredPath(_ rawPath: String?) {
        let newPath = Self.configPath(forRawPath: rawPath, fallback: fallbackConfigPath)
        guard newPath != configPath else { return }
        fsSource?.cancel()
        fsSource = nil
        pendingWrite?.cancel()
        pendingWrite = nil
        configPath = newPath
        if Self.isCustomPath(rawPath),
           FileManager.default.fileExists(atPath: configPath.path) {
            // Preserve invalid or partially downloaded content instead of
            // replacing it with this Mac's current settings.
            if importExistingConfig(isEdit: false) {
                writeConfig()
            }
        } else {
            writeConfig()
        }
        startWatching()
    }

    private func importExistingConfig(isEdit: Bool) -> Bool {
        guard let data = try? Data(contentsOf: configPath), !data.isEmpty else {
            return false
        }
        do {
            isApplyingExternalChange = true
            defer { isApplyingExternalChange = false }
            try settingsStore.importConfigMirrorJSON(data, isEdit: isEdit)
            lastObservedData = data
            onImport?()
            YojamLogger.shared.log("ConfigFileManager: imported config from \(configPath.lastPathComponent)")
            return true
        } catch {
            rejectedData = data
            YojamLogger.shared.log("ConfigFileManager: startup import invalid (\(error.localizedDescription))")
            return false
        }
    }

    // MARK: - Writing

    func scheduleWrite() {
        guard !isApplyingExternalChange else { return }
        pendingWrite?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWrite = nil
            self.writeConfig()
        }
        pendingWrite = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + writeDelay,
            execute: work)
    }

    /// The file behind `configPath`. Dotfile setups symlink the config, and an
    /// atomic replace must land on the target, not on the link.
    private var fileURL: URL {
        var url = configPath
        for _ in 0..<8 {
            guard let destination = try? FileManager.default.destinationOfSymbolicLink(
                atPath: url.path) else { break }
            url = URL(fileURLWithPath: destination, relativeTo: url.deletingLastPathComponent())
                .standardizedFileURL
        }
        return url
    }

    /// True when the file holds text that was not imported and that a write
    /// would destroy, for example a hand edit with a syntax error.
    private func holdsUnimportedEdit(_ data: Data) -> Bool {
        guard !data.isEmpty, data != lastObservedData else { return false }
        return data == rejectedData
            || (try? JSONDecoder().decode(SettingsExport.self, from: data)) == nil
    }

    func writeConfig() {
        do {
            let fileURL = fileURL
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try settingsStore.exportConfigMirrorJSON()
            if let existing = try? Data(contentsOf: fileURL) {
                if existing == data {
                    lastObservedData = data
                    return
                }
                if holdsUnimportedEdit(existing) {
                    YojamLogger.shared.log(
                        "ConfigFileManager: not writing over an edit that does not import")
                    return
                }
            }
            let tempPath = fileURL.appendingPathExtension("tmp")
            try data.write(to: tempPath, options: .atomic)
            if FileManager.default.fileExists(atPath: fileURL.path) {
                _ = try FileManager.default.replaceItemAt(fileURL, withItemAt: tempPath)
            } else {
                try FileManager.default.moveItem(at: tempPath, to: fileURL)
            }
            lastObservedData = data
            onWrite?()
        } catch {
            YojamLogger.shared.log("ConfigFileManager: write failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Watching

    private func startWatching() {
        fsSource?.cancel()
        let fd = open(configPath.path, O_EVTONLY)
        guard fd >= 0 else {
            YojamLogger.shared.log("ConfigFileManager: cannot open \(configPath.path) for watching")
            return
        }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .extend],
            queue: .main)
        source.setEventHandler { [weak self] in
            self?.handleExternalChange()
        }
        source.setCancelHandler {
            close(fd)
        }
        source.resume()
        fsSource = source
    }

    private func handleExternalChange() {
        // Re-arm on the current inode before reading. If a file provider
        // replaced the file while this event was queued, the read sees the
        // newest contents and any later replacement is observed by the new fd.
        fsSource?.cancel()
        fsSource = nil
        if !FileManager.default.fileExists(atPath: configPath.path) {
            writeConfig()
        }
        startWatching()

        guard let data = try? Data(contentsOf: configPath) else { return }
        // Ignore content we have already applied, regardless of how long a
        // file provider took to deliver or replay the inode replacement.
        guard data != lastObservedData else { return }
        do {
            pendingWrite?.cancel()
            pendingWrite = nil
            isApplyingExternalChange = true
            defer { isApplyingExternalChange = false }
            let hasNewDates = try settingsStore.importConfigMirrorJSON(data, isEdit: true)
            lastObservedData = data
            onImport?()
            YojamLogger.shared.log("ConfigFileManager: imported external edit from \(configPath.lastPathComponent)")
            // iCloud compares dates, so the next edit must start from the new ones.
            if hasNewDates, settingsStore.iCloudSyncEnabled,
               (try? Data(contentsOf: configPath)) == data {
                writeConfig()
            }
        } catch {
            rejectedData = data
            YojamLogger.shared.log("ConfigFileManager: external edit invalid (\(error.localizedDescription))")
        }
    }
}
