import Foundation
import YojamCore

signal(SIGPIPE, SIG_IGN)

// MARK: - Native Messaging Protocol (length-prefixed JSON over stdio)

/// Reads a single length-prefixed JSON message from stdin.
func readMessage() -> HostRequest? {
    var lengthBytes = [UInt8](repeating: 0, count: 4)
    var totalRead = 0
    while totalRead < 4 {
        let n = lengthBytes.withUnsafeMutableBufferPointer { buf -> Int in
            fread(buf.baseAddress! + totalRead, 1, 4 - totalRead, stdin)
        }
        if n == 0 { return nil } // clean EOF or error
        totalRead += n
    }
    let length = UInt32(lengthBytes[0])
        | (UInt32(lengthBytes[1]) << 8)
        | (UInt32(lengthBytes[2]) << 16)
        | (UInt32(lengthBytes[3]) << 24)
    guard length > 0, length < 1_048_576 else { return nil }

    var buffer = [UInt8](repeating: 0, count: Int(length))
    var bodyRead = 0
    while bodyRead < Int(length) {
        let n = buffer.withUnsafeMutableBufferPointer { buf -> Int in
            fread(buf.baseAddress! + bodyRead, 1, Int(length) - bodyRead, stdin)
        }
        if n == 0 { return nil }
        bodyRead += n
    }
    let data = Data(buffer)
    return try? JSONDecoder().decode(HostRequest.self, from: data)
}

/// Writes a length-prefixed JSON message to stdout.
/// Has a hardcoded fallback when encoding fails so the extension never hangs.
func writeMessage(_ response: HostResponse) {
    let data: Data
    if let encoded = try? JSONEncoder().encode(response) {
        data = encoded
    } else {
        // Hardcoded fallback when encoding fails
        data = Data(#"{"ok":false,"error":"encode_failed"}"#.utf8)
    }
    var length = UInt32(data.count)
    let lengthBytes = withUnsafeBytes(of: &length) { Array($0) }
    fwrite(lengthBytes, 1, 4, stdout)
    _ = data.withUnsafeBytes { ptr in
        fwrite(ptr.baseAddress, 1, data.count, stdout)
    }
    fflush(stdout)
}

/// Validate that source is a trusted sentinel, else fall back to chromeExtension.
func validatedSource(_ raw: String?) -> String {
    guard let raw, SourceAppSentinel.all.contains(raw) else {
        return SourceAppSentinel.chromeExtension
    }
    return raw
}

/// Bridges the async resolver into the synchronous native-host loop without
/// letting a timed-out task write to stack state after this function returns.
func resolveShortlink(
    _ url: URL,
    allowlist: Set<String>,
    mode: ShortlinkResolutionMode
) -> URL {
    let result = LockedURLResult()
    let semaphore = DispatchSemaphore(value: 0)
    let task = Task {
        let resolved = await ShortlinkResolver.shared.resolve(
            url,
            allowlist: allowlist,
            mode: mode)
        result.store(resolved)
        semaphore.signal()
    }

    if semaphore.wait(timeout: .now() + .seconds(4)) == .timedOut {
        task.cancel()
    }
    return result.close(fallback: url)
}

private final class LockedURLResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?
    private var isClosed = false

    func store(_ value: URL) {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return }
        self.value = value
    }

    func close(fallback: URL) -> URL {
        lock.lock()
        defer { lock.unlock() }
        isClosed = true
        return value ?? fallback
    }
}

// MARK: - Request / Response Types

struct HostRequest: Decodable {
    let action: String    // "route" | "automatic" | "returned" | "preview"
    let url: String
    let source: String?
    let modifiers: [String]?
    let forceBrowser: String?
    let forcePicker: Bool?
    let forcePrivate: Bool?
    let container: String?
}

struct HostResponse: Encodable {
    let ok: Bool
    let preview: RouteDecisionPreview?
    let error: String?
}

// MARK: - Main Loop

