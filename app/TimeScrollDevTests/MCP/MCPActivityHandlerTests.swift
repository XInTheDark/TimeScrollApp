import Foundation
import Testing
@testable import TimeScroll

struct MCPActivityHandlerTests {
  private static let hour: Int64 = 3_600_000
  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "America/New_York")!
    return calendar
  }()

  private static func ms(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0) -> Int64 {
    let date = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    return Int64(date.timeIntervalSince1970 * 1000)
  }

  private struct World {
    var rows: [AppTimeRow] = []
    var names: [String: String] = [:]
    var recordedDays: [Int64] = []
    var sessions: [ActivitySession]? = []
    var places: [TimeWarpSpanRecord]? = nil
    var readable = true
    var now: Int64 = MCPActivityHandlerTests.ms(2027, 1, 1)

    func handler() -> MCPActivityHandler {
      let calendar = MCPActivityHandlerTests.calendar
      return MCPActivityHandler(sources: .init(
        report: { from, to, topK in
          guard readable else { return nil }
          var report = AppTimeReport(range: SummaryRangeResolver.resolve(fromMs: from, toMs: to, calendar: calendar), rows: rows, topK: topK)
          for index in report.topApps.indices { report.topApps[index].name = names[report.topApps[index].app] }
          return report
        },
        days: { _, _ in recordedDays.map { AppTimeSeries.Point(startMs: $0, dwellMs: 1_000, snapshotCount: 1) } },
        sessions: { _, _ in sessions },
        places: { _, _ in places },
        calendar: { calendar },
        nowMs: { now }))
    }
  }

  private func row(_ app: String, ms: Int64) -> AppTimeRow {
    AppTimeRow(bucketMs: Self.ms(2026, 12, 16, 9), app: app, dwellMs: ms, snapshotCount: 1)
  }

  private func request(from: Int64, to: Int64, maxApps: Int = 10, sessions: Bool = true, places: Bool = true) -> MCPBridge.ActivityRequest {
    .init(fromMs: from, toMs: to, maxApps: maxApps, includeSessions: sessions, includePagesAndFiles: places)
  }

  private func session(_ id: Int64, start: Int64) -> ActivitySession {
    ActivitySession(id: id, startMs: start, endMs: start + Self.hour, snapshotCount: 10,
                    apps: (0..<8).map { .init(bundleId: "com.app\($0)", name: $0 == 1 ? nil : "App \($0)", ms: 1_000) },
                    keywords: ["vault", "migration"])
  }

  private let afternoon = (from: ms(2026, 12, 16, 13), to: ms(2026, 12, 16, 18))

  @Test func anEmptyRangeIsAnAnswerWithZeroes() {
    let reply = World().handler().reply(to: request(from: afternoon.from, to: afternoon.to))
    #expect(reply.error == nil && reply.kind == MCPBridge.Kind.activity)
    #expect(reply.recordedSeconds == 0 && reply.otherSeconds == 0)
    #expect(reply.apps?.isEmpty == true && reply.sessions?.isEmpty == true)
    #expect(reply.pagesAndFiles == nil)
    #expect(reply.daysWithoutRecording == ["2026-12-16"])
    #expect(reply.from == MCPTime.iso(afternoon.from) && reply.to == MCPTime.iso(afternoon.to))
  }

  @Test func appsBeyondTheLimitAreSummedAsOther() {
    var world = World()
    world.rows = [row("com.apple.dt.Xcode", ms: 7_810_000), row("com.apple.Safari", ms: 4_100_000), row("com.c", ms: 2_000_000),
                  row(AppTimeRow.unknownApp, ms: 9_000_000)]
    world.names = ["com.apple.dt.Xcode": "Xcode"]
    world.recordedDays = [Self.ms(2026, 12, 16)]
    let reply = world.handler().reply(to: request(from: afternoon.from, to: afternoon.to, maxApps: 2))
    #expect(reply.recordedSeconds == 22_910)
    #expect(reply.apps?.map(\.app) == ["Unknown", "Xcode"])
    #expect(reply.apps?.map(\.bundleId) == [nil, "com.apple.dt.Xcode"])
    #expect(reply.apps?.map(\.seconds) == [9_000, 7_810])
    #expect(reply.otherSeconds == 6_100)
    #expect(reply.daysWithoutRecording?.isEmpty == true)
  }

  @Test func aRangeAcrossMidnightListsOnlyTheDaysWithNothing() {
    var world = World()
    world.recordedDays = [Self.ms(2026, 12, 15), Self.ms(2026, 12, 17)]
    let reply = world.handler().reply(to: request(from: Self.ms(2026, 12, 15, 22), to: Self.ms(2026, 12, 18, 2)))
    #expect(reply.daysWithoutRecording == ["2026-12-16", "2026-12-18"])
  }

  @Test func daysAfterTodayAreNotReportedAsUnrecorded() {
    var world = World()
    world.now = Self.ms(2026, 12, 16, 12)
    let reply = world.handler().reply(to: request(from: Self.ms(2026, 12, 15), to: Self.ms(2026, 12, 19)))
    #expect(reply.daysWithoutRecording == ["2026-12-15", "2026-12-16"])
  }

  @Test func aClockChangeDayIsOneDay() {
    // 2026-11-01 in New York lasts 25 hours.
    var world = World()
    world.recordedDays = [Self.ms(2026, 11, 1)]
    let reply = world.handler().reply(to: request(from: Self.ms(2026, 10, 31), to: Self.ms(2026, 11, 3)))
    #expect(reply.daysWithoutRecording == ["2026-10-31", "2026-11-02"])
    #expect(reply.from == MCPTime.iso(Self.ms(2026, 10, 31)) && reply.to == MCPTime.iso(Self.ms(2026, 11, 3)))
  }

  @Test func sessionsCarryALinkAndAFewApps() {
    var world = World()
    world.sessions = [session(1, start: afternoon.from)]
    let sessions = world.handler().reply(to: request(from: afternoon.from, to: afternoon.to)).sessions
    #expect(sessions?.count == 1)
    #expect(sessions?.first?.link == TimeScrollLink.moment(afternoon.from))
    #expect(sessions?.first?.start == MCPTime.iso(afternoon.from))
    #expect(sessions?.first?.apps == ["App 0", "com.app1", "App 2", "App 3", "App 4"])
    #expect(sessions?.first?.keywords == ["vault", "migration"])
  }

  @Test func sessionsAreLeftOutWhenNotWantedOrTheRangeIsOverAWeek() {
    var world = World()
    world.sessions = [session(1, start: afternoon.from)]
    #expect(world.handler().reply(to: request(from: afternoon.from, to: afternoon.to, sessions: false)).sessions == nil)
    let week = world.handler().reply(to: request(from: Self.ms(2026, 12, 7), to: Self.ms(2026, 12, 14)))
    #expect(week.sessions?.count == 1)
    let longer = world.handler().reply(to: request(from: Self.ms(2026, 12, 7), to: Self.ms(2026, 12, 15)))
    #expect(longer.sessions == nil && longer.sessionsTruncated == nil && longer.error == nil)
  }

  @Test func moreSessionsThanTheLimitAreCutAndFlagged() {
    var world = World()
    world.sessions = (0..<Int64(MCPActivityHandler.maxSessions + 5)).map { session($0, start: afternoon.from + $0 * 1_000) }
    let reply = world.handler().reply(to: request(from: afternoon.from, to: afternoon.to))
    #expect(reply.sessions?.count == MCPActivityHandler.maxSessions)
    #expect(reply.sessionsTruncated == true)
  }

  @Test func pagesAndFilesAppearOnlyWhenAllowedAndAskedFor() {
    var world = World()
    #expect(world.handler().reply(to: request(from: afternoon.from, to: afternoon.to)).pagesAndFiles == nil)
    world.places = [TimeWarpSpanRecord(kind: .page, source: .front, value: "https://example.com/docs", title: "Docs", appBundleId: "com.apple.Safari",
                                       startMs: afternoon.from, endMs: afternoon.from + 21 * 60_000)]
    let reply = world.handler().reply(to: request(from: afternoon.from, to: afternoon.to))
    #expect(reply.pagesAndFiles?.count == 1)
    #expect(reply.pagesAndFiles?.first?.place.url == "https://example.com/docs")
    #expect(reply.pagesAndFiles?.first?.place.title == "Docs")
    #expect(reply.pagesAndFiles?.first?.seconds == 1_260)
    #expect(reply.pagesAndFiles?.first?.place.lastSeen == MCPTime.iso(afternoon.from + 21 * 60_000))
    #expect(reply.pagesAndFilesTruncated == nil)
    #expect(world.handler().reply(to: request(from: afternoon.from, to: afternoon.to, places: false)).pagesAndFiles == nil)
  }

  @Test func unreadableDataIsAnError() {
    var world = World()
    world.readable = false
    #expect(world.handler().reply(to: request(from: afternoon.from, to: afternoon.to)).error == MCPActivityHandler.unreadableMessage)
    world.readable = true
    world.sessions = nil   // the vault locked while sessions were read
    let reply = world.handler().reply(to: request(from: afternoon.from, to: afternoon.to))
    #expect(reply.error == MCPActivityHandler.unreadableMessage && reply.apps == nil)
  }
}

