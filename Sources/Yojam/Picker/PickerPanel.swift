import AppKit
import SwiftUI
import YojamCore

@MainActor
final class PickerPanel: NSPanel {
    private var globalMonitor: Any?
    private var localMonitor: Any?
    private let onLeave: () -> Void
    private let onDismiss: () -> Void
    private var isDismissed = false
    private var shortcuts = ShortcutTracker()
    /// Limited, so that the picker cannot fight an app that also insists.
    private var focusAttemptsLeft = 5

    init(request: PickerRequest, queue: PickerQueue,
         settingsStore: SettingsStore,
         onSelect: @escaping (BrowserEntry) -> Void,
         onCopy: @escaping () -> Void,
         onLeave: @escaping () -> Void,
         onDismiss: @escaping () -> Void) {
        self.onLeave = onLeave
        self.onDismiss = onDismiss
        let entries = request.entries
        let preselectedIndex = request.preselectedIndex

        // Increment picker usage counter
        let usageCount = UserDefaults.standard.integer(forKey: "pickerUsageCount")
        UserDefaults.standard.set(usageCount + 1, forKey: "pickerUsageCount")

        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let metrics = PickerMetrics(
            layout: PickerMetrics.resolve(
                settingsStore.pickerLayout, count: entries.count,
                verticalThreshold: settingsStore.verticalThreshold,
                screenWidth: screen?.visibleFrame.width ?? .infinity),
            count: entries.count)

        // Resolve direction override. SwiftUI's LayoutDirection only handles
        // LTR/RTL horizontal mirroring, so vertical top/bottom is implemented
        // via manual array reversal.
        let shouldInvert: Bool
        switch settingsStore.pickerDirectionOverride {
        case .system:
            shouldInvert = NSApp.userInterfaceLayoutDirection == .rightToLeft
        case .ltr, .topToBottom:
            shouldInvert = false
        case .rtl, .bottomToTop:
            shouldInvert = true
        }
        let displayEntries: [BrowserEntry]
        let adjustedPreselection: Int
        if shouldInvert {
            displayEntries = Array(entries.reversed())
            adjustedPreselection = entries.count - 1 - preselectedIndex
        } else {
            displayEntries = entries
            adjustedPreselection = preselectedIndex
        }

        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: true)
        self.level = .floating
        self.isOpaque = false
        self.backgroundColor = .clear
        self.hasShadow = true
        self.hidesOnDeactivate = false
        self.isMovableByWindowBackground = false
        // Links still arrive while one of Yojam's own dialogs is open.
        self.worksWhenModal = true
        self.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary,
        ]

        let contentView = PickerContentView(
            url: request.url, entries: displayEntries,
            selectedIndex: adjustedPreselection,
            metrics: metrics,
            matchReason: request.matchReason,
            queue: queue,
            onSelect: { [weak self] entry in
                self?.dismissAnimated()
                if settingsStore.soundEffectsEnabled {
                    SoundPlayer.playSelection()
                }
                onSelect(entry)
            },
            onCopy: { [weak self] in
                self?.dismissAnimated()
                onCopy()
            },
            onDismiss: { [weak self] in self?.dismissAnimated() }
        )

        let visualEffect = NSVisualEffectView()
        visualEffect.material = .popover
        visualEffect.state = .active
        visualEffect.wantsLayer = true
        visualEffect.layer?.cornerRadius = 12
        visualEffect.layer?.masksToBounds = true
        if NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast {
            visualEffect.layer?.borderWidth = 1
            visualEffect.layer?.borderColor = NSColor.separatorColor.cgColor
        }

        let hosting = NSHostingView(rootView: contentView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        visualEffect.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.topAnchor.constraint(
                equalTo: visualEffect.topAnchor),
            hosting.bottomAnchor.constraint(
                equalTo: visualEffect.bottomAnchor),
            hosting.leadingAnchor.constraint(
                equalTo: visualEffect.leadingAnchor),
            hosting.trailingAnchor.constraint(
                equalTo: visualEffect.trailingAnchor),
        ])
        self.contentView = visualEffect

        let size = hosting.fittingSize
        self.setContentSize(size)

        // The view measures from the top, the window from the bottom.
        let preselected = metrics.center(ofPreselected: adjustedPreselection)
        self.cursorTarget = NSPoint(x: preselected.x, y: size.height - preselected.y)
    }

    private var cursorTarget: NSPoint = .zero

    func showAtCursor() {
        let origin = ScreenEdgeDetector.calculateOrigin(
            pickerSize: frame.size, cursorTarget: cursorTarget)
        setFrameOrigin(origin)

        // Stay in .accessory policy — NSApp.activate() works without
        // switching to .regular, so the picker never appears in Cmd+Tab.
        NSApp.activate()
        PickerAnimator.animateIn(panel: self)
        makeKey()

        globalMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            self?.leave()
        }

        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: .leftMouseDown
        ) { [weak self] event in
            if event.window != self {
                self?.leave()
            }
            return event
        }
    }

    // MARK: - Focus

    override func sendEvent(_ event: NSEvent) {
        if event.type == .flagsChanged {
            shortcuts.modifiersChanged(to: event.modifierFlags, at: event.timestamp)
        }
        super.sendEvent(event)
    }

    override func resignKey() {
        super.resignKey()
        guard !isDismissed else { return }
        if shortcuts.isInUse(at: ProcessInfo.processInfo.systemUptime) {
            leave()
        } else {
            // The app that sent the link quit, or a browser that Yojam opened
            // came to the front. The user has not chosen yet, so stay.
            Task { [weak self] in self?.takeFocusBack() }
        }
    }

    /// The user turned to something else, so the picker must not come back.
    private func leave() {
        guard !isDismissed else { return }
        onLeave()
        dismissAnimated()
    }

    private func takeFocusBack() {
        guard !isDismissed, !isKeyWindow, focusAttemptsLeft > 0 else { return }
        focusAttemptsLeft -= 1
        makeKey()
    }

    // §10: Shared cleanup to prevent event monitor leaks
    private func removeMonitors() {
        if let monitor = globalMonitor { NSEvent.removeMonitor(monitor); globalMonitor = nil }
        if let local = localMonitor { NSEvent.removeMonitor(local); localMonitor = nil }
    }

    override func close() {
        removeMonitors()
        let shouldNotify = !isDismissed
        isDismissed = true
        super.close()
        if shouldNotify { onDismiss() }
    }

    func dismissAnimated() {
        guard !isDismissed else { return }
        isDismissed = true
        removeMonitors()
        PickerAnimator.animateOut(panel: self) { [weak self] in
            guard let self else { return }
            self.onDismiss()
        }
    }

    override func keyDown(with event: NSEvent) {}

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Tells a shortcut that leaves the picker, such as Command-Tab, from a focus
/// change the user did not make. Such a shortcut starts with a modifier key,
/// and only that key press reaches the picker.
struct ShortcutTracker {
    private var isHeld = false
    private var releasedAt: TimeInterval?

    mutating func modifiersChanged(to flags: NSEvent.ModifierFlags, at time: TimeInterval) {
        if flags.isDisjoint(with: [.command, .control, .option, .function]) {
            // A key held since before the picker appeared does not count.
            if isHeld { releasedAt = time }
            isHeld = false
        } else {
            isHeld = true
        }
    }

    func isInUse(at time: TimeInterval) -> Bool {
        if isHeld { return true }
        guard let releasedAt else { return false }
        return time - releasedAt < 1
    }
}
