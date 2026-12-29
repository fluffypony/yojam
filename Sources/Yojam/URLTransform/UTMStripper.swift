import Foundation
import Combine
import YojamCore

@MainActor
final class UTMStripper {
    private let settingsStore: SettingsStore

    // §35: Cache the strip set to avoid rebuilding on every URL
    private var cachedStripSet: Set<String>?
    private var cancellable: AnyCancellable?

    init(settingsStore: SettingsStore) {
        self.settingsStore = settingsStore
        self.cancellable = settingsStore.$utmStripList.sink { [weak self] _ in
            self?.cachedStripSet = nil
        }
    }

    func strip(_ url: URL) -> URL {
        let parametersToStrip: Set<String>
        if let cached = cachedStripSet {
            parametersToStrip = cached
        } else {
            let built = Set(settingsStore.utmStripList.map { $0.lowercased() })
            cachedStripSet = built
            parametersToStrip = built
        }
        return URLTrackerStripper.strip(url, parameters: parametersToStrip)
    }
}
