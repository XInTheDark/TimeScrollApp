import Foundation

/// `get_activity`: what happened in a range of time.
enum MCPActivityTool {
    static let name = "get_activity"
    static let title = "Get Activity in a Range"
    static let description = """
        Summarizes what the user did on their Mac between two times: time per app, work sessions with their apps and keywords,
        and, if the user allows it, the pages, files and windows in use.
        Use it for questions like "what did I do yesterday afternoon?" where you need an overview rather than matching text.
        `recorded_seconds` is time TimeScroll has screen captures for, not time at the Mac: do not report it as hours worked.
        Long ranges are rounded outward to whole quarter hours or whole days; `from` and `to` in the result say what was covered.
        Sessions are left out for ranges longer than 7 days, and a range may be at most 31 days.
        `days_without_recording` is about the part of each day inside the range: a day only partly covered may have recordings outside it.
        Each session has a `link` that opens TimeScroll at its start; give it to the user when you cite a session.
        """

    static let maxRangeDays = 31
    static let defaultMaxApps = 10
    private static let dayMs: Int64 = 86_400_000

    static let inputSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "from": ["type": "string", "description": "Start: an ISO 8601 date-time or a yyyy-MM-dd date. Without a UTC offset it is read in the user's time zone."],
            "to": ["type": "string", "description": "End, in the same forms. A plain date covers that whole day."],
            "max_apps": ["type": "integer", "minimum": 1, "maximum": 25, "default": defaultMaxApps,
                         "description": "How many apps to list; the rest is summed as other_seconds."],
            "include_sessions": ["type": "boolean", "default": true],
            "include_pages_and_files": ["type": "boolean", "default": true]
        ],
        "required": ["from", "to"]
    ]

    static func request(from arguments: [String: Any]) throws -> MCPBridge.ActivityRequest {
        guard let fromText = arguments["from"] as? String, let fromMs = MCPDateParser.dateMs(fromText, endOfDay: false) else {
            throw MCPToolError("`from` must be an ISO 8601 date-time or a yyyy-MM-dd date.")
        }
        guard let toText = arguments["to"] as? String, let lastMs = MCPDateParser.dateMs(toText, endOfDay: true) else {
            throw MCPToolError("`to` must be an ISO 8601 date-time or a yyyy-MM-dd date.")
        }
        // A plain date ends on that day's last millisecond; the range itself ends just after it.
        let toMs = MCPDateParser.momentMs(toText) == nil ? lastMs + 1 : lastMs
        guard toMs > fromMs else { throw MCPToolError("`to` must be later than `from`.") }
        guard toMs - fromMs <= Int64(maxRangeDays) * dayMs + 3_600_000 else {
            throw MCPToolError("The range is longer than \(maxRangeDays) days. Ask for a shorter range.")
        }
        return MCPBridge.ActivityRequest(fromMs: fromMs, toMs: toMs,
                                         maxApps: max(1, min(25, (arguments["max_apps"] as? Int) ?? defaultMaxApps)),
                                         includeSessions: (arguments["include_sessions"] as? Bool) ?? true,
                                         includePagesAndFiles: (arguments["include_pages_and_files"] as? Bool) ?? true)
    }

    static func content(for reply: MCPBridge.ActivityReply) -> [MCPContent] {
        let apps = (reply.apps ?? []).map { app in
            MCPJSON.record(["app": .string(app.app), "bundle_id": .optional(app.bundleId), "seconds": .int(app.seconds)])
        }
        let sessions = reply.sessions.map { sessions in
            MCPJSON.array(sessions.map { session in
                .record(["start": .string(session.start), "end": .string(session.end), "link": .string(session.link),
                         "apps": .array(session.apps.map(MCPJSON.string)),
                         "keywords": .array(session.keywords.map(MCPJSON.string))])
            })
        }
        let places = reply.pagesAndFiles.map { places in
            MCPJSON.array(places.map { item in
                let fields = item.place.fields + [("title", .optional(item.place.title)), ("seconds", .int(item.seconds)),
                                                  ("last_seen", .optional(item.place.lastSeen))]
                return .record(fields)
            })
        }
        return [.text(MCPJSON.record([
            "from": .optional(reply.from),
            "to": .optional(reply.to),
            "recorded_seconds": .int(reply.recordedSeconds ?? 0),
            "apps": .array(apps),
            "other_seconds": .int(reply.otherSeconds ?? 0),
            "sessions": sessions,
            "sessions_truncated": reply.sessionsTruncated == true ? .bool(true) : nil,
            "pages_and_files": places,
            "pages_and_files_truncated": reply.pagesAndFilesTruncated == true ? .bool(true) : nil,
            "days_without_recording": .array((reply.daysWithoutRecording ?? []).map(MCPJSON.string))
        ]).text)]
    }
}
