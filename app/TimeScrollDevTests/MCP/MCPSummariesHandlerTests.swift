import Foundation
import Testing
@testable import TimeScroll

struct MCPSummariesHandlerTests {
  private static let zone = "America/New_York"

  private static func ms(_ year: Int, _ month: Int, _ day: Int) -> Int64 { SummaryTestTime.ms(year, month, day, zone: zone) }

  private func handler(_ database: SummaryDatabase) -> MCPSummariesHandler {
    var sources = MCPSummariesHandler.Sources.live(database: database)
    sources.calendar = { SummaryTestTime.calendar(Self.zone) }
    return MCPSummariesHandler(sources: sources)
  }

  private func store(_ from: Int64, _ to: Int64, text: String = "text", version: Int = SummaryPrompt.version, in database: SummaryTestDatabase) throws {
    let summary = StoredRangeSummary(startMs: from, endMs: to, model: "llama", promptVersion: version, text: text, createdAtMs: to + 60_000)
    #expect(try database.write { try DB.storeRangeSummary(summary, expectedInvalidations: 0, db: $0) })
  }

  /// A week from Monday 14 December 2026, its first two days, December and 2026.
  private func filled() throws -> SummaryTestDatabase {
    let database = try SummaryTestDatabase()
    try store(Self.ms(2026, 12, 14), Self.ms(2026, 12, 15), text: "monday", in: database)
    try store(Self.ms(2026, 12, 15), Self.ms(2026, 12, 16), text: "tuesday", in: database)
    try store(Self.ms(2026, 12, 14), Self.ms(2026, 12, 21), text: "week", in: database)
    try store(Self.ms(2026, 12, 1), Self.ms(2027, 1, 1), text: "month", in: database)
    try store(Self.ms(2026, 1, 1), Self.ms(2027, 1, 1), text: "year", in: database)
    return database
  }

  private func texts(_ database: SummaryDatabase, _ from: Int64, _ to: Int64, _ period: MCPBridge.SummaryPeriod? = nil) -> [String]? {
    handler(database).reply(to: .init(fromMs: from, toMs: to, period: period)).summaries?.map(\.text)
  }

  @Test func nothingSavedIsAnEmptyAnswer() throws {
    let reply = handler(try SummaryTestDatabase()).reply(to: .init(fromMs: 0, toMs: 1, period: nil))
    #expect(reply.error == nil && reply.kind == MCPBridge.Kind.summaries)
    #expect(reply.summaries?.isEmpty == true && reply.truncated == nil)
  }

  @Test func onlySummariesEntirelyInsideTheRangeAreReturned() throws {
    let database = try filled()
    #expect(texts(database, Self.ms(2026, 12, 14), Self.ms(2026, 12, 15)) == ["monday"])
    #expect(texts(database, Self.ms(2026, 12, 14), Self.ms(2026, 12, 21)) == ["monday", "week", "tuesday"])
    #expect(texts(database, Self.ms(2026, 12, 14) + 1, Self.ms(2026, 12, 21)) == ["tuesday"])
    #expect(texts(database, Self.ms(2026, 12, 14), Self.ms(2026, 12, 15) - 1) == [])
  }

  @Test func eachPeriodCanBeAskedForAlone() throws {
    let database = try filled()
    let year = (Self.ms(2026, 1, 1), Self.ms(2027, 1, 1))
    #expect(texts(database, year.0, year.1, .day) == ["monday", "tuesday"])
    #expect(texts(database, year.0, year.1, .week) == ["week"])
    #expect(texts(database, year.0, year.1, .month) == ["month"])
    #expect(texts(database, year.0, year.1, .year) == ["year"])
    #expect(texts(database, year.0, year.1)?.count == 5)
  }

  @Test func clockChangeDaysAreStillDays() throws {
    let database = try SummaryTestDatabase()
    try store(Self.ms(2026, 3, 8), Self.ms(2026, 3, 9), text: "23 hours", in: database)
    try store(Self.ms(2026, 11, 1), Self.ms(2026, 11, 2), text: "25 hours", in: database)
    #expect(texts(database, Self.ms(2026, 1, 1), Self.ms(2027, 1, 1), .day) == ["23 hours", "25 hours"])
  }

  @Test func aPeriodFromAnotherTimeZoneIsReturnedWithoutAPeriod() throws {
    let database = try SummaryTestDatabase()
    try store(SummaryTestTime.ms(2026, 12, 15), SummaryTestTime.ms(2026, 12, 16), in: database)
    let reply = handler(database).reply(to: .init(fromMs: Self.ms(2026, 12, 14), toMs: Self.ms(2026, 12, 17), period: nil))
    #expect(reply.summaries?.count == 1 && reply.summaries?.first?.period == nil)
    #expect(texts(database, Self.ms(2026, 12, 14), Self.ms(2026, 12, 17), .day) == [])
  }

  @Test func detailsAreFilledInAndOlderPromptsFlagged() throws {
    let database = try SummaryTestDatabase()
    let (from, to) = (Self.ms(2026, 12, 14), Self.ms(2026, 12, 15))
    try store(from, to, version: SummaryPrompt.version - 1, in: database)
    let summary = try #require(handler(database).reply(to: .init(fromMs: from, toMs: to, period: nil)).summaries?.first)
    #expect(summary.from == MCPTime.iso(from) && summary.to == MCPTime.iso(to))
    #expect(summary.link == TimeScrollLink.moment(from))
    #expect(summary.model == "llama" && summary.createdAt == MCPTime.iso(to + 60_000))
    #expect(summary.period == .day && summary.isOutdated)
    try store(from, to, in: database)
    #expect(handler(database).reply(to: .init(fromMs: from, toMs: to, period: nil)).summaries?.first?.isOutdated == false)
  }

  @Test func theLimitAppliesAfterThePeriodFilterAndIsFlagged() throws {
    let calendar = SummaryTestTime.calendar(Self.zone)
    let start = Date(timeIntervalSince1970: TimeInterval(Self.ms(2026, 1, 1)) / 1000)
    let days = (0...MCPSummariesHandler.maxSummaries + 1).map {
      Int64(calendar.date(byAdding: .day, value: $0, to: start)!.timeIntervalSince1970 * 1000)
    }
    let database = try SummaryTestDatabase()
    for (from, to) in zip(days, days.dropFirst()) { try store(from, to, in: database) }
    let all = handler(database).reply(to: .init(fromMs: days[0], toMs: days.last!, period: .day))
    #expect(all.summaries?.count == MCPSummariesHandler.maxSummaries && all.truncated == true)
    let exact = handler(database).reply(to: .init(fromMs: days[1], toMs: days.last!, period: .day))
    #expect(exact.summaries?.count == MCPSummariesHandler.maxSummaries && exact.truncated == nil)
    #expect(texts(database, days[0], days.last!, .month) == [])
  }

  @Test func aLockedDatabaseIsAnError() throws {
    let database = try filled()
    database.isLocked = true
    let reply = handler(database).reply(to: .init(fromMs: 0, toMs: Self.ms(2027, 1, 1), period: nil))
    #expect(reply.error == MCPSummariesHandler.unreadableMessage && reply.summaries == nil)
  }
}
