import XCTest
@testable import Yojam
import YojamCore

private final class MemoryCloudStore: CloudKeyValueStore {
    var values: [String: Any] = [:]
    @discardableResult func synchronize() -> Bool { true }
    func data(forKey key: String) -> Data? { values[key] as? Data }
    func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    func string(forKey key: String) -> String? { values[key] as? String }
    func object(forKey key: String) -> Any? { values[key] }
    func longLong(forKey key: String) -> Int64 { Int64(values[key] as? Int ?? 0) }
    func bool(forKey key: String) -> Bool { values[key] as? Bool ?? false }
    func double(forKey key: String) -> Double { values[key] as? Double ?? 0 }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
}

final class SettingsSyncTests: IsolatedSettingsTestCase {
    /// `@Published` notifies before the value changes, so a subscriber can
    /// start sync while the setting still reads false.
    @MainActor
    func testFirstPushMergesCloudWhenStartedBeforeSyncReadsEnabled() throws {
        let cloud = MemoryCloudStore()
        cloud.values["sync_browsers"] = try JSONEncoder().encode([
            ICloudBrowserSyncRecord(browser: BrowserEntry(
                bundleIdentifier: "com.example.cloud", displayName: "Cloud"))
        ])
        let store = makeSettingsStore()
        store.saveBrowsers([BrowserEntry(bundleIdentifier: "com.example.local", displayName: "Local")])
        let manager = ICloudSyncManager(settingsStore: store, kvStore: cloud)
        defer { manager.stopSync() }
        manager.startSync()

        store.iCloudSyncEnabled = true
        manager.pushToCloud()

        XCTAssertEqual(Set(store.loadBrowsers().map(\.displayName)), ["Cloud", "Local"])
        let pushed = try JSONDecoder().decode(
            [ICloudBrowserSyncRecord].self,
            from: XCTUnwrap(cloud.data(forKey: "sync_browsers")))
        XCTAssertTrue(pushed.contains { $0.browser.displayName == "Cloud" })
    }

    @MainActor
    func testRemovedBrowserIsOnlySuggestedWhenDetectedAgain() {
        let store = makeSettingsStore()
        store.saveEmailClients([])
        store.savePhoneClients([])
        store.saveBrowsers([
            BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome"),
            BrowserEntry(bundleIdentifier: "com.apple.Safari", displayName: "Safari", position: 1)
        ])
        let manager = BrowserManager(settingsStore: store)
        manager.removeBrowser(at: 1)

        // A later launch reads the same stores and detects Safari again.
        let relaunched = BrowserManager(settingsStore: makeSettingsStore())
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        relaunched.handleAppInstalled(bundleId: "com.apple.Safari", appURL: safari)

        XCTAssertEqual(relaunched.browsers.map(\.bundleIdentifier), ["com.google.Chrome"])
        XCTAssertEqual(relaunched.suggestedBrowsers.filter { $0.profileId == nil }.map(\.bundleIdentifier),
                       ["com.apple.Safari"])

        // Adding it back forgets the removal.
        relaunched.confirmSuggested(relaunched.suggestedBrowsers.first { $0.profileId == nil }!)
        XCTAssertTrue(store.removedBrowserBundleIds.isEmpty)
    }

    @MainActor
    func testImportKeepsCommandsThisMacAlreadyRunsAndDisablesNewOnes() throws {
        let store = makeSettingsStore()
        store.saveBrowsers([
            BrowserEntry(bundleIdentifier: "com.example.zoom", displayName: "Zoom",
                         source: .manual, customLaunchArgs: "$URL"),
            BrowserEntry(bundleIdentifier: "/usr/bin/open", displayName: "Tool", position: 1,
                         source: .manual, customLaunchArgs: "$URL")
        ])
        store.saveRules([Rule(
            name: "approved", matchType: .domain, pattern: "a.example",
            targetBundleId: "com.example.browser", targetAppName: "Browser",
            ruleCustomLaunchArgs: "--flag $URL")])
        try store.importConfigMirrorJSON(try store.exportConfigMirrorJSON())

        XCTAssertEqual(store.loadBrowsers().map(\.enabled), [true, true])
        XCTAssertEqual(store.loadRules().first { $0.name == "approved" }?.enabled, true)

        // The same file now asks for other commands.
        var foreign = try JSONDecoder().decode(
            SettingsExport.self, from: try store.exportConfigMirrorJSON())
        foreign.browsers[0].customLaunchArgs = "--run-this $URL"
        foreign.browsers[1].bundleIdentifier = "/bin/sh"
        let approved = try XCTUnwrap(foreign.rules.firstIndex { $0.name == "approved" })
        foreign.rules[approved].ruleCustomLaunchArgs = "--other $URL"
        try store.importConfigMirrorJSON(try JSONEncoder().encode(foreign))

        XCTAssertEqual(store.loadBrowsers().map(\.enabled), [false, false])
        XCTAssertEqual(store.loadRules().first { $0.name == "approved" }?.enabled, false)
    }

