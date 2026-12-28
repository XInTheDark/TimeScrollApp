import Foundation

/// The required `from` and `to` arguments of tools that cover a range of time.
struct MCPDateRange: Equatable {
    let fromMs: Int64
    /// Just after the last millisecond covered.
    let toMs: Int64

    init(from arguments: [String: Any], maxDays: Int) throws {
        guard let fromText = arguments["from"] as? String, let fromMs = MCPDateParser.dateMs(fromText, endOfDay: false) else {
            throw MCPToolError("`from` must be an ISO 8601 date-time or a yyyy-MM-dd date.")
        }
        guard let toText = arguments["to"] as? String, let lastMs = MCPDateParser.dateMs(toText, endOfDay: true) else {
            throw MCPToolError("`to` must be an ISO 8601 date-time or a yyyy-MM-dd date.")
        }
        // A plain date ends on that day's last millisecond; the range itself ends just after it.
        let toMs = MCPDateParser.momentMs(toText) == nil ? lastMs + 1 : lastMs
        guard toMs > fromMs else { throw MCPToolError("`to` must be later than `from`.") }
        // The extra hour allows for a clock change inside the range.
        guard toMs - fromMs <= Int64(maxDays) * 86_400_000 + 3_600_000 else {
            throw MCPToolError("The range is longer than \(maxDays) days. Ask for a shorter range.")
        }
        self.fromMs = fromMs
        self.toMs = toMs
    }
}
