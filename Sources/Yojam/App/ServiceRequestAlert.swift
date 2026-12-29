import AppKit

/// Says why "Open in Yojam" in the Services menu opened nothing.
@MainActor
enum ServiceRequestAlert {
    private static var isOpen = false

    /// - Parameter browser: The browser that sent only text, if one did.
    static func show(browser: NSRunningApplication?) {
        // An alert that opens from a task blocks the main actor, and no link
        // would route until the user closes it.
        RunLoop.main.perform {
            MainActor.assumeIsolated { run(browser: browser) }
        }
    }

    private static func run(browser: NSRunningApplication?) {
        guard !isOpen else { return }
        isOpen = true
        defer { isOpen = false }

        let alert = NSAlert()
        let needsAccess = browser != nil && !DisplayManager.isAXTrusted
        if needsAccess {
            alert.messageText = "\(browser?.localizedName ?? "The browser") did not send a web address"
            alert.informativeText = "It sends only the text of a link. Yojam can read the address "
                + "itself if you allow it under Privacy & Security > Accessibility.\n\n"
                + "\u{201C}Open Link in Yojam\u{201D} from the Yojam extension does not need this access."
            alert.addButton(withTitle: "Continue")
            alert.addButton(withTitle: "Cancel")
        } else {
            alert.messageText = "The selection has no web address"
            alert.informativeText = "Select a link, or text that contains a web address, then try again."
        }
        NSApp.activate()
        if alert.runModal() == .alertFirstButtonReturn, needsAccess {
            DisplayManager.promptForAXPermission()
        }
    }
}