while let req = readMessage() {
    switch req.action {
    case "route", "automatic", "returned":
        guard let targetURL = URL(string: req.url),
              let scheme = targetURL.scheme?.lowercased(),
              ["http", "https", "mailto", "tel"].contains(scheme),
              req.url.count <= 32_768
        else {
            writeMessage(HostResponse(ok: false, preview: nil, error: "Invalid URL"))
            break
        }

        let source = validatedSource(req.source)
        let isReturn = req.action == "returned"
        if let yojamURL = YojamCommand.buildRoute(
            target: targetURL, source: source,
            browser: req.forceBrowser,
            pick: req.forcePicker ?? false,
            privateWindow: req.forcePrivate ?? false,
            container: req.container,
            auto: ["automatic": "1", "returned": "returned"][req.action]
        ) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            // Yojam ignores most of these links, so it must not come to the front.
            process.arguments = (isReturn ? ["-g"] : []) + [yojamURL.absoluteString]

            do {
                try process.run()
                let sem = DispatchSemaphore(value: 0)
                DispatchQueue.global().async { process.waitUntilExit(); sem.signal() }
                if sem.wait(timeout: .now() + .seconds(10)) == .timedOut {
                    process.terminate()
                    writeMessage(HostResponse(ok: false, preview: nil, error: "open timed out"))
                } else if process.terminationStatus != 0 {
                    writeMessage(HostResponse(ok: false, preview: nil,
                                              error: "open failed (\(process.terminationStatus))"))
                } else {
                    writeMessage(HostResponse(ok: true, preview: nil, error: nil))
                }
            } catch {
                writeMessage(HostResponse(ok: false, preview: nil,
                                          error: "Launch failed: \(error.localizedDescription)"))
            }
        } else {
            writeMessage(HostResponse(ok: false, preview: nil, error: "Failed to build route URL"))
        }

    case "preview":
        guard let targetURL = URL(string: req.url),
              let scheme = targetURL.scheme?.lowercased(),
              ["http", "https", "mailto", "tel"].contains(scheme),
              req.url.count <= 32_768
        else {
            writeMessage(HostResponse(ok: false, preview: nil, error: "Invalid URL"))
            continue  // preview is NOT one-shot; keep loop running
        }

        let store = SharedRoutingStore(requireAppGroup: true)
        guard let config = RoutingSnapshotLoader.loadConfiguration(from: store) else {
            writeMessage(HostResponse(ok: false, preview: nil, error: "Cannot load config"))
            continue
        }

        // Resolve shortlinks if enabled, to match real routing behavior
        var resolvedURL = targetURL
        let shiftHeld = req.modifiers?.contains("shift") ?? false
        if !shiftHeld,
           config.shortlinkResolutionEnabled,
           ShortlinkResolver.isConfiguredShortlinkURL(
            targetURL,
            allowlist: config.shortlinkResolutionHosts,
            mode: config.shortlinkResolutionMode) {
            resolvedURL = resolveShortlink(
                targetURL,
                allowlist: config.shortlinkResolutionHosts,
                mode: config.shortlinkResolutionMode)
        }

        let source = validatedSource(req.source)
        let request = IncomingLinkRequest(
            url: resolvedURL,
            sourceAppBundleId: source,
            origin: .urlScheme,
            modifierFlags: shiftHeld ? (1 << 17) : 0,
            forcedBrowserBundleId: req.forceBrowser,
            forcePicker: req.forcePicker ?? false,
            forcePrivateWindow: req.forcePrivate ?? false
        )
        let decision = RoutingService.decide(request: request, configuration: config)
        writeMessage(HostResponse(ok: true, preview: .from(decision, configuration: config), error: nil))
        // IMPORTANT: do NOT break — keep processing further preview messages

    default:
        writeMessage(HostResponse(ok: false, preview: nil, error: "Unknown action: \(req.action)"))
    }

    // One-shot except for previews: the extension opens a new host per message.
    if req.action != "preview" { break }
}
