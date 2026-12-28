import Foundation

struct InitializeResult: Encodable {
    let protocolVersion: String
    let capabilities: [String: AnyEncodable]
    let serverInfo: [String: String]
}

struct ToolsListResult: Encodable {
        struct Tool: Encodable {
            let name: String
            let title: String?
            let description: String
            let inputSchema: AnyEncodable
        }
    let tools: [Tool]
    let nextCursor: String? = nil
}

struct ToolsCallParams: Decodable {
    let name: String
    let arguments: AnyDecodable?
}

struct ToolCallResult: Encodable {
    let content: [AnyEncodable]?
    let isError: Bool?
}

final class MCPServer {
    /// A tool the server offers: how it is described, and how a call is answered. The app does
    /// the work (and holds any vault keys); `call` parses the arguments, forwards them over the
    /// bridge and formats the reply.
    private struct Tool {
        let name: String
        let title: String
        let description: String
        let inputSchema: [String: Any]
        let call: ([String: Any]) throws -> [MCPContent]
    }

    private static let tools: [Tool] = [
        Tool(name: MCPSearchTool.name, title: MCPSearchTool.title, description: MCPSearchTool.description,
             inputSchema: MCPSearchTool.inputSchema) { arguments in
            let request = try MCPSearchTool.request(from: arguments)
            return MCPSearchTool.content(for: try MCPBridgeClient.search(request), includeImages: request.includeImages)
        },
        Tool(name: MCPScreenAtTool.name, title: MCPScreenAtTool.title, description: MCPScreenAtTool.description,
             inputSchema: MCPScreenAtTool.inputSchema) { arguments in
            let request = try MCPScreenAtTool.request(from: arguments)
            let reply: MCPBridge.ScreenAtReply = try MCPBridgeClient.send(kind: MCPBridge.Kind.screenAt, request)
            return MCPScreenAtTool.content(for: reply)
        },
        Tool(name: MCPActivityTool.name, title: MCPActivityTool.title, description: MCPActivityTool.description,
             inputSchema: MCPActivityTool.inputSchema) { arguments in
            let request = try MCPActivityTool.request(from: arguments)
            let reply: MCPBridge.ActivityReply = try MCPBridgeClient.send(kind: MCPBridge.Kind.activity, request)
            return MCPActivityTool.content(for: reply)
        },
        Tool(name: MCPSummariesTool.name, title: MCPSummariesTool.title, description: MCPSummariesTool.description,
             inputSchema: MCPSummariesTool.inputSchema) { arguments in
            let request = try MCPSummariesTool.request(from: arguments)
            let reply: MCPBridge.SummariesReply = try MCPBridgeClient.send(kind: MCPBridge.Kind.summaries, request)
            return MCPSummariesTool.content(for: reply)
        }
    ]

    private let io = LineIO()
    private let encoder = JSONEncoder()
    /// Replies are written from the tasks that ran the calls, so writes take turns.
    private let outputLock = NSLock()

    private func sendJSON<T: Encodable>(_ obj: T) {
        do {
            let data = try encoder.encode(obj)
            if let s = String(data: data, encoding: .utf8) {
                outputLock.lock()
                defer { outputLock.unlock() }
                MCPFileLogger.log("out: \(data.count) bytes")
                print(s)
            }
        } catch {
            fputs("[timescroll-mcp] encode error: \(error)\n", stderr)
        }
    }

    private func sendError(id: RPCID, code: Int, msg: String) {
        let err = RPCErrorResponse(id: id, error: RPCErrorObj(code: code, message: msg))
        sendJSON(err)
    }

    func run() {
        for line in io.lines() {
            MCPFileLogger.log("in: \(line.utf8.count) bytes")
            guard let req = try? JSONDecoder().decode(RPCRequest.self, from: Data(line.utf8)) else {
                fputs("[timescroll-mcp] bad JSON\n", stderr)
                MCPFileLogger.log("bad JSON input (\(line.utf8.count) bytes)")
                continue
            }
            // Notifications carry no id and get no reply.
            guard let id = req.id else {
                if req.method.hasPrefix("notifications/") { MCPFileLogger.log("note: \(req.method)") }
                continue
            }

            switch req.method {
            case "initialize":
                MCPFileLogger.log("initialize request id=\(id)")
                let caps: [String: AnyEncodable] = ["tools": AnyEncodable(["listChanged": false])]
                let res = InitializeResult(protocolVersion: "2024-11-05",
                                           capabilities: caps,
                                           serverInfo: ["name": "timescroll-mcp", "version": "0.2.0"])
                sendJSON(RPCResponse(id: id, result: res))

            case "tools/list":
                MCPFileLogger.log("tools/list id=\(id)")
                sendJSON(RPCResponse(id: id, result: toolsList()))

            case "tools/call":
                guard let params = try? decodeArgs(ToolsCallParams.self, req.params) else {
                    sendError(id: id, code: -32602, msg: "Invalid params"); continue
                }
                guard let tool = Self.tools.first(where: { $0.name == params.name }) else {
                    MCPFileLogger.log("tools/call id=\(id) unknown tool")
                    sendError(id: id, code: -32601, msg: "Unknown tool"); continue
                }
                let arguments = params.arguments?.value as? [String: Any] ?? [:]
                Task.detached { [self] in call(tool, id: id, arguments: arguments) }

            default:
                MCPFileLogger.log("method not found id=\(id) method=\(req.method)")
                sendError(id: id, code: -32601, msg: "Method not found")
            }
        }
    }

    private func toolsList() -> ToolsListResult {
        ToolsListResult(tools: Self.tools.map {
            .init(name: $0.name, title: $0.title, description: $0.description, inputSchema: AnyEncodable($0.inputSchema))
        })
    }

    /// Never logs arguments or results: only the tool, sizes and timing.
    private func call(_ tool: Tool, id: RPCID, arguments: [String: Any]) {
        let started = Date()
        MCPFileLogger.log("call start id=\(id) tool=\(tool.name) args=\(arguments.count)")
        do {
            let content = try tool.call(arguments)
            sendJSON(RPCResponse(id: id, result: ToolCallResult(content: content.map(Self.encodable), isError: nil)))
            MCPFileLogger.log("call done id=\(id) tool=\(tool.name) items=\(content.count) time=\(Self.elapsed(since: started))")
        } catch {
            let text = "\(tool.title) failed: \(error.localizedDescription)"
            sendJSON(RPCResponse(id: id, result: ToolCallResult(content: [AnyEncodable(["type": "text", "text": text])], isError: true)))
            MCPFileLogger.log("call error id=\(id) tool=\(tool.name) time=\(Self.elapsed(since: started))")
        }
    }

    private static func encodable(_ content: MCPContent) -> AnyEncodable {
        switch content {
        case let .text(text): return AnyEncodable(["type": "text", "text": text])
        case let .jpeg(data): return AnyEncodable(["type": "image", "data": data.base64EncodedString(), "mimeType": "image/jpeg"])
        }
    }

    private static func elapsed(since start: Date) -> String {
        String(format: "%.2fs", Date().timeIntervalSince(start))
    }
}

private func decodeArgs<T: Decodable>(_ t: T.Type, _ any: AnyDecodable?) throws -> T {
    let d = any?.value as? [String: Any] ?? [:]
    let data = try JSONSerialization.data(withJSONObject: d, options: [])
    return try JSONDecoder().decode(T.self, from: data)
}
