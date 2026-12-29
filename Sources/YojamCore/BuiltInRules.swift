import Foundation

public enum BuiltInRules {
    // UUIDs of removed built-in rules, used by loadRules() to drop stale saved copies
    public static let removedIds: Set<UUID> = [
        UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000a")!, // Google Maps
        UUID(uuidString: "550e8400-e29b-41d4-a716-446655440019")!, // Google Maps (Short)
        UUID(uuidString: "550e8400-e29b-41d4-a716-446655440014")!, // YouTube
        UUID(uuidString: "550e8400-e29b-41d4-a716-446655440015")!, // YouTube Short
    ]

    /// One-shot bundle-id corrections for built-ins that shipped with the wrong
    /// targetBundleId. loadRules() rewrites any saved rule whose UUID matches
    /// and whose saved targetBundleId equals `from`, replacing it with the
    /// current canonical built-in (which also re-enables it — autoDisable
    /// would have flipped it off because the wrong id wasn't installable).
    public static let bundleIdCorrections: [UUID: String] = [
        // Linear shipped as "com.linear.Linear" but the actual app's
        // CFBundleIdentifier is "com.linear".
        UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000e")!: "com.linear.Linear",
    ]

    /// zoom.us and its subdomains, anchored so that lookalike hosts miss.
    private static let zoomHost = #"^https?://([a-z0-9-]+\.)*zoom\.us(:[0-9]+)?"#

    /// Patterns that built-ins shipped with and that matched too much. A saved
    /// rule that still has one takes the current pattern; other edits stay.
    /// Remove once no saved rules or sync clients predate the change.
    private static let replacedPatterns: [UUID: String] = [
        UUID(uuidString: "550e8400-e29b-41d4-a716-446655440001")!: "zoom.us/j/",
        UUID(uuidString: "550e8400-e29b-41d4-a716-446655440002")!: "zoom.us/my/",
    ]

    private static let figmaHost = #"^https?://([a-z0-9-]+\.)*figma\.com(:[0-9]+)?"#

