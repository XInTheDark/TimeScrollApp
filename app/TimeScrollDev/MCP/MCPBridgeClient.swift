import Foundation

/// Helper side of the MCP bridge: sends a request to the running TimeScroll app, launching it
/// in the background first if needed.
enum MCPBridgeClient {
    private static let launchWaitSeconds: Double = 20
    /// How long the app may take to answer. The first activity summary over weeks of history
    /// that were never summarized is the slow case.
    private static let responseTimeoutSeconds = 180

    static func search(_ request: MCPBridge.SearchRequest) throws -> MCPBridge.SearchResponse {
        try checked(exchange(request), kind: nil)
    }

    /// Sends a request of `kind` and returns its reply. Throws the reply's error, or a message
    /// to update TimeScroll when the running app is too old to know this kind of request.
    static func send<Request: Codable, Reply: MCPBridgeReply>(kind: String, _ request: Request) throws -> Reply {
        try checked(exchange(MCPBridge.Envelope(kind: kind, payload: request)), kind: kind)
    }

    private static func exchange<Message: Encodable, Reply: Decodable>(_ message: Message) throws -> Reply {
        let fd = try connectLaunchingAppIfNeeded()
        defer { close(fd) }
        MCPBridge.setTimeouts(fd, seconds: responseTimeoutSeconds)
        try MCPBridge.writeMessage(message, to: fd)
        return try MCPBridge.readMessage(Reply.self, from: fd)
    }

    private static func checked<Reply: MCPBridgeReply>(_ reply: Reply, kind: String?) throws -> Reply {
        guard reply.kind == kind else {
            throw NSError(domain: "TS.MCPBridge", code: 21, userInfo: [NSLocalizedDescriptionKey: "The running TimeScroll app is older than this MCP helper and does not have this tool. Update TimeScroll, then try again."])
        }
        if let message = reply.error {
            throw NSError(domain: "TS.MCPBridge", code: 20, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return reply
    }

    private static func connectLaunchingAppIfNeeded() throws -> Int32 {
        if let fd = connect() { return fd }
        MCPFileLogger.log("bridge: app not reachable, launching TimeScroll")
        launchApp()
        let deadline = Date().addingTimeInterval(launchWaitSeconds)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            if let fd = connect() { return fd }
        }
        throw NSError(domain: "TS.MCPBridge", code: 10, userInfo: [NSLocalizedDescriptionKey: "TimeScroll is not running and could not be started. Open TimeScroll and try again."])
    }

    private static func connect() -> Int32? {
        guard var address = try? MCPBridge.socketAddress() else { return nil }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        guard connected == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    /// Opens the app hidden and in the background. Prefers the app bundle that contains this
    /// helper (TimeScroll.app/Contents/Helpers/timescroll-mcp.app).
    private static func launchApp() {
        let containingApp = Bundle.main.bundleURL
            .deletingLastPathComponent() // Helpers
            .deletingLastPathComponent() // Contents
            .deletingLastPathComponent() // TimeScroll.app
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        if containingApp.pathExtension == "app" {
            process.arguments = ["-g", "-j", containingApp.path]
        } else {
            process.arguments = ["-g", "-j", "-b", MCPBridge.appBundleIdentifier]
        }
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            MCPFileLogger.log("bridge: launch failed: \(error.localizedDescription)")
        }
    }
}
