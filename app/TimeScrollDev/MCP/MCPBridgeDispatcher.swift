import Foundation

/// Decides what a bridge message asks for and who answers it. Every request, whatever its kind,
/// passes the same two checks first: MCP is turned on, and the vault is not locked.
struct MCPBridgeDispatcher {
    static let turnedOffMessage = "MCP tools are turned off. Enable them in TimeScroll ▸ Settings ▸ MCP."
    static let lockedMessage = "The TimeScroll vault is locked. Unlock it in TimeScroll, then try again."
    static let unknownKindMessage = "This TimeScroll version does not support that tool."

    var isEnabled: () -> Bool
    var isVaultLocked: () -> Bool
    var search: (MCPBridge.SearchRequest) -> MCPBridge.SearchResponse
    var screenAt: (MCPBridge.ScreenAtRequest) -> MCPBridge.ScreenAtReply
    var activity: (MCPBridge.ActivityRequest) -> MCPBridge.ActivityReply
    var summaries: (MCPBridge.SummariesRequest) -> MCPBridge.SummariesReply

    /// The reply to one message, encoded. A message without a kind is a search, which is how
    /// helpers have always sent one.
    func reply(to message: Data) -> Data {
        let kind = (try? JSONDecoder().decode(MCPBridge.KindProbe.self, from: message))?.kind
        guard isEnabled() else { return Self.failure(Self.turnedOffMessage, kind: kind) }
        guard !isVaultLocked() else { return Self.failure(Self.lockedMessage, kind: kind) }
        do {
            switch kind {
            case nil:
                return try JSONEncoder().encode(search(try JSONDecoder().decode(MCPBridge.SearchRequest.self, from: message)))
            case MCPBridge.Kind.screenAt:
                return try JSONEncoder().encode(screenAt(try payload(of: message)))
            case MCPBridge.Kind.activity:
                return try JSONEncoder().encode(activity(try payload(of: message)))
            case MCPBridge.Kind.summaries:
                return try JSONEncoder().encode(summaries(try payload(of: message)))
            default:
                return Self.failure(Self.unknownKindMessage, kind: kind)
            }
        } catch {
            return Self.failure(error.localizedDescription, kind: kind)
        }
    }

    private func payload<Payload: Codable>(of message: Data) throws -> Payload {
        try JSONDecoder().decode(MCPBridge.Envelope<Payload>.self, from: message).payload
    }

    static func failure(_ message: String, kind: String?) -> Data {
        (try? JSONEncoder().encode(MCPBridge.ErrorReply(kind: kind, error: message))) ?? Data("{\"error\":\"TimeScroll could not answer.\"}".utf8)
    }
}
