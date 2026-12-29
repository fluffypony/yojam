import Foundation
import YojamCore

struct PipelineNode: Equatable {
    let label: String
    var icon: String? = nil
    var isActive: Bool = false
    var isFinal: Bool = false
    var isArrow: Bool = false

    static var arrow: PipelineNode {
        PipelineNode(label: "", isArrow: true)
    }
}

/// What the URL tester shows: the decision `RoutingService` makes for a typed
/// link, plus the steps that changed the URL on the way.
struct URLTesterResult {
    let steps: [PipelineNode]
    let summary: String?

    var nodes: [PipelineNode] {
        Array(steps.flatMap { [PipelineNode.arrow, $0] }.dropFirst())
    }

    static func run(
        input: String,
        sourceAppBundleId: String?,
        configuration: RoutingConfiguration
    ) -> URLTesterResult {
        var text = input
        // Don't prepend https:// to mailto, tel or file links.
        if !text.contains("://") && !text.hasPrefix("mailto:")
            && !text.hasPrefix("tel:") && !text.hasPrefix("file:") {
            text = "https://" + text
        }
        guard let url = URL(string: text) else {
            return URLTesterResult(steps: [PipelineNode(label: "Invalid URL")], summary: nil)
        }
        let request = IncomingLinkRequest(
            url: url, sourceAppBundleId: sourceAppBundleId, origin: .defaultHandler)

        var steps = [PipelineNode(label: "Input URL")]

        // The router's own global processing, observed by asking it to route
        // with nothing to route to.
        let rewritten = globallyProcessed(request, configuration, stripping: false)
        if rewritten != url {
            steps.append(PipelineNode(label: "Rewrite", icon: "arrow.2.squarepath", isActive: true))
        }
        let processed = globallyProcessed(
            request, configuration, stripping: configuration.globalUTMStrippingEnabled)
        let didStrip = processed != rewritten
        if configuration.isEnabled && configuration.globalUTMStrippingEnabled {
            steps.append(PipelineNode(label: "Strip Trackers", icon: "xmark.rectangle", isActive: didStrip))
        }

        var summary: String
        switch RoutingService.decide(request: request, configuration: configuration) {
        case .openDirect(let browser, let finalURL, let privateWindow, let reason, let rule):
            let name = browser.fullDisplayName
            let opensPrivately = AppDelegate.effectivePrivateWindow(
                exactFinickyAction: rule?.metadata?["finickyExactBrowserAction"] == "true",
                rulePrivateWindow: rule?.ruleOpenInPrivateWindow,
                routedPrivateWindow: privateWindow,
                forcePrivateWindow: false)
            summary = "This link would open in \(name)\(opensPrivately ? " in a private window" : "")"
            summary += didStrip ? " after tracker stripping." : "."
            if let rule {
                steps.append(PipelineNode(label: "Match: \(finalURL.host ?? "")", icon: "globe", isActive: true))
                let match = RuleMatcher.evaluate(
                    url: processed, against: rule, sourceApp: sourceAppBundleId,
                    machineIdentifier: configuration.currentMachineIdentifier)
                summary += " Matched rule: \(rule.name) via \(rule.matchType.displayName). \(match.explanation)"
            } else {
                steps.append(PipelineNode(label: "No rule", icon: "questionmark.circle"))
                summary += " No rule matched. \(reason)."
            }
            if finalURL != processed {
                steps.append(PipelineNode(label: "Clean URL", icon: "arrow.2.squarepath", isActive: true))
            }
            // Some apps only navigate when handed their own URL scheme.
            let launchURL = DeepLinkTranslator.translate(
                finalURL, targetBundleId: browser.bundleIdentifier)
            if launchURL != finalURL {
                steps.append(PipelineNode(label: "App link", icon: "link", isActive: true))
                summary += " \(name) receives it as \(launchURL.absoluteString)."
            } else if finalURL != url {
                summary += " It receives \(finalURL.absoluteString)."
            }
            steps.append(PipelineNode(label: "Open in: \(name)", isFinal: true))

        case .showPicker(let entries, let index, _, _, let reason, let rule, _):
            steps.append(rule.map { PipelineNode(label: "Match: \($0.name)", icon: "globe", isActive: true) }
                ?? PipelineNode(label: "No match", icon: "questionmark.circle"))
            steps.append(PipelineNode(label: "Show picker", isFinal: true))
            let preselected = entries.indices.contains(index)
                ? " with \(entries[index].fullDisplayName) preselected" : ""
            let why = rule == nil ? "No rule matched." : reason ?? ""
            summary = "\(why) Yojam would show the picker\(preselected)."

        case .openSystemDefault:
            // AppDelegate opens these in the first usable browser in the list.
            let fallback = configuration.browsers.first?.fullDisplayName
            steps.append(PipelineNode(
                label: fallback.map { "Open in: \($0)" } ?? "No browser", isFinal: true))
            let why = !configuration.isEnabled ? "Yojam is paused."
                : configuration.activationMode == .holdShift
                    ? "No rule matched and Shift is not held."
                    : "No browser is available for the picker."
            summary = fallback.map { "\(why) This link would open in \($0), the first browser in your list." }
                ?? "\(why) No enabled browser is installed, so nothing would open."

        case .openSystemMailHandler:
            steps.append(PipelineNode(label: "System mail app", isFinal: true))
            summary = "This link would go to the system mail app."

        case .openSystemPhoneHandler:
            steps.append(PipelineNode(label: "System phone app", isFinal: true))
            summary = "This link would go to the system phone app."
        }

        if configuration.shortlinkResolutionEnabled,
           ShortlinkResolver.isConfiguredShortlinkURL(
            url, allowlist: configuration.shortlinkResolutionHosts,
            mode: configuration.shortlinkResolutionMode) {
            summary += " Real links from this host are expanded first; the tester does not fetch them."
        }
        return URLTesterResult(steps: steps, summary: summary)
    }

    /// The URL after global rewrites and, if `stripping`, tracker removal.
    private static func globallyProcessed(
        _ request: IncomingLinkRequest,
        _ configuration: RoutingConfiguration,
        stripping: Bool
    ) -> URL {
        let empty = RoutingConfiguration(
            browsers: [], emailClients: [], rules: [],
            globalRewriteRules: configuration.globalRewriteRules,
            utmStripParameters: configuration.utmStripParameters,
            globalUTMStrippingEnabled: stripping,
            activationMode: .always,
            defaultSelectionBehavior: .alwaysFirst,
            isEnabled: configuration.isEnabled,
            learnedDomainPreferences: [:],
            lastUsedBrowserId: nil, lastUsedEmailClientId: nil)
        switch RoutingService.decide(request: request, configuration: empty) {
        case .openSystemDefault(let url), .openSystemMailHandler(let url),
             .openSystemPhoneHandler(let url):
            return url
        case .openDirect(_, let url, _, _, _), .showPicker(_, _, let url, _, _, _, _):
            return url
        }
    }
}
