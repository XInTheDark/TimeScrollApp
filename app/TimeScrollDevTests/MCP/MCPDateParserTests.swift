import Foundation
import Testing
@testable import TimeScroll

struct MCPDateParserTests {
  private let singapore = TimeZone(identifier: "Asia/Singapore")!
  private let newYork = TimeZone(identifier: "America/New_York")!

  @Test func aTimeWithAnOffsetIgnoresTheUsersZone() {
    let expected = Int64(1_797_406_800_000)   // 2026-12-16T07:40:00Z
    #expect(MCPDateParser.momentMs("2026-12-16T15:40:00+08:00", timeZone: newYork) == expected)
    #expect(MCPDateParser.momentMs("2026-12-16T07:40:00Z", timeZone: singapore) == expected)
    #expect(MCPDateParser.momentMs("2026-12-16T07:40:00.250Z", timeZone: singapore) == expected + 250)
  }

  @Test func aTimeWithoutAnOffsetIsInTheUsersZone() {
    let expected = Int64(1_797_406_800_000)
    #expect(MCPDateParser.momentMs("2026-12-16T15:40:00", timeZone: singapore) == expected)
    #expect(MCPDateParser.momentMs("2026-12-16T15:40", timeZone: singapore) == expected)
    #expect(MCPDateParser.momentMs("2026-12-16 15:40", timeZone: singapore) == expected)
    #expect(MCPDateParser.momentMs("  2026-12-16T15:40:00  ", timeZone: singapore) == expected)
    #expect(MCPDateParser.momentMs("2026-12-16T02:40:00", timeZone: newYork) == expected)
  }

  @Test func aPlainDateIsNotAMoment() {
    #expect(MCPDateParser.momentMs("2026-12-16", timeZone: singapore) == nil)
    #expect(MCPDateParser.momentMs("yesterday", timeZone: singapore) == nil)
    #expect(MCPDateParser.momentMs("", timeZone: singapore) == nil)
    #expect(MCPDateParser.momentMs("2026-13-40T99:00:00", timeZone: singapore) == nil)
  }

  @Test func aPlainDateCoversItsWholeLocalDay() {
    let start = Int64(1_797_350_400_000)   // 2026-12-16T00:00:00+08:00
    #expect(MCPDateParser.dateMs("2026-12-16", endOfDay: false, timeZone: singapore) == start)
    #expect(MCPDateParser.dateMs("2026-12-16", endOfDay: true, timeZone: singapore) == start + 86_400_000 - 1)
    #expect(MCPDateParser.dateMs("2026-12-16T15:40:00", endOfDay: true, timeZone: singapore) == Int64(1_797_406_800_000))
    #expect(MCPDateParser.dateMs("next week", endOfDay: false, timeZone: singapore) == nil)
  }

  @Test func aDayWithAClockChangeIsNot24Hours() throws {
    // 2026-03-08 in New York loses an hour, 2026-11-01 gains one.
    let springStart = try #require(MCPDateParser.dateMs("2026-03-08", endOfDay: false, timeZone: newYork))
    let springEnd = try #require(MCPDateParser.dateMs("2026-03-08", endOfDay: true, timeZone: newYork))
    #expect(springEnd - springStart + 1 == Int64(23 * 3_600_000))
    let autumnStart = try #require(MCPDateParser.dateMs("2026-11-01", endOfDay: false, timeZone: newYork))
    let autumnEnd = try #require(MCPDateParser.dateMs("2026-11-01", endOfDay: true, timeZone: newYork))
    #expect(autumnEnd - autumnStart + 1 == Int64(25 * 3_600_000))
  }
}
