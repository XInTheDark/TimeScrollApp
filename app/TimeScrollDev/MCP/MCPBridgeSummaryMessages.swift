import Foundation

/// Messages for `get_summaries`.
extension MCPBridge {
    /// The calendar periods summaries are saved for.
    enum SummaryPeriod: String, Codable, CaseIterable {
        case day, week, month, year
    }

    struct SummariesRequest: Codable, Equatable {
        let fromMs: Int64
        let toMs: Int64
        /// Nil for every period.
        let period: SummaryPeriod?
    }

    struct SummariesReply: Codable, MCPBridgeReply {
        struct Summary: Codable {
            /// Nil when the period no longer matches the calendar, such as after a time zone change.
            let period: SummaryPeriod?
            let from: String
            let to: String
            let link: String
            let text: String
            let model: String
            let createdAt: String
            /// Written with an older version of the app's prompt.
            let isOutdated: Bool
        }

        var kind: String? = Kind.summaries
        var error: String? = nil
        var summaries: [Summary]? = nil
        var truncated: Bool? = nil
    }
}
