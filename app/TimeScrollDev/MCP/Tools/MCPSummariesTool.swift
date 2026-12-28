import Foundation

/// `get_summaries`: the summaries TimeScroll has already written.
enum MCPSummariesTool {
    static let name = "get_summaries"
    static let title = "Get Saved Summaries"
    static let description = """
        Returns the written summaries TimeScroll has saved for whole days, weeks, months and years that lie entirely between two times, oldest first.
        Use it for questions like "what did I work on last week?", where a written account helps more than app times or matching text.
        It only reads saved summaries and never writes new ones. Only finished periods are saved, so today and the current week are never included,
        and a period the user has not had summarized is left out. If what you need is missing, use get_activity instead,
        or tell the user they can summarize that period in TimeScroll's timeline.
        A week, its days and its month can all be returned and cover the same time; set `period` to get only one kind.
        `to` in each result is the moment the period ended, so a day ends at the next midnight.
        The text was written by a local AI model from screen text and can be wrong. Check details that matter with search_timescroll or get_screen_at.
        `outdated` marks a summary written with an older version of TimeScroll's instructions.
        Each summary has a `link` that opens TimeScroll at its start; give it to the user when you cite a summary.
        """

    static let maxRangeDays = 366

    static let inputSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "from": ["type": "string", "description": "Start: an ISO 8601 date-time or a yyyy-MM-dd date. Without a UTC offset it is read in the user's time zone."],
            "to": ["type": "string", "description": "End, in the same forms. A plain date covers that whole day. At most \(maxRangeDays) days after `from`."],
            "period": ["type": "string", "enum": MCPBridge.SummaryPeriod.allCases.map(\.rawValue),
                       "description": "Return only summaries of this kind of period. Leave out for all of them."]
        ],
        "required": ["from", "to"]
    ]

    static func request(from arguments: [String: Any]) throws -> MCPBridge.SummariesRequest {
        let range = try MCPDateRange(from: arguments, maxDays: maxRangeDays)
        var period: MCPBridge.SummaryPeriod?
        if let value = arguments["period"], !(value is NSNull) {
            period = (value as? String).flatMap(MCPBridge.SummaryPeriod.init(rawValue:))
            guard period != nil else {
                throw MCPToolError("`period` must be one of: \(MCPBridge.SummaryPeriod.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
        }
        return MCPBridge.SummariesRequest(fromMs: range.fromMs, toMs: range.toMs, period: period)
    }

    static func content(for reply: MCPBridge.SummariesReply) -> [MCPContent] {
        let summaries = (reply.summaries ?? []).map { summary in
            MCPJSON.record([
                "period": .optional(summary.period?.rawValue),
                "from": .string(summary.from),
                "to": .string(summary.to),
                "link": .string(summary.link),
                "summary": .string(summary.text),
                "model": .string(summary.model),
                "created": .string(summary.createdAt),
                "outdated": summary.isOutdated ? .bool(true) : nil
            ])
        }
        return [.text(MCPJSON.record([
            "summaries": .array(summaries),
            "summaries_truncated": reply.truncated == true ? .bool(true) : nil
        ]).text)]
    }
}
