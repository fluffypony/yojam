import AppKit

@MainActor
final class WorkspaceObserver {
    private let reconciler: ChangeReconciler
    private var observers: [NSObjectProtocol] = []
    /// The app that was active before Yojam.
    private(set) var previousApp = NSWorkspace.shared.frontmostApplication
    // §54: Debounce rapid app launch notifications (e.g. at login)
    private let debouncer = Debouncer(delay: 1.0)

    init(reconciler: ChangeReconciler) { self.reconciler = reconciler }

    func startObserving() {
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                // §54: Debounce into a full reconcile to avoid flooding at login
                self?.debouncer.debounce {
                    self?.reconciler.reconcile()
                }
            }
        })
        observers.append(center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil, queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey]
                    as? NSRunningApplication, app != .current else { return }
            MainActor.assumeIsolated { self?.previousApp = app }
        })
    }

    func stopObserving() {
        for observer in observers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