struct MCPActivityPlacesTests {
  private func record(_ kind: TimeWarpItemKind, _ value: String, _ start: Int64, _ end: Int64, source: TimeWarpSource = .front,
                      title: String? = nil) -> TimeWarpSpanRecord {
    TimeWarpSpanRecord(kind: kind, source: source, value: value, title: title, appBundleId: "com.a", startMs: start, endMs: end)
  }

  @Test func timeIsSummedPerItemInsideTheRangeOnly() {
    let records = [record(.page, "https://a", 0, 100, title: "Old"), record(.page, "https://a", 500, 2_000, title: "New"),
                   record(.document, "/b.txt", 900, 1_100), record(.page, "https://outside", 5_000, 6_000)]
    let top = MCPActivityPlaces.top(records, fromMs: 50, toMs: 1_000, limit: 10)
    #expect(top.totals == [.init(kind: .page, value: "https://a", title: "New", ms: 550, lastSeenMs: 1_000),
                           .init(kind: .document, value: "/b.txt", title: nil, ms: 100, lastSeenMs: 1_000)])
    #expect(!top.truncated)
  }

  @Test func onlyWhatWasInFrontCountsAndAppsAndWarpPointsAreNotPlaces() {
    let records = [record(.page, "https://background", 0, 1_000, source: .open), record(.app, "com.a", 0, 1_000),
                   record(.warpPoint, "note", 10, 10, source: .event), record(.window, "Chat with Sam", 0, 400)]
    #expect(MCPActivityPlaces.top(records, fromMs: 0, toMs: 1_000, limit: 10).totals.map(\.value) == ["Chat with Sam"])
  }

  @Test func theLongestComeFirstAndTheRestAreFlagged() {
    let records = (0..<60).map { record(.page, "https://p\($0)", 0, Int64(100 + $0)) }
    let top = MCPActivityPlaces.top(records, fromMs: 0, toMs: 10_000, limit: 50)
    #expect(top.totals.count == 50 && top.truncated)
    #expect(top.totals.first?.value == "https://p59")
    #expect(MCPActivityPlaces.top([], fromMs: 0, toMs: 1, limit: 50).totals.isEmpty)
  }

  @Test func equalTimesAreOrderedByValueSoTheResultIsStable() {
    let records = [record(.page, "https://b", 0, 100), record(.page, "https://a", 0, 100)]
    #expect(MCPActivityPlaces.top(records, fromMs: 0, toMs: 100, limit: 1).totals.map(\.value) == ["https://a"])
  }
}
