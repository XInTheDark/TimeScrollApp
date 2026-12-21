import Foundation

/// `get_screen_at`: what was on screen at a time.
enum MCPScreenAtTool {
    static let name = "get_screen_at"
    static let title = "Get Screen at a Time"
    static let description = """
        Returns what was on the user's screen at a given time: the app, the text on screen, and optionally an image.
        Use it when you have a time rather than words to search for.
        The result is the last screen captured at or before the time. TimeScroll only captures when the screen changes,
        so `seconds_from_request` can be large while the same screen stayed up; `screen_unchanged` is true in that case.
        If nothing was captured close enough before the time, `found` is false and `nearest_before` and `nearest_after`
        say when the closest captures are, so you can ask again or tell the user nothing was recorded then.
        If the user allows it, the result also carries the page URL, file path or window title.
        The result has a `link` that opens TimeScroll at that moment; give it to the user when you cite it.
        """

    static let defaultToleranceSeconds = 300
    static let maxToleranceSeconds = 3600

    static let inputSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "time": ["type": "string", "format": "date-time",
                     "description": "ISO 8601 date-time, for example 2026-12-16T15:40:00+08:00. Without a UTC offset it is read in the user's time zone."],
            "tolerance_seconds": ["type": "integer", "minimum": 0, "maximum": maxToleranceSeconds, "default": defaultToleranceSeconds,
                                  "description": "How long before `time` a capture may be and still count."],
            "include_image": ["type": "boolean", "default": false,
                              "description": "Include a JPEG of the screen. Images are large; request one only when the text is not enough."],
            "image_max_pixel": ["type": "integer", "minimum": 256, "maximum": 2048, "default": 1024,
                                "description": "Max pixel length (longest edge) of the image."]
        ],
        "required": ["time"]
    ]

    static func request(from arguments: [String: Any]) throws -> MCPBridge.ScreenAtRequest {
        guard let text = arguments["time"] as? String, let timeMs = MCPDateParser.momentMs(text) else {
            throw MCPToolError("`time` must be an ISO 8601 date-time, for example 2026-12-16T15:40:00+08:00.")
        }
        let tolerance = (arguments["tolerance_seconds"] as? Int) ?? defaultToleranceSeconds
        return MCPBridge.ScreenAtRequest(timeMs: timeMs,
                                         toleranceSeconds: max(0, min(maxToleranceSeconds, tolerance)),
                                         includeImage: (arguments["include_image"] as? Bool) ?? false,
                                         imageMaxPixel: arguments["image_max_pixel"] as? Int)
    }

    static func content(for reply: MCPBridge.ScreenAtReply) -> [MCPContent] {
        guard let screen = reply.screen else {
            return [.text(MCPJSON.record(["requested_time": .optional(reply.requestedTime),
                                          "found": .bool(false),
                                          "nearest_before": .optional(reply.nearestBefore),
                                          "nearest_after": .optional(reply.nearestAfter)]).text)]
        }
        var content: [MCPContent] = []
        let allScreens = [screen] + (reply.additionalScreens ?? [])
        for entry in allScreens {
            var fields: [(String, MCPJSON?)] = [
                ("time", .string(entry.time)),
                ("link", .string(entry.link)),
                ("requested_time", .optional(reply.requestedTime)),
                ("seconds_from_request", .int(Int64(entry.secondsFromRequest))),
                ("screen_unchanged", entry.screenUnchanged ? .bool(true) : nil),
                ("display", .optional(entry.display)),
                ("app", .string(entry.app))
            ]
            fields += entry.place?.fields ?? []
            fields += [("ocr_text", .string(entry.ocrText)), ("has_image", .bool(entry.imageJPEG != nil))]
            content.append(.text(MCPJSON.record(fields).text))
            if let image = entry.imageJPEG { content.append(.jpeg(image)) }
        }
        return content
    }
}
