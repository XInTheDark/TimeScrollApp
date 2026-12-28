import Foundation

/// Answers `get_summaries` from the summaries already saved. Never starts the model.
struct MCPSummariesHandler {
    /// Where the answer comes from; replaced in tests.
    struct Sources {
        /// Saved summaries entirely inside the range, oldest first, or nil when they cannot be read.
        var summaries: (_ fromMs: Int64, _ toMs: Int64) -> [StoredRangeSummary]?
        var calendar: () -> Calendar = { .current }
    }

    static let unreadableMessage = "TimeScroll could not read its saved summaries."
    static let maxSummaries = 100
    let sources: Sources

    func reply(to request: MCPBridge.SummariesRequest) -> MCPBridge.SummariesReply {
        guard let stored = sources.summaries(request.fromMs, request.toMs) else {
            return .init(error: Self.unreadableMessage)
        }
        let calendar = sources.calendar()
        let matching = stored
            .map { (summary: $0, period: Self.period(of: $0, calendar: calendar)) }
            .filter { request.period == nil || $0.period == request.period }
        var reply = MCPBridge.SummariesReply()
        reply.summaries = matching.prefix(Self.maxSummaries).map { Self.summary($0.summary, period: $0.period) }
        if matching.count > Self.maxSummaries { reply.truncated = true }
        return reply
    }

    static func period(of summary: StoredRangeSummary, calendar: Calendar) -> MCPBridge.SummaryPeriod? {
        let start = Date(timeIntervalSince1970: TimeInterval(summary.startMs) / 1000)
        return MCPBridge.SummaryPeriod.allCases.first { period in
            guard let interval = calendar.dateInterval(of: component(period), for: start) else { return false }
            return Int64((interval.start.timeIntervalSince1970 * 1000).rounded()) == summary.startMs
                && Int64((interval.end.timeIntervalSince1970 * 1000).rounded()) == summary.endMs
        }
    }

    private static func component(_ period: MCPBridge.SummaryPeriod) -> Calendar.Component {
        switch period {
        case .day: return .day
        case .week: return .weekOfYear
        case .month: return .month
        case .year: return .year
        }
    }

    private static func summary(_ stored: StoredRangeSummary, period: MCPBridge.SummaryPeriod?) -> MCPBridge.SummariesReply.Summary {
        .init(period: period, from: MCPTime.iso(stored.startMs), to: MCPTime.iso(stored.endMs),
              link: TimeScrollLink.moment(stored.startMs), text: stored.text, model: stored.model,
              createdAt: MCPTime.iso(stored.createdAtMs), isOutdated: stored.promptVersion != SummaryPrompt.version)
    }
}

extension MCPSummariesHandler {
    /// Reads the app's data. The reply is dropped if the vault locked while it was built.
    static func liveReply(to request: MCPBridge.SummariesRequest) -> MCPBridge.SummariesReply {
        let accessURL = StoragePaths.dbURL()
        guard let access = VaultMediaAccess.token(for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        let reply = MCPSummariesHandler(sources: .live(database: SharedSummaryDatabase())).reply(to: request)
        guard VaultMediaAccess.isCurrent(access, for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        return reply
    }
}

extension MCPSummariesHandler.Sources {
    static func live(database: SummaryDatabase) -> Self {
        Self(summaries: { fromMs, toMs in
            try? database.read { DB.rangeSummaries(insideFromMs: fromMs, toMs: toMs, db: $0) }
        })
    }
}
