import Foundation

/// App side of the MCP bridge: accepts connections from the MCP helper and answers its requests
/// from the app's own (already unlocked) database, so the helper never needs vault keys.
final class MCPBridgeServer {
    static let shared = MCPBridgeServer()
    private init() {}

    /// Requests can be heavy (AI ranking, image encoding, a first activity summary); cap how many run at once so a burst of
    /// connections queues in the listen backlog instead of exhausting threads and memory.
    private static let maxConcurrentRequests = 4
    private let requestSlots = DispatchSemaphore(value: MCPBridgeServer.maxConcurrentRequests)
    private let workQueue = DispatchQueue(label: "TimeScroll.MCPBridge", qos: .userInitiated, attributes: .concurrent)
    private var listenFD: Int32 = -1

    func start() {
        guard listenFD < 0 else { return }
        do {
            listenFD = try makeListeningSocket()
        } catch {
            fputs("[MCPBridge] could not listen: \(error.localizedDescription)\n", stderr)
            return
        }
        let fd = listenFD
        Thread.detachNewThread { [weak self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 {
                    if errno == EINTR { continue }
                    return // listening socket closed
                }
                guard let self else {
                    close(client)
                    return
                }
                self.requestSlots.wait()
                self.workQueue.async {
                    defer { self.requestSlots.signal() }
                    self.handle(client)
                }
            }
        }
    }

    func stop() {
        guard listenFD >= 0 else { return }
        close(listenFD)
        listenFD = -1
        unlink(MCPBridge.socketURL.path)
    }

    private func makeListeningSocket() throws -> Int32 {
        let url = MCPBridge.socketURL
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        unlink(url.path)
        var address = try MCPBridge.socketAddress()
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard bound == 0, chmod(url.path, 0o600) == 0, listen(fd, 8) == 0 else {
            let code = errno
            close(fd)
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        }
        return fd
    }

    private func handle(_ fd: Int32) {
        defer { close(fd) }
        MCPBridge.setTimeouts(fd, seconds: 30)
        guard MCPBridgePeerVerifier.isTrusted(fd) else {
            try? MCPBridge.writeLine(MCPBridgeDispatcher.failure("Untrusted client.", kind: nil), to: fd)
            return
        }
        let reply: Data
        do {
            reply = Self.dispatcher.reply(to: try MCPBridge.readLine(from: fd, maxBytes: MCPBridge.maxRequestBytes))
        } catch {
            reply = MCPBridgeDispatcher.failure(error.localizedDescription, kind: nil)
        }
        try? MCPBridge.writeLine(reply, to: fd)
    }

    private static let dispatcher = MCPBridgeDispatcher(
        isEnabled: { UserDefaults.standard.bool(forKey: "settings.mcpEnabled") },
        isVaultLocked: { UserDefaults.standard.bool(forKey: "settings.vaultEnabled") && !VaultKeys.shared.isUnlocked },
        search: MCPSearchHandler.reply(to:),
        screenAt: MCPScreenAtHandler.liveReply(to:),
        activity: MCPActivityHandler.liveReply(to:))
}
