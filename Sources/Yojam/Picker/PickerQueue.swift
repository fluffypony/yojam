import Foundation
import YojamCore

/// A link for which the user chooses the browser.
struct PickerRequest {
    let link: IncomingLinkRequest
    let url: URL
    let entries: [BrowserEntry]
    let preselectedIndex: Int
    let isEmail: Bool
    let matchReason: String?
    let matchedRule: Rule?
    let bypassTransformations: Bool
    let authenticationSessionID: UUID?
    /// Equal for requests that open the same link.
    let deduplicationKey: String
}

/// The picker asks about one link at a time. Other links wait here.
@MainActor
final class PickerQueue: ObservableObject {
    private(set) var current: PickerRequest?
    @Published private(set) var waiting: [PickerRequest] = []

    /// Returns the request if the picker is free to show it.
    func add(_ request: PickerRequest) -> PickerRequest? {
        guard let current else {
            current = request
            return request
        }
        let key = request.deduplicationKey
        if key != current.deduplicationKey,
           !waiting.contains(where: { $0.deduplicationKey == key }) {
            waiting.append(request)
        }
        return nil
    }

    /// Call when the picker has closed. Returns the request to show next.
    func advance() -> PickerRequest? {
        current = waiting.isEmpty ? nil : waiting.removeFirst()
        return current
    }

    func removeWaiting() -> [PickerRequest] {
        defer { waiting = [] }
        return waiting
    }

    func cancel(authenticationSessionID id: UUID) {
        waiting.removeAll { $0.authenticationSessionID == id }
    }
}
