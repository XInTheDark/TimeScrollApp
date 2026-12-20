import Foundation
import Testing
@testable import TimeScroll

/// Names, dates and filter choices shown with results.
struct SearchPresentationTests {
  private typealias F = SearchFixtures
  private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Copenhagen")!
    return calendar
  }()

  private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
  }

  @Test func rowsAreNamedAfterThePageOrFile() {
    var row = SearchRow(id: "r", item: F.page("https://skylane.example/flights", title: "Flights"), tier: 0, order: 0)
    row.insert(F.screen(1, app: "com.apple.Safari"))
    let text = SearchRowText(row: row)
    #expect(text.title == "Flights")
    #expect(text.address?.contains("skylane.example/flights") == true)
    #expect(text.snippet == text.address)

    var file = SearchRow(id: "f", item: TimeWarpSearchHit(kind: .document, value: "/Users/me/a.pdf", title: nil,
                                                          appBundleId: "com.a", lastSeenMs: 0), tier: 2, order: 0)
    file.insert(F.screen(2))
    #expect(SearchRowText(row: file, homeDirectory: "/Users/me").address == "~/a.pdf")
  }

  @Test func rowsWithoutAPageAreNamedAfterTheApp() {
    var row = SearchRow(id: "r", tier: 2, order: 0)
    row.addMatch(F.line("Lisbon trip", query: "lisbon")!, from: F.screen(1, app: "Notes"), tier: 2)
    #expect(SearchRowText(row: row).title == "Notes")
    #expect(SearchRowText(row: row).snippet == "Lisbon trip")

    let tab = SearchRow(id: "t", item: F.page("https://maps.example/x", app: "com.b", wasInFront: false), tier: 0, order: 0)
    #expect(SearchRowText(row: tab, appName: { _ in "Safari" }).snippet == "Open in Safari")
  }

  @Test func datesAreRelativeForTodayAndYesterdayOnly() {
    let now = date(2026, 12, 10, 15)
    let text = { (when: Date) in
      SearchDateText.text(Int64(when.timeIntervalSince1970 * 1000), now: now, calendar: self.calendar,
                          locale: Locale(identifier: "en_GB"))
    }
    #expect(text(date(2026, 12, 10, 9)) == "Today 09:00")
    #expect(text(date(2026, 12, 9, 23)) == "Yesterday 23:00")
    #expect(text(date(2026, 12, 7, 16)).contains("7 Dec"))
    #expect(text(date(2025, 12, 7, 16)).contains("2025"))
  }

  @Test func timeChoicesFollowTheCalendarAcrossClockChanges() {
    // The week holding the end of summer time in Copenhagen has a 25 hour day.
    let now = date(2026, 10, 28, 10)
    let week = SearchTimePreset.week.dates(now: now, calendar: calendar)
    #expect(week.start == date(2026, 10, 22, 0))
    #expect(week.end == nil)
    let yesterday = SearchTimePreset.yesterday.dates(now: date(2026, 10, 26, 1), calendar: calendar)
    #expect(yesterday.start == date(2026, 10, 25, 0))
    #expect(yesterday.end! < date(2026, 10, 26, 0))
    #expect(yesterday.end!.timeIntervalSince(yesterday.start!) > 24 * 3600)
    #expect(SearchTimePreset.matching(start: week.start, end: week.end, now: now, calendar: calendar) == .week)
    #expect(SearchTimePreset.matching(start: nil, end: nil, now: now, calendar: calendar) == .any)
    #expect(SearchTimePreset.matching(start: now, end: nil, now: now, calendar: calendar) == nil)
  }

  @Test func theTypeChoiceReadsBackFromTheFilters() {
    var filters = SearchFilters()
    #expect(filters.media == .all)
    for media in SearchFilters.Media.allCases {
      filters.apply(media)
      #expect(filters.media == media)
    }
    filters.captureKinds = [.screen]
    filters.audioSourceKinds = [.system]
    #expect(filters.media == nil)
  }

  @Test func appCountsAreMostFirstThenByName() {
    let rows = ["b", "a", "c", "c"].enumerated().map { index, app in
      var row = SearchRow(id: "\(index)", tier: 2, order: index)
      row.insert(F.screen(Int64(index), app: app))
      return row
    }
    #expect(SearchAppCount.counts(of: rows).map(\.bundleId) == ["c", "a", "b"])
    #expect(SearchAppCount.counts(of: []).isEmpty)
  }
}