    @MainActor
    func testSymlinkedConfigIsWrittenThroughTheLink() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let target = configDirectory.appendingPathComponent("dotfiles.json")
        let link = configDirectory.appendingPathComponent("config.json")
        try store.exportConfigMirrorJSON().write(to: target)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let manager = makeConfigFileManager(settingsStore: store)

        store.soundEffectsEnabled = true
        manager.writeConfig()

        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: link.path), target.path)
        XCTAssertEqual(
            try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: target)).soundEffects,
            true)
    }

    /// A file that does not parse holds work the user has not finished.
    @MainActor
    func testUnreadableHandEditIsNotOverwritten() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("config.json")
        let broken = Data("{ \"version\": 6, oops".utf8)
        try broken.write(to: path)
        let manager = makeConfigFileManager(settingsStore: store)
        manager.start()

        store.soundEffectsEnabled = true
        manager.writeConfig()

        XCTAssertEqual(try Data(contentsOf: path), broken)
    }

    @MainActor
    func testIncompleteHandEditIsNotOverwritten() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("config.json")
        let partial = Data("{ \"soundEffects\": true }".utf8)
        try partial.write(to: path)
        store.configFilePath = path.path
        let manager = makeConfigFileManager(settingsStore: store)
        manager.start()

        store.verticalThreshold = 12
        manager.writeConfig()

        XCTAssertEqual(try Data(contentsOf: path), partial)
    }

    @MainActor
    func testImportedRuleWithInvalidRegexIsKeptDisabled() throws {
        let store = makeSettingsStore()
        store.saveRules([Rule(
            name: "typo", matchType: .regex, pattern: "^https://(a",
            targetBundleId: "com.example.browser", targetAppName: "Browser")])

        try store.importConfigMirrorJSON(try store.exportConfigMirrorJSON())

        let rule = store.loadRules().first { $0.name == "typo" }
        XCTAssertEqual(rule?.pattern, "^https://(a")
        XCTAssertEqual(rule?.enabled, false)
    }

    @MainActor
    func testReorderAndToggleSurviveAMergeWithTheOlderCopy() {
        let store = makeSettingsStore()
        let seen = Date()
        func entry(_ name: String, _ position: Int) -> BrowserEntry {
            BrowserEntry(bundleIdentifier: "com.example.\(name)", displayName: name,
                         position: position, lastSeenAt: seen)
        }
        store.saveBrowsers([entry("a", 0), entry("b", 1)])
        store.saveEmailClients([entry("mail", 0), entry("outlook", 1)])
        store.savePhoneClients([entry("facetime", 0), entry("teams", 1)])
        let manager = BrowserManager(settingsStore: store)
        // The peer holds the old state and has seen the apps more recently.
        func peer(_ entries: [BrowserEntry]) -> [BrowserEntry] {
            entries.map { var e = $0; e.lastSeenAt = seen.addingTimeInterval(60); return e }
        }
        let oldBrowsers = peer(manager.browsers)
        let oldEmail = peer(manager.emailClients)
        let oldPhone = peer(manager.phoneClients)

        manager.moveBrowser(from: IndexSet(integer: 1), to: 0)
        manager.moveEmailClient(from: IndexSet(integer: 1), to: 0)
        manager.setPhoneClientEnabled(oldPhone[0].id, false)
        manager.movePhoneClient(from: IndexSet(integer: 1), to: 0)

        func merged(_ key: [BrowserEntry], _ remote: [BrowserEntry]) -> [BrowserEntry] {
            SyncConflictResolver.mergeBrowserLists(local: key, remote: remote)
        }
        XCTAssertEqual(merged(store.loadBrowsers(), oldBrowsers).map(\.displayName), ["b", "a"])
        XCTAssertEqual(merged(store.loadEmailClients(), oldEmail).map(\.displayName), ["outlook", "mail"])
        let phone = merged(store.loadPhoneClients(), oldPhone)
        XCTAssertEqual(phone.map(\.displayName), ["teams", "facetime"])
        XCTAssertEqual(phone.map(\.enabled), [true, false])
        // The peer takes the new order and state.
        XCTAssertEqual(merged(oldPhone, store.loadPhoneClients()).map(\.enabled), [true, false])
    }

    /// Releases up to 1.3.1 saved email and phone drags without new positions.
    @MainActor
    func testStoredEmailOrderBecomesThePositionOrder() {
        let store = makeSettingsStore()
        store.saveEmailClients([
            BrowserEntry(bundleIdentifier: "com.example.outlook", displayName: "outlook", position: 1),
            BrowserEntry(bundleIdentifier: "com.example.mail", displayName: "mail", position: 0)
        ])

        let manager = BrowserManager(settingsStore: store)

        XCTAssertEqual(manager.emailClients.map(\.displayName), ["outlook", "mail"])
        XCTAssertEqual(store.loadEmailClients().map(\.position), [0, 1])
    }

    @MainActor
    func testLaunchKeepsVariantsOfOneBrowser() {
        let store = makeSettingsStore()
        store.saveEmailClients([])
        store.savePhoneClients([])
        store.saveBrowsers([
            BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome"),
            BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome clean",
                         position: 1, stripUTMParams: true, source: .manual),
            // An exact duplicate still goes.
            BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: "Chrome", position: 2)
        ])

        let manager = BrowserManager(settingsStore: store)

        XCTAssertEqual(manager.browsers.map(\.displayName), ["Chrome", "Chrome clean"])
    }

    func testSyncPairsARenamedPeerEntryAndKeepsItsExtraVariant() {
        func chrome(_ name: String, strip: Bool = false, modified: Date? = nil) -> BrowserEntry {
            BrowserEntry(bundleIdentifier: "com.google.Chrome", displayName: name,
                         stripUTMParams: strip, lastModifiedAt: modified)
        }
        let local = chrome("Chrome")

        // The peer renamed its copy, which has another ID.
        let renamed = SyncConflictResolver.mergeBrowserLists(
            local: [local], remote: [chrome("Work", modified: Date())])
        XCTAssertEqual(renamed.map(\.displayName), ["Work"])
        XCTAssertEqual(renamed.map(\.id), [local.id])

        // The peer has two variants of the same browser.
        let variants = SyncConflictResolver.mergeBrowserLists(
            local: [local], remote: [chrome("Chrome"), chrome("Chrome clean", strip: true)])
        XCTAssertEqual(Set(variants.map(\.displayName)), ["Chrome", "Chrome clean"])
        XCTAssertTrue(variants.contains { $0.id == local.id })
    }

    /// Custom apps handle no URL scheme, so handler discovery never sees them.
    @MainActor
    func testReinstalledCustomAppIsFoundAgain() {
        let store = makeSettingsStore()
        store.saveBrowsers([BrowserEntry(
            bundleIdentifier: "com.example.custom", displayName: "Custom",
            source: .manual, isInstalled: false, customLaunchArgs: "$URL")])
        store.saveEmailClients([BrowserEntry(
            bundleIdentifier: "com.example.gone", displayName: "Gone", isInstalled: false)])
        store.savePhoneClients([])
        let manager = BrowserManager(settingsStore: store)

        let restored = manager.restoreReinstalledApps { $0 == "com.example.custom" }

        XCTAssertEqual(restored, ["com.example.custom"])
        XCTAssertEqual(store.loadBrowsers().map(\.isInstalled), [true])
        XCTAssertEqual(store.loadEmailClients().map(\.isInstalled), [false])
    }

    /// Detection and iCloud change settings before, or without, a config write.
    @MainActor
    func testStartupKeepsNewerSettingsWhenTheCustomFileIsUnchanged() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("custom.json")
        store.configFilePath = path.path
        makeConfigFileManager(settingsStore: store).start()

        store.verticalThreshold = 12
        makeConfigFileManager(settingsStore: makeSettingsStore()).start()

        XCTAssertEqual(makeSettingsStore().verticalThreshold, 12)
        XCTAssertEqual(
            try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
                .verticalThreshold,
            12)
    }

    @MainActor
    func testStartupImportsACustomFileEditedWhileClosed() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("custom.json")
        store.configFilePath = path.path
        makeConfigFileManager(settingsStore: store).start()
        var edited = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
        edited.verticalThreshold = 14
        try JSONEncoder().encode(edited).write(to: path)

        makeConfigFileManager(settingsStore: store).start()

        XCTAssertEqual(store.verticalThreshold, 14)
    }

    @MainActor
    func testStartupUpdatesTheDefaultFileAndImportsEditsToIt() throws {
        let store = makeSettingsStore()
        let path = configDirectory.appendingPathComponent("config.json")
        makeConfigFileManager(settingsStore: store).start()

        store.verticalThreshold = 12
        makeConfigFileManager(settingsStore: store).start()
        var mirror = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
        XCTAssertEqual(mirror.verticalThreshold, 12)

        mirror.verticalThreshold = 14
        try JSONEncoder().encode(mirror).write(to: path)
        makeConfigFileManager(settingsStore: store).start()
        XCTAssertEqual(store.verticalThreshold, 14)
    }

    /// The first launch after an update from 1.3.1, which stored no digest.
    @MainActor
    func testStartupKeepsACopyOfADefaultFileOfUnknownOrigin() throws {
        let store = makeSettingsStore()
        store.verticalThreshold = 12
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("config.json")
        let older = try store.exportConfigMirrorJSON()
        try older.write(to: path)

        // 1.3.1 quit before it could write this change to the file.
        store.verticalThreshold = 13
        makeConfigFileManager(settingsStore: store).start()

        XCTAssertEqual(store.verticalThreshold, 13)
        XCTAssertEqual(try Data(contentsOf: path), try store.exportConfigMirrorJSON())
        let copy = configDirectory.appendingPathComponent("config-before-1.4.0.json")
        XCTAssertEqual(try Data(contentsOf: copy), older)

        // An edit made after that launch, while Yojam is closed.
        var edited = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
        edited.soundEffects.toggle()
        try JSONEncoder().encode(edited).write(to: path)
        makeConfigFileManager(settingsStore: store).start()
        XCTAssertEqual(store.soundEffectsEnabled, edited.soundEffects)
        XCTAssertEqual(store.verticalThreshold, 13)
    }

    @MainActor
    func testACopyOfAnEarlierDefaultFileDoesNotStandForThisOne() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let earlier = Data("an earlier file".utf8)
        try earlier.write(to: configDirectory.appendingPathComponent("config-before-1.4.0.json"))
        let older = try store.exportConfigMirrorJSON()
        try older.write(to: configDirectory.appendingPathComponent("config.json"))
        store.verticalThreshold = 13

        makeConfigFileManager(settingsStore: store).start()

        let copies = try FileManager.default.contentsOfDirectory(
            at: configDirectory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("config-before-1.4.0") }
        XCTAssertEqual(Set(try copies.map { try Data(contentsOf: $0) }), [earlier, older])
    }

    /// The digest of the text tells a correction from it.
    @MainActor
    func testACorrectedDefaultFileOfUnknownOriginIsImported() throws {
        let store = makeSettingsStore()
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("config.json")
        var edited = try JSONDecoder().decode(
            SettingsExport.self, from: store.exportConfigMirrorJSON())
        edited.verticalThreshold = 14
        let text = try XCTUnwrap(String(data: JSONEncoder().encode(edited), encoding: .utf8))
        let broken = Data((text + "}").utf8)
        try broken.write(to: path)
        for _ in 1...2 { makeConfigFileManager(settingsStore: store).start() }
        XCTAssertEqual(try Data(contentsOf: path), broken)

        try Data(text.utf8).write(to: path)
        makeConfigFileManager(settingsStore: store).start()
        XCTAssertEqual(store.verticalThreshold, 14)
    }

    @MainActor
    func testADefaultFileOfUnknownOriginStaysWhenItCannotBeCopied() throws {
        let store = makeSettingsStore()
        let path = configDirectory.appendingPathComponent("config.json")
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let older = try store.exportConfigMirrorJSON()
        // The link leads out of the folder, so the file itself can be written.
        let target = FileManager.default.temporaryDirectory
            .appendingPathComponent("yojam-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: target) }
        try older.write(to: target)
        try FileManager.default.createSymbolicLink(at: path, withDestinationURL: target)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: configDirectory.path)
        defer {
            try? FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: configDirectory.path)
        }

        store.verticalThreshold = 13
        let manager = makeConfigFileManager(settingsStore: store)
        manager.start()
        manager.writeConfig()

        XCTAssertEqual(try Data(contentsOf: target), older)
    }

    /// Releases up to 1.3.1 kept the order of email clients and of rules with
    /// equal priority only in the order of the list.
    @MainActor
    func testAnUpdateWithAConfigFileAndICloudKeepsTheOrder() async throws {
        let store = makeSettingsStore()
        store.iCloudSyncEnabled = true
        func client(_ name: String, _ position: Int, seen: TimeInterval) -> BrowserEntry {
            BrowserEntry(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(position)")!,
                         bundleIdentifier: "com.example.\(name)", displayName: name,
                         position: position, lastSeenAt: Date(timeIntervalSince1970: seen))
        }
        func rule(_ name: String, priority: Int = 50) -> Rule {
            Rule(id: UUID(uuidString: "\(name)0000000-0000-0000-0000-000000000000")!, name: name,
                 matchType: .domain, pattern: "a.example", targetBundleId: "com.example.\(name)",
                 targetAppName: name, priority: priority)
        }
        let zoom = BuiltInRules.all[0]
        let rules = [rule("F"), rule("1"), rule("2", priority: zoom.priority), zoom]
        store.saveBrowsers([])
        store.savePhoneClients([])
        store.saveEmailClients([client("outlook", 1, seen: 100), client("mail", 0, seen: 100)])
        store.saveRules(rules)
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("custom.json")
        try store.exportConfigMirrorJSON().write(to: path)
        store.configFilePath = path.path
        // Another Mac on 1.3.1 pushed the same order and has seen the apps later.
        let cloud = MemoryCloudStore()
        cloud.values["sync_browsers"] = try JSONEncoder().encode([ICloudBrowserSyncRecord]())
        cloud.values["sync_emailClients"] = try JSONEncoder().encode(
            [client("outlook", 1, seen: 200), client("mail", 0, seen: 200)]
                .map(ICloudBrowserSyncRecord.init(browser:)))
        cloud.values["sync_rules"] = try JSONEncoder().encode(
            rules.filter { !$0.isBuiltIn }.map(ICloudRuleSyncRecord.init(rule:)))

        let browsers = BrowserManager(settingsStore: store)
        let engine = RuleEngine(settingsStore: store)
        let sync = ICloudSyncManager(settingsStore: store, kvStore: cloud)
        defer { sync.stopSync() }
        sync.browserManager = browsers
        sync.ruleEngine = engine
        sync.startSync()
        let manager = makeConfigFileManager(settingsStore: store, onImport: {
            browsers.emailClients = store.loadEmailClients()
            engine.reloadRules()
        })
        manager.start()
        try await Task.sleep(for: .seconds(4))

        let file = try JSONDecoder().decode(
            SettingsExport.self, from: Data(contentsOf: manager.configPath))
        let pushed = try JSONDecoder().decode(
            [ICloudBrowserSyncRecord].self, from: XCTUnwrap(cloud.data(forKey: "sync_emailClients")))
        for clients in [browsers.emailClients, file.emailClients, pushed.map(\.browser)] {
            XCTAssertEqual(clients.map(\.displayName), ["outlook", "mail"])
            XCTAssertEqual(clients.map(\.position), [0, 1])
        }
        for list in [engine.rules, file.rules] {
            XCTAssertEqual(
                RuleOrdering.sorted(list).prefix(4).map(\.name), ["F", "1", "2", zoom.name])
        }
    }

    /// A hand edit has no date of its own. Another Mac that still has the
    /// earlier state must not win against it.
    @MainActor
    func testAHandEditWinsOverTheEarlierStateInICloud() async throws {
        let store = makeSettingsStore()
        store.iCloudSyncEnabled = true
        func client(_ name: String, _ position: Int, seen: TimeInterval) -> BrowserEntry {
            BrowserEntry(id: UUID(uuidString: "00000000-0000-0000-0000-00000000000\(position)")!,
                         bundleIdentifier: "com.example.\(name)", displayName: name,
                         position: position, lastSeenAt: Date(timeIntervalSince1970: seen))
        }
        store.saveBrowsers([])
        store.savePhoneClients([])
        store.saveEmailClients([client("mail", 0, seen: 100), client("outlook", 1, seen: 100)])
        let rule = Rule(name: "before", matchType: .domain, pattern: "a.example",
                        targetBundleId: "com.example.mail", targetAppName: "Mail")
        store.saveRules([rule])
        let cloud = MemoryCloudStore()
        cloud.values["sync_browsers"] = try JSONEncoder().encode([ICloudBrowserSyncRecord]())
        cloud.values["sync_emailClients"] = try JSONEncoder().encode(
            [client("mail", 0, seen: 200), client("outlook", 1, seen: 200)]
                .map(ICloudBrowserSyncRecord.init(browser:)))
        try FileManager.default.createDirectory(at: configDirectory, withIntermediateDirectories: true)
        let path = configDirectory.appendingPathComponent("custom.json")
        store.configFilePath = path.path
        makeConfigFileManager(settingsStore: store).start()

        // The user puts Outlook first and switches Mail off while Yojam is closed.
        var edited = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
        edited.emailClients.reverse()
        edited.emailClients[1].enabled = false
        let index = try XCTUnwrap(edited.rules.firstIndex { $0.id == rule.id })
        edited.rules[index].name = "after"
        try JSONEncoder().encode(edited).write(to: path)
        let browsers = BrowserManager(settingsStore: store)
        let sync = ICloudSyncManager(settingsStore: store, kvStore: cloud)
        defer { sync.stopSync() }
        sync.browserManager = browsers
        sync.startSync()
        let manager = makeConfigFileManager(settingsStore: store, onImport: {
            browsers.emailClients = store.loadEmailClients()
        })
        manager.start()
        try await Task.sleep(for: .seconds(4))

        let file = try JSONDecoder().decode(
            SettingsExport.self, from: Data(contentsOf: manager.configPath))
        let pushed = try JSONDecoder().decode(
            [ICloudBrowserSyncRecord].self, from: XCTUnwrap(cloud.data(forKey: "sync_emailClients")))
        for clients in [browsers.emailClients, file.emailClients, pushed.map(\.browser)] {
            XCTAssertEqual(clients.map(\.displayName), ["outlook", "mail"])
            XCTAssertEqual(clients.map(\.enabled), [true, false])
        }
        // Only what the user changed counts as changed.
        let rules = store.loadRules()
        XCTAssertNotNil(rules.first { $0.name == "after" }?.lastModifiedAt)
        XCTAssertNil(rules.first { $0.id == BuiltInRules.all[0].id }?.lastModifiedAt)
    }

    /// iCloud compares dates. A second edit of the same rule must start from the
    /// date that the first one got.
    @MainActor
    func testTheFileGetsTheDateOfAHandEditOnlyForICloud() async throws {
        for iCloud in [false, true] {
            let store = makeSettingsStore()
            store.iCloudSyncEnabled = iCloud
            let rule = Rule(name: "before", matchType: .domain, pattern: "a.example",
                            targetBundleId: "com.example.browser", targetAppName: "Browser")
            store.saveRules([rule])
            try FileManager.default.createDirectory(
                at: configDirectory, withIntermediateDirectories: true)
            let path = configDirectory.appendingPathComponent("\(iCloud).json")
            store.configFilePath = path.path
            let manager = makeConfigFileManager(settingsStore: store)
            manager.start()

            var edited = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
            let index = try XCTUnwrap(edited.rules.firstIndex { $0.id == rule.id })
            edited.rules[index].name = "after"
            let text = try JSONEncoder().encode(edited)
            try text.write(to: path)
            for _ in 1...100 where store.loadRules().first(where: { $0.id == rule.id })?.name != "after" {
                try await Task.sleep(for: .milliseconds(20))
            }

            let stored = try XCTUnwrap(store.loadRules().first { $0.id == rule.id })
            XCTAssertNotNil(stored.lastModifiedAt)
            // An editor that has the file open sees no other change.
            let file = try Data(contentsOf: path)
            guard iCloud else { XCTAssertEqual(file, text); continue }
            XCTAssertEqual(
                try JSONDecoder().decode(SettingsExport.self, from: file)
                    .rules.first { $0.id == rule.id },
                stored)
        }
    }

    /// An editor that has the file open saves the old date again.
    @MainActor
    func testEachHandEditFromTheSameEditorWindowGetsALaterDate() throws {
        let store = makeSettingsStore()
        let old = Date(timeIntervalSince1970: 100)
        let rule = Rule(name: "before", matchType: .domain, pattern: "a.example",
                        targetBundleId: "com.example.browser", targetAppName: "Browser",
                        lastModifiedAt: old)
        store.saveRules([rule])
        var file = try JSONDecoder().decode(
            SettingsExport.self, from: store.exportConfigMirrorJSON())
        let index = try XCTUnwrap(file.rules.firstIndex { $0.id == rule.id })
        func save(_ name: String, gives expected: String? = nil) throws -> Date {
            file.rules[index].name = name
            file.soundEffects.toggle()
            try store.importConfigMirrorJSON(try JSONEncoder().encode(file), isEdit: true)
            let stored = try XCTUnwrap(store.loadRules().first { $0.id == rule.id })
            XCTAssertEqual(stored.name, expected ?? name)
            return try XCTUnwrap(stored.lastModifiedAt)
        }

        let first = try save("one")
        XCTAssertGreaterThan(first, old)
        let second = try save("two")
        XCTAssertGreaterThan(second, first)
        // The user changed something else.
        XCTAssertEqual(try save("two"), second)
        // The same, after iCloud brought a newer state.
        var newer = rule
        newer.name = "newer"
        newer.lastModifiedAt = Date()
        store.saveRules([newer])
        XCTAssertEqual(try save("two", gives: "newer"), newer.lastModifiedAt)
        // The last edit counts, also when it repeats an earlier one.
        _ = try save("newer")
        XCTAssertGreaterThan(try save("two"), newer.lastModifiedAt!)
        // The file can also bring an older state from another Mac.
        file.rules[index].lastModifiedAt = Date(timeIntervalSince1970: 50)
        XCTAssertEqual(try save("other Mac"), Date(timeIntervalSince1970: 50))
    }

    /// `null` is not an empty list.
    @MainActor
    func testNullInAHandEditErasesNothing() throws {
        let store = makeSettingsStore()
        store.saveRules([Rule(name: "mine", matchType: .domain, pattern: "a.example",
                              targetBundleId: "com.example.browser", targetAppName: "Browser")])
        let path = configDirectory.appendingPathComponent("config.json")
        makeConfigFileManager(settingsStore: store).start()
        var json = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(contentsOf: path)) as? [String: Any])
        json["rules"] = NSNull()
        let edited = try JSONSerialization.data(withJSONObject: json)
        try edited.write(to: path)

        let manager = makeConfigFileManager(settingsStore: store)
        manager.start()
        manager.writeConfig()

        XCTAssertTrue(store.loadRules().contains { $0.name == "mine" })
        XCTAssertEqual(try Data(contentsOf: path), edited)
    }

    @MainActor
    func testABuiltInRuleSwitchedOffInTheFileStaysOff() throws {
        let store = makeSettingsStore()
        let path = configDirectory.appendingPathComponent("config.json")
        makeConfigFileManager(settingsStore: store).start()
        var edited = try JSONDecoder().decode(SettingsExport.self, from: Data(contentsOf: path))
        let id = BuiltInRules.all[0].id
        edited.rules[try XCTUnwrap(edited.rules.firstIndex { $0.id == id })].enabled = false
        try JSONEncoder().encode(edited).write(to: path)

        let engine = RuleEngine(settingsStore: store)
        makeConfigFileManager(settingsStore: store, onImport: { engine.reloadRules() }).start()

        XCTAssertEqual(engine.rules.first { $0.id == id }?.enabled, false)
        XCTAssertEqual(RuleEngine(settingsStore: store).rules.first { $0.id == id }?.enabled, false)

        // A hand-kept file, made from an export with installation dates, that
        // this Mac uses for the first time.
        engine.toggleRule(id)
        edited.browsers = [BrowserEntry(
            bundleIdentifier: "com.example.browser", displayName: "Example", lastSeenAt: Date())]
        let ownPath = configDirectory.appendingPathComponent("own.json")
        try JSONEncoder().encode(edited).write(to: ownPath)
        store.configFilePath = ownPath.path
        makeConfigFileManager(settingsStore: store, onImport: { engine.reloadRules() }).start()
        XCTAssertEqual(engine.rules.first { $0.id == id }?.enabled, false)
    }

    /// A config file can be older than the cloud copy. Importing it at launch
    /// must not let the first push erase what the file lacks.
    @MainActor
    func testFirstPushMergesCloudRecordsAgainAfterTheFileImport() async throws {
        let cloud = MemoryCloudStore()
        let rule = Rule(name: "cloud only", matchType: .domain, pattern: "a.example",
                        targetBundleId: "com.example.browser", targetAppName: "Browser")
        cloud.values["sync_browsers"] = try JSONEncoder().encode([ICloudBrowserSyncRecord]())
        cloud.values["sync_rules"] = try JSONEncoder().encode([ICloudRuleSyncRecord(rule: rule)])
        let store = makeSettingsStore()
        store.iCloudSyncEnabled = true
        let manager = ICloudSyncManager(settingsStore: store, kvStore: cloud)
        defer { manager.stopSync() }
        manager.startSync()
        // The import of a stale file drops the rule and changes a preference.
        store.saveRules([])
        store.verticalThreshold = 12

        try await Task.sleep(for: .seconds(3.6))

        let pushed = try JSONDecoder().decode(
            [ICloudRuleSyncRecord].self, from: XCTUnwrap(cloud.data(forKey: "sync_rules")))
        XCTAssertEqual(pushed.map(\.rule.name), ["cloud only"])
        // Preferences are not merged again, so the newer local value goes out.
        XCTAssertEqual(cloud.values["sync_verticalThreshold"] as? Int, 12)
    }

    @MainActor
    func testResetThenSyncDoesNotPushTheResetStateOverTheCloud() async throws {
        let cloud = MemoryCloudStore()
        let rule = Rule(name: "cloud only", matchType: .domain, pattern: "a.example",
                        targetBundleId: "com.example.browser", targetAppName: "Browser")
        cloud.values["sync_browsers"] = try JSONEncoder().encode([ICloudBrowserSyncRecord]())
        cloud.values["sync_rules"] = try JSONEncoder().encode([ICloudRuleSyncRecord(rule: rule)])
        cloud.values["sync_soundEffects"] = true
        let store = makeSettingsStore()
        store.resetToDefaults()
        let manager = ICloudSyncManager(settingsStore: store, kvStore: cloud)
        defer { manager.stopSync() }
        store.iCloudSyncEnabled = true
        manager.startSync()

        try await Task.sleep(for: .seconds(3.6))

        let pushed = try JSONDecoder().decode(
            [ICloudRuleSyncRecord].self, from: XCTUnwrap(cloud.data(forKey: "sync_rules")))
        XCTAssertEqual(pushed.map(\.rule.name), ["cloud only"])
        XCTAssertEqual(cloud.values["sync_soundEffects"] as? Bool, true)
    }

    @MainActor
    func testOnlyUserChangesAreStamped() {
        let store = makeSettingsStore()
        store.saveEmailClients([])
        store.savePhoneClients([])
        store.saveBrowsers([BrowserEntry(
            bundleIdentifier: "org.mozilla.firefox", displayName: "Firefox",
            profileId: "default-release", profileName: "default-release")])
        let manager = BrowserManager(settingsStore: store)
        // The launch cleanup of a default profile is not a user change.
        XCTAssertNil(manager.browsers[0].profileId)
        XCTAssertNil(manager.browsers[0].lastModifiedAt)

        // Neither is detection.
        manager.handleAppInstalled(
            bundleId: "com.apple.Safari", appURL: URL(fileURLWithPath: "/Applications/Safari.app"))
        XCTAssertNil(manager.browsers[1].lastModifiedAt)

        manager.addBrowser(BrowserEntry(bundleIdentifier: "com.example.added", displayName: "Added"))
        XCTAssertNotNil(manager.browsers[2].lastModifiedAt)

        var rewrites = PipelineTab.rewriteRulesByAdding(
            URLRewriteRule(name: "one", matchPattern: "a", replacement: "b"), to: [])
        XCTAssertNotNil(rewrites[0].lastModifiedAt)
        rewrites.append(URLRewriteRule(name: "two", matchPattern: "c", replacement: "d"))
        let moved = PipelineRewriteDropDelegate.moving(rewrites[1].id, onto: rewrites[0].id, in: rewrites)
        XCTAssertEqual(moved?.map(\.name), ["two", "one"])
        XCTAssertEqual(moved?.map(\.lastModifiedAt), [nil, rewrites[0].lastModifiedAt])
    }

    /// Re-detect saves the new list over the old one, which must not count as
    /// the user removing what is missing from it.
    @MainActor
    func testRedetectForgetsRemovedBrowsers() {
        let store = makeSettingsStore()
        store.saveEmailClients([])
        store.savePhoneClients([])
        store.saveBrowsers([BrowserEntry(bundleIdentifier: "com.example.gone", displayName: "Gone")])
        let manager = BrowserManager(settingsStore: store)

        manager.redetect()

        XCTAssertTrue(store.removedBrowserBundleIds.isEmpty)
    }
}
