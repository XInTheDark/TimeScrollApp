import Foundation

/// `search_timescroll`: where and when some text was on screen.
enum MCPSearchTool {
    static let name = "search_timescroll"
    static let title = "Search TimeScroll"
    static let description = """
        Search through the TimeScroll Mac app's database. The database contains many screenshots from the user's Mac over time,
        allowing the tool to accurately find past activities based on text content.
        The tool will search through OCR text extracted from the screenshots.
        If the user allows it, results also carry the page URL, file path or window title,
        and a final entry lists pages and files whose address or title matches the query.
        Each result has a `link` that opens TimeScroll at that moment; give it to the user when you cite a result.
        """

    static let inputSchema: [String: Any] = [
        "type": "object",
        "properties": [
            "query": ["type": "string", "description": "The search query. Leave query empty to return the latest snapshots."],
            "max_results": ["type": "integer", "minimum": 1, "maximum": 100, "default": 20],
            "include_images": ["type": "boolean", "default": false, "description": "Include snapshot images (JPEG) for the first 10 results. Images are large; request them only when the text is not enough."],
            "date_range": [
                "type": "object",
                "properties": ["from": ["type": "string", "format": "date-time"],
                               "to": ["type": "string", "format": "date-time"]],
                "additionalProperties": false
            ],
            "text_only": ["type": "boolean", "default": false,
                          "description": "false = Use AI search mode. true = Only search within raw text in snapshots. AI search is more powerful."],
            "apps": ["type": "array", "items": ["type": "string"],
                     "description": "List of app bundle IDs to include. Leave empty to include all apps. Example: [\"com.apple.Safari\",\"com.microsoft.VSCode\"]"],
            "image_max_pixel": ["type": "integer", "minimum": 256, "maximum": 2048, "default": 1024,
                                "description": "Max pixel length (longest edge) for returned images. Raise only when small text in the image must be legible."]
        ],
        "required": [String]()
    ]

    static func request(from arguments: [String: Any]) throws -> MCPBridge.SearchRequest {
        var startMs: Int64?, endMs: Int64?
        if let range = arguments["date_range"] as? [String: Any] {
            // A bound that can't be read is an error: dropping it would search all of time and
            // answer as if the range had been applied.
            startMs = try bound(range["from"], named: "from", endOfDay: false)
            endMs = try bound(range["to"], named: "to", endOfDay: true)
            if let startMs, let endMs, endMs < startMs {
                throw MCPToolError("`date_range.to` must not be earlier than `date_range.from`.")
            }
        }
        return MCPBridge.SearchRequest(query: arguments["query"] as? String,
                                       maxResults: max(1, min(100, (arguments["max_results"] as? Int) ?? 20)),
                                       includeImages: (arguments["include_images"] as? Bool) ?? false,
                                       startMs: startMs, endMs: endMs,
                                       textOnly: (arguments["text_only"] as? Bool) ?? false,
                                       apps: (arguments["apps"] as? [String]).flatMap { $0.isEmpty ? nil : $0 },
                                       imageMaxPixel: arguments["image_max_pixel"] as? Int)
    }

    private static func bound(_ value: Any?, named name: String, endOfDay: Bool) throws -> Int64? {
        guard let value, !(value is NSNull) else { return nil }
        guard let text = value as? String, let ms = MCPDateParser.dateMs(text, endOfDay: endOfDay) else {
            throw MCPToolError("`date_range.\(name)` must be an ISO 8601 date-time or a yyyy-MM-dd date.")
        }
        return ms
    }

    /// One text item per result, each followed by its image when it has one, then the pages and
    /// files that matched by name.
    static func content(for response: MCPBridge.SearchResponse, includeImages: Bool) -> [MCPContent] {
        var content: [MCPContent] = []
        for row in response.rows ?? [] {
            let image = includeImages ? row.imageJPEG : nil
            var fields: [(String, MCPJSON?)] = [("time", .string(row.time)), ("link", .optional(row.link)), ("display", .optional(row.display)), ("app", .string(row.app))]
            fields += row.place?.fields ?? []
            fields += [("ocr_text", .string(row.ocrText)), ("has_image", .bool(image != nil))]
            content.append(.text(MCPJSON.record(fields).text))
            if let image { content.append(.jpeg(image)) }
        }
        if let matches = response.matches, !matches.isEmpty {
            let items = matches.map { place -> MCPJSON in
                let fields = place.fields + [("title", .optional(place.title)), ("last_seen", .optional(place.lastSeen))]
                return .record(fields)
            }
            content.append(.text(MCPJSON.record(["matching_pages_and_files": .array(items)]).text))
        }
        return content
    }
}
