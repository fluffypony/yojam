import Foundation
import YojamCore

@MainActor
final class RoutingSuggestionEngine: ObservableObject {
    @Published private var domainPreferences: [String: [String: Int]] = [:]
    private let minimumConfidence = 3
    private let sharedDefaults: UserDefaults
    private let onPersistedChange: @MainActor () -> Void
    // P4: Debounce UserDefaults writes to avoid per-click I/O
    private let saveDebouncer: Debouncer

    init(
        sharedDefaults: UserDefaults = SharedRoutingStore().defaults,
        saveDelay: TimeInterval = 2.0,
        onPersistedChange: @escaping @MainActor () -> Void = {}
    ) {
        self.onPersistedChange = onPersistedChange
        self.sharedDefaults = sharedDefaults
        self.saveDebouncer = Debouncer(delay: saveDelay)
        reloadFromDefaults()
    }

    // Uses entry ID (UUID string) to distinguish profiles (§13.1)
    func recordChoice(domain: String, entryId: String) {
        var prefs = domainPreferences[domain, default: [:]]
        prefs[entryId, default: 0] += 1
        domainPreferences[domain] = prefs
        // §37: Cap unbounded growth
        if domainPreferences.count > 1000 {
            let sorted = domainPreferences.sorted { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }
            domainPreferences = Dictionary(uniqueKeysWithValues: sorted.prefix(800).map { ($0.key, $0.value) })
        }
        debouncedSave()
    }

    func suggestion(for domain: String) -> String? {
        guard let prefs = domainPreferences[domain] else { return nil }
        let total = prefs.values.reduce(0, +)
        guard total >= minimumConfidence else { return nil }
        if let (entryId, count) = prefs.max(by: { $0.value < $1.value }),
           Double(count) / Double(total) > 0.7 {
            return entryId
        }
        return nil
    }

    /// Returns a flat domain → entryId mapping of all confident suggestions,
    /// for use in `RoutingConfiguration`.
    func allSuggestions() -> [String: String] {
        var result: [String: String] = [:]
        for (domain, prefs) in domainPreferences {
            let total = prefs.values.reduce(0, +)
            guard total >= minimumConfidence else { continue }
            if let (entryId, count) = prefs.max(by: { $0.value < $1.value }),
               Double(count) / Double(total) > 0.7 {
                result[domain] = entryId
            }
        }
        return result
    }

    // MARK: - Management accessors

    /// All domains and their per-entry hit counts, sorted by domain for stable UI.
    func allDomainPreferences() -> [(domain: String, entries: [(entryId: String, count: Int)])] {
        domainPreferences
            .map { (domain, prefs) in
                let sorted = prefs.map { ($0.key, $0.value) }.sorted { $0.1 > $1.1 }
                return (domain: domain,
                        entries: sorted.map { (entryId: $0.0, count: $0.1) })
            }
            .sorted { $0.domain < $1.domain }
    }

    func removePreference(for domain: String) {
        domainPreferences.removeValue(forKey: domain)
        save()
    }

    /// Promote a learned preference to an explicit Rule. Caller is responsible
    /// for resolving the entryId → display name and inserting via RuleEngine.
    func makeRuleTemplate(domain: String, entryId: String, targetBundleId: String, targetAppName: String) -> Rule {
        Rule(
            name: "Learned: \(domain)",
            matchType: .domain,
            pattern: domain,
            targetBundleId: targetBundleId,
            targetAppName: targetAppName,
            targetBrowserEntryId: UUID(uuidString: entryId),
            isBuiltIn: false,
            priority: 50,
            metadata: ["source": "learnedPreference"])
    }

    func clearAll() { domainPreferences = [:]; save() }

    /// Refresh after an imported settings file replaces the shared defaults.
    /// Cancel first so an older local choice cannot overwrite the import when
    /// its delayed save fires.
    func reloadFromDefaults() {
        saveDebouncer.cancel()
        guard let data = sharedDefaults.data(
            forKey: SharedRoutingStore.Keys.learnedDomainPreferences),
              let decoded = try? JSONDecoder().decode(
                [String: [String: Int]].self, from: data) else {
            domainPreferences = [:]
            return
        }
        domainPreferences = decoded
    }

    private func debouncedSave() {
        saveDebouncer.debounce { [weak self] in self?.save() }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(domainPreferences) {
            guard sharedDefaults.data(
                forKey: SharedRoutingStore.Keys.learnedDomainPreferences
            ) != data else { return }
            sharedDefaults.set(data, forKey: SharedRoutingStore.Keys.learnedDomainPreferences)
            onPersistedChange()
        }
    }
}