    public static let all: [Rule] = [
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440001")!,
             name: "Zoom Meetings", matchType: .regex, pattern: zoomHost + "/j/",
             targetBundleId: "us.zoom.xos", targetAppName: "Zoom",
             isBuiltIn: true, priority: 100),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440002")!,
             name: "Zoom Personal", matchType: .regex, pattern: zoomHost + "/my/",
             targetBundleId: "us.zoom.xos", targetAppName: "Zoom",
             isBuiltIn: true, priority: 101),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440020")!,
             name: "Zoom Webinars", matchType: .regex, pattern: zoomHost + "/w/",
             targetBundleId: "us.zoom.xos", targetAppName: "Zoom",
             isBuiltIn: true, priority: 129),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440003")!,
             name: "Telegram", matchType: .domain, pattern: "t.me",
             targetBundleId: "ru.keepcoder.Telegram", targetAppName: "Telegram",
             isBuiltIn: true, priority: 102),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440004")!,
             name: "Slack", matchType: .urlContains, pattern: "slack.com/archives/",
             targetBundleId: "com.tinyspeck.slackmacgap", targetAppName: "Slack",
             isBuiltIn: true, priority: 103),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440005")!,
             name: "Discord", matchType: .urlContains, pattern: "discord.com/channels/",
             targetBundleId: "com.hnc.Discord", targetAppName: "Discord",
             isBuiltIn: true, priority: 104),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001b")!,
             name: "Discord Invite", matchType: .urlContains, pattern: "discord.com/invite/",
             targetBundleId: "com.hnc.Discord", targetAppName: "Discord",
             isBuiltIn: true, priority: 126),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001c")!,
             name: "Discord Invite (discord.gg)", matchType: .domainSuffix, pattern: "discord.gg",
             targetBundleId: "com.hnc.Discord", targetAppName: "Discord",
             isBuiltIn: true, priority: 127),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440006")!,
             name: "Spotify", matchType: .domainSuffix, pattern: "open.spotify.com",
             targetBundleId: "com.spotify.client", targetAppName: "Spotify",
             isBuiltIn: true, priority: 105),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440007")!,
             name: "Apple Music", matchType: .domainSuffix, pattern: "music.apple.com",
             targetBundleId: "com.apple.Music", targetAppName: "Music",
             isBuiltIn: true, priority: 106),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440008")!,
             name: "FaceTime", matchType: .domainSuffix, pattern: "facetime.apple.com",
             targetBundleId: "com.apple.FaceTime", targetAppName: "FaceTime",
             isBuiltIn: true, priority: 107),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440009")!,
             name: "Apple Maps", matchType: .domainSuffix, pattern: "maps.apple.com",
             targetBundleId: "com.apple.Maps", targetAppName: "Maps",
             isBuiltIn: true, priority: 108),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000b")!,
             name: "Microsoft Teams", matchType: .domainSuffix, pattern: "teams.microsoft.com",
             targetBundleId: "com.microsoft.teams2", targetAppName: "Teams",
             isBuiltIn: true, priority: 111),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000c")!,
             name: "Figma (File)", matchType: .urlContains, pattern: "figma.com/file/",
             targetBundleId: "com.figma.Desktop", targetAppName: "Figma",
             isBuiltIn: true, priority: 112),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000d")!,
             name: "Figma (Design)", matchType: .urlContains, pattern: "figma.com/design/",
             targetBundleId: "com.figma.Desktop", targetAppName: "Figma",
             isBuiltIn: true, priority: 113),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001d")!,
             name: "Figma (FigJam)", matchType: .regex, pattern: figmaHost + "/board/",
             targetBundleId: "com.figma.Desktop", targetAppName: "Figma",
             isBuiltIn: true, priority: 121),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001e")!,
             name: "Figma (Slides)", matchType: .regex, pattern: figmaHost + "/slides/",
             targetBundleId: "com.figma.Desktop", targetAppName: "Figma",
             isBuiltIn: true, priority: 122),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000e")!,
             name: "Linear", matchType: .domainSuffix, pattern: "linear.app",
             targetBundleId: "com.linear", targetAppName: "Linear",
             isBuiltIn: true, priority: 114),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544000f")!,
             name: "Notion", matchType: .domainSuffix, pattern: "notion.so",
             targetBundleId: "notion.id", targetAppName: "Notion",
             isBuiltIn: true, priority: 115),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001a")!,
             name: "Notion (app.notion.com)", matchType: .domainSuffix, pattern: "app.notion.com",
             targetBundleId: "notion.id", targetAppName: "Notion",
             isBuiltIn: true, priority: 116),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440010")!,
             name: "WhatsApp (wa.me)", matchType: .domain, pattern: "wa.me",
             targetBundleId: "net.whatsapp.WhatsApp", targetAppName: "WhatsApp",
             isBuiltIn: true, priority: 117),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440011")!,
             name: "WhatsApp (API)", matchType: .domainSuffix, pattern: "api.whatsapp.com",
             targetBundleId: "net.whatsapp.WhatsApp", targetAppName: "WhatsApp",
             isBuiltIn: true, priority: 118),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-44665544001f")!,
             name: "WhatsApp (group invite)", matchType: .domain, pattern: "chat.whatsapp.com",
             targetBundleId: "net.whatsapp.WhatsApp", targetAppName: "WhatsApp",
             isBuiltIn: true, priority: 128),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440012")!,
             name: "Signal", matchType: .domain, pattern: "signal.me",
             targetBundleId: "org.whispersystems.signal-desktop", targetAppName: "Signal",
             isBuiltIn: true, priority: 119),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440013")!,
             name: "Signal Group", matchType: .domain, pattern: "signal.group",
             targetBundleId: "org.whispersystems.signal-desktop", targetAppName: "Signal",
             isBuiltIn: true, priority: 120),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440016")!,
             name: "App Store", matchType: .domainSuffix, pattern: "apps.apple.com",
             targetBundleId: "com.apple.AppStore", targetAppName: "App Store",
             isBuiltIn: true, priority: 123),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440017")!,
             name: "TestFlight", matchType: .domainSuffix, pattern: "testflight.apple.com",
             targetBundleId: "com.apple.TestFlight", targetAppName: "TestFlight",
             isBuiltIn: true, priority: 124),
        Rule(id: UUID(uuidString: "550e8400-e29b-41d4-a716-446655440018")!,
             name: "Podcasts", matchType: .domainSuffix, pattern: "podcasts.apple.com",
             targetBundleId: "com.apple.podcasts", targetAppName: "Podcasts",
             isBuiltIn: true, priority: 125),
    ]

    /// The rules in effect, given what is stored. `saved` is nil when no rules
    /// were ever saved or they cannot be read.
    public static func merged(saved: [Rule]?, deletedIds: Set<UUID>) -> [Rule] {
        let canonical = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        var merged: [Rule] = []
        var seenIds = Set<UUID>()
        // Drop built-ins that are tombstoned (either baked-in removedIds or user-deleted).
        for rule in saved ?? [] {
            if rule.isBuiltIn && (removedIds.contains(rule.id) || deletedIds.contains(rule.id)) {
                continue
            }
            seenIds.insert(rule.id)
            // One-shot fix for built-ins that shipped with the wrong bundle id.
            // Replace with the current canonical built-in so the rule targets
            // the right app and gets re-enabled.
            if rule.isBuiltIn,
               let badBundleId = bundleIdCorrections[rule.id],
               rule.targetBundleId == badBundleId,
               let replacement = canonical[rule.id] {
                merged.append(replacement)
                continue
            }
            var current = rule
            if rule.isBuiltIn,
               rule.matchType == .urlContains,
               rule.pattern == replacedPatterns[rule.id],
               let replacement = canonical[rule.id] {
                current.matchType = replacement.matchType
                current.pattern = replacement.pattern
            }
            merged.append(current)
        }
        // Append brand-new built-in rules the user hasn't seen yet and hasn't deleted.
        // Rules saved by an older version come first, so that an update takes no
        // link away from them.
        var added = all.filter { !seenIds.contains($0.id) && !deletedIds.contains($0.id) }
        let hadBuiltIns = !deletedIds.isEmpty || merged.contains(where: \.isBuiltIn)
        if hadBuiltIns, let last = merged.map(\.priority).max() {
            for index in added.indices {
                let (next, overflow) = last.addingReportingOverflow(1 + index)
                added[index].priority = max(added[index].priority, overflow ? .max : next)
            }
        }
        return merged + added
    }
}
