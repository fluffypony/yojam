import AppKit
import ApplicationServices
import CoreGraphics

/// Lightweight wrapper for enumerating macOS displays and moving windows
/// across them. Used by per-display rule targeting.
enum DisplayManager {

    struct DisplayInfo: Identifiable, Hashable {
        let id: String    // persistent UUID from CGDisplayCreateUUIDFromDisplayID
        let name: String
        let frame: CGRect
    }

    /// Returns all active displays with a stable UUID identifier.
    static func availableDisplays() -> [DisplayInfo] {
        NSScreen.screens.enumerated().map { idx, screen in
            let displayId = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")]
                as? CGDirectDisplayID ?? 0
            let uuid: String
            if let cf = CGDisplayCreateUUIDFromDisplayID(displayId) {
                uuid = CFUUIDCreateString(nil, cf.takeRetainedValue()) as String
            } else {
                uuid = String(displayId)
            }
            return DisplayInfo(
                id: uuid,
                name: "\(idx + 1): \(screen.localizedName)",
                frame: screen.frame)
        }
    }

    /// Moves the browser's front window to a display. Waits for the window,
    /// because the browser can still be starting. Needs Accessibility access.
    /// - Returns: Whether the window moved.
    static func moveFrontWindow(ofBundleId bundleId: String, toDisplayUUID uuid: String) async -> Bool {
        guard isAXTrusted, var origin = windowOrigin(onDisplayUUID: uuid),
              let position = AXValueCreate(.cgPoint, &origin) else { return false }
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(500))
            guard let window = frontWindow(ofBundleId: bundleId) else { continue }
            return AXUIElementSetAttributeValue(
                window, kAXPositionAttribute as CFString, position) == .success
        }
        return false
    }

    /// Accessibility measures positions from the top left corner of the main
    /// display, as Core Graphics does. `NSScreen` measures from the bottom.
    static func windowOrigin(onDisplayUUID uuid: String) -> CGPoint? {
        guard let uuid = CFUUIDCreateFromString(nil, uuid as CFString) else { return nil }
        let display = CGDisplayGetDisplayIDFromUUID(uuid)
        guard display != kCGNullDirectDisplay else { return nil }
        return CGDisplayBounds(display).offsetBy(dx: 40, dy: 40).origin
    }

    private static func frontWindow(ofBundleId bundleId: String) -> AXUIElement? {
        guard let app = NSRunningApplication.runningApplications(
            withBundleIdentifier: bundleId).first else { return nil }
        var windows: CFTypeRef?
        AXUIElementCopyAttributeValue(
            AXUIElementCreateApplication(app.processIdentifier),
            kAXWindowsAttribute as CFString, &windows)
        return (windows as? [AXUIElement])?.first
    }

    /// Whether the AX permission is currently granted (no prompt).
    static var isAXTrusted: Bool {
        AXIsProcessTrusted()
    }

    /// Trigger the AX permission prompt if not already granted.
    static func promptForAXPermission() {
        let key = "AXTrustedCheckOptionPrompt"
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
