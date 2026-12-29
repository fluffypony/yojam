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

        // Resolve effective layout
        let layout = settingsStore.pickerLayout
        let resolvedLayout: PickerLayout
        if layout == .auto {
            var useVertical = entries.count > settingsStore.verticalThreshold
            if !useVertical {
                let horizontalWidth = CGFloat(entries.count) * 48 - 8 + 24
                let cursor = NSEvent.mouseLocation
                if let screen = NSScreen.screens.first(where: { $0.frame.contains(cursor) }) ?? NSScreen.main {
                    if horizontalWidth > screen.visibleFrame.width * 0.8 {
                        useVertical = true
                    }
                }
            }
            resolvedLayout = useVertical ? .bigVertical : .bigHorizontal
        } else {
            resolvedLayout = layout
        }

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
            layout: resolvedLayout,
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

        let size = Self.panelSize(for: resolvedLayout, entryCount: displayEntries.count)
        self.setContentSize(size)

        self.cursorTarget = Self.cursorTarget(
            for: resolvedLayout, panelSize: size,
            preselectedIndex: adjustedPreselection,
            entryCount: displayEntries.count)
    }

    private var cursorTarget: NSPoint = .zero

    // Footer: match reason badge + hint line + name + url + shortcut legend.
    // Bumped to 120 to accommodate all lines without clipping.
    private static let footerAllowance: CGFloat = 120

    // MARK: - Layout Metrics

    static func panelSize(for layout: PickerLayout, entryCount: Int) -> NSSize {
        let count = CGFloat(entryCount)
        let footer = footerAllowance
        switch layout {
        case .smallHorizontal:
            // number(14) + gap(2) + icon(36) + gap(4) + label(14) = 70
            return NSSize(
                width: max(count * 48 - 6 + 24, 280),
                height: 70 + footer)
        case .bigHorizontal:
            // number(14) + gap(2) + icon(56) + gap(4) + label(14) = 90
            return NSSize(
                width: count * 76 - 10 + 32,
                height: 90 + footer)
        case .smallVertical:
            // 30px row height + 1px spacing
            return NSSize(
                width: 260,
                height: min(count * 31 + footer, 440))
        case .bigVertical:
            // 48px row height + 2px spacing
            return NSSize(
                width: 240,
                height: min(count * 50 + footer, 540))
        case .auto:
            return NSSize(width: 260, height: 100)
        }
    }

    static func cursorTarget(
        for layout: PickerLayout, panelSize: NSSize,
        preselectedIndex: Int, entryCount: Int
    ) -> NSPoint {
        let idx = CGFloat(max(0, min(preselectedIndex, entryCount - 1)))
        switch layout {
        case .smallHorizontal:
            // 12(pad) + 14(number) + 2(gap) + 18(icon center) = 46 from top
            let yFromTop: CGFloat = 46
            return NSPoint(x: 12 + idx * 42 + 18, y: panelSize.height - yFromTop)
        case .bigHorizontal:
            // 12(pad) + 14(number) + 2(gap) + 28(icon center) = 56 from top
            let yFromTop: CGFloat = 56
            return NSPoint(x: 16 + idx * 76 + 33, y: panelSize.height - yFromTop)
        case .smallVertical:
            // 12(pad) + idx * 31(row stride) + 15(row center)
            let yFromTop = 12 + idx * 31 + 15
            return NSPoint(x: panelSize.width / 2, y: panelSize.height - yFromTop)
        case .bigVertical:
            // 12(pad) + idx * 50(row stride) + 25(row center)
            let yFromTop = 12 + idx * 50 + 25
            return NSPoint(x: panelSize.width / 2, y: panelSize.height - yFromTop)
        case .auto:
            return NSPoint(x: panelSize.width / 2, y: panelSize.height / 2)
        }
    }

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
