import Foundation

/// Answers `get_activity`: time per app, sessions, and the pages and files in use over a range.
struct MCPActivityHandler {
    /// Where the answer comes from; replaced in tests. Each returns nil when the data cannot be read.
    struct Sources {
        var report: (_ fromMs: Int64, _ toMs: Int64, _ topK: Int) -> AppTimeReport?
        /// Recorded time per local day; days with none are absent.
        var days: (_ fromMs: Int64, _ toMs: Int64) -> [AppTimeSeries.Point]?
        var sessions: (_ fromMs: Int64, _ toMs: Int64) -> [ActivitySession]?
        /// Time Warp's records over the range, or nil when the user has not allowed them over MCP.
        var places: (_ fromMs: Int64, _ toMs: Int64) -> [TimeWarpSpanRecord]?
        var calendar: () -> Calendar = { .current }
        var nowMs: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
    }

    static let unreadableMessage = "TimeScroll could not read its activity data."
    static let maxSessionRangeMs: Int64 = 7 * 86_400_000
    static let maxSessions = 200
    static let maxSessionApps = 5
    static let maxPlaces = 50
    let sources: Sources

    func reply(to request: MCPBridge.ActivityRequest) -> MCPBridge.ActivityReply {
        guard let report = sources.report(request.fromMs, request.toMs, request.maxApps) else {
            return .init(error: Self.unreadableMessage)
        }
        // Long ranges are answered from whole quarter hours or days; say what was covered.
        let fromMs = report.range.fromMs, toMs = report.range.toMs
        var reply = MCPBridge.ActivityReply(from: MCPTime.iso(fromMs), to: MCPTime.iso(toMs))
        reply.recordedSeconds = report.totalDwellMs / 1000
        reply.apps = report.topApps.map { entry in
            let isKnown = entry.app != AppTimeRow.unknownApp
            return .init(app: entry.name ?? (isKnown ? entry.app : "Unknown"), bundleId: isKnown ? entry.app : nil, seconds: entry.dwellMs / 1000)
        }
        reply.otherSeconds = report.otherDwellMs / 1000
        guard let days = sources.days(fromMs, toMs) else { return .init(error: Self.unreadableMessage) }
        reply.daysWithoutRecording = daysWithoutRecording(fromMs: fromMs, toMs: toMs, recorded: days)

        if request.includeSessions, toMs - fromMs <= Self.maxSessionRangeMs {
            guard let sessions = sources.sessions(fromMs, toMs) else { return .init(error: Self.unreadableMessage) }
            reply.sessions = sessions.prefix(Self.maxSessions).map(Self.session)
            if sessions.count > Self.maxSessions { reply.sessionsTruncated = true }
        }
        if request.includePagesAndFiles, let records = sources.places(fromMs, toMs) {
            let top = MCPActivityPlaces.top(records, fromMs: fromMs, toMs: toMs, limit: Self.maxPlaces)
            reply.pagesAndFiles = top.totals.compactMap(Self.place)
            if top.truncated { reply.pagesAndFilesTruncated = true }
        }
        return reply
    }

    /// Local days in the range, up to today, with no recorded time at all.
    private func daysWithoutRecording(fromMs: Int64, toMs: Int64, recorded: [AppTimeSeries.Point]) -> [String] {
        guard toMs > fromMs else { return [] }
        let calendar = sources.calendar()
        let nowMs = sources.nowMs()
        let recordedDays = Set(recorded.filter { $0.dwellMs > 0 || $0.snapshotCount > 0 }
            .map { SessionDayPlanner.day(containing: $0.startMs, calendar: calendar).startMs })
        return SessionDayPlanner.days(from: fromMs, to: toMs - 1, calendar: calendar)
            .filter { $0.startMs <= nowMs && !recordedDays.contains($0.startMs) }
            .map { MCPTime.day($0.startMs, calendar: calendar) }
    }

    private static func session(_ session: ActivitySession) -> MCPBridge.ActivityReply.Session {
        .init(start: MCPTime.iso(session.startMs), end: MCPTime.iso(session.endMs),
              link: TimeScrollLink.moment(session.startMs),
              apps: session.apps.prefix(maxSessionApps).compactMap { $0.name ?? $0.bundleId },
              keywords: session.keywords)
    }

    private static func place(_ total: MCPActivityPlaces.Total) -> MCPBridge.ActivityReply.PlaceTime? {
        guard var place = MCPPlacesAnnotator.place(kind: total.kind, value: total.value, title: total.title) else { return nil }
        place.lastSeen = MCPTime.iso(total.lastSeenMs)
        return .init(place: place, seconds: total.ms / 1000)
    }
}

extension MCPActivityHandler {
    /// Reads the app's data. The reply is dropped if the vault locked while it was built.
    static func liveReply(to request: MCPBridge.ActivityRequest) -> MCPBridge.ActivityReply {
        let accessURL = StoragePaths.dbURL()
        guard let access = VaultMediaAccess.token(for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        let reply = MCPActivityHandler(sources: .live(includePlaces: TimeWarpSettings.isIncludedInMCP())).reply(to: request)
        guard VaultMediaAccess.isCurrent(access, for: accessURL) else { return .init(error: MCPBridgeDispatcher.lockedMessage) }
        return reply
    }
}

extension MCPActivityHandler.Sources {
    static func live(includePlaces: Bool) -> Self {
        Self(
            report: { AppTimeProvider.shared.report(fromMs: $0, toMs: $1, topK: $2) },
            days: { AppTimeProvider.shared.series(fromMs: $0, toMs: $1, granularity: .day) },
            sessions: { ActivitySessionProvider.shared.sessionsBlocking(fromMs: $0, toMs: $1, sensitivity: SessionSensitivity.stored()) },
            places: { fromMs, toMs in includePlaces ? ((try? DB.shared.timeWarpSpans(fromMs: fromMs, toMs: toMs)) ?? []) : nil })
    }
}
