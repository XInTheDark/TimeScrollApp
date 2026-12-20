import Foundation
import Testing
@testable import TimeScroll

struct TimeWarpSearchTests {
  private let database: TimeWarpTestDatabase

  init() throws {
    database = try TimeWarpTestDatabase()
    database.add("https://github.com/acme/api/pull/42", title: "Retry card tokens", app: "com.google.Chrome", start: 1_000, end: 61_000)
    database.add("https://github.com/acme/web", title: "acme/web", app: "com.apple.Safari", start: 100_000, end: 101_000)
    database.add("/Users/x/Plans/Q3_100%.md", kind: .document, app: "com.apple.TextEdit", start: 200_000, end: 260_000)
    database.add("Launch review", kind: .window, app: "com.apple.Notes", start: 300_000, end: 360_000)
    database.add("com.apple.Notes", kind: .app, app: "com.apple.Notes", start: 300_000, end: 360_000)
    database.add("github notes", kind: .warpPoint, source: .event, app: nil, start: 400_000, end: 400_000)
  }

  private func search(_ text: String, apps: [String] = [], from: Int64? = nil, to: Int64? = nil) -> [TimeWarpSearchHit] {
    DB.timeWarpSearch(TimeWarpSearchQuery(text, appBundleIds: apps, startMs: from, endMs: to), limit: 30, db: database.db)
  }

  @Test func queryKeepsPunctuationAndPhrases() {
    #expect(TimeWarpSearchQuery.terms(in: #"github.com/acme "card tokens"  x"#) == ["github.com/acme", "card tokens", "x"])
    #expect(TimeWarpSearchQuery.terms(in: "  ") == [])
    #expect(TimeWarpSearchQuery.pattern("100%_a") == #"%100\%\_a%"#)
  }

  @Test func matchesAddressesAndTitlesNewestFirst() {
    #expect(search("github").map(\.value) == ["https://github.com/acme/web", "https://github.com/acme/api/pull/42"])
    #expect(search("RETRY").map(\.value) == ["https://github.com/acme/api/pull/42"])
    // Terms may be split between the address and the title; all must appear.
    #expect(search("pull card").map(\.value) == ["https://github.com/acme/api/pull/42"])
    #expect(search("github nothing").isEmpty)
    #expect(search("launch").map(\.kind) == [.window])
  }

  @Test func wildcardsAreTakenLiterally() {
    #expect(search("100%").map(\.kind) == [.document])
    #expect(search("1_0%").isEmpty)
  }

  @Test func appAndTimeFiltersApply() {
    #expect(search("github", apps: ["com.apple.Safari"]).map(\.value) == ["https://github.com/acme/web"])
    #expect(search("github", to: 50_000).map(\.value) == ["https://github.com/acme/api/pull/42"])
    #expect(search("github", from: 50_000).map(\.value) == ["https://github.com/acme/web"])
  }

  @Test func appsAndWarpPointsAreNotPages() {
    #expect(search("com.apple.Notes").isEmpty)
    #expect(search("notes").isEmpty)
  }

  @Test func repeatVisitsAreOneHitShownWhenLastInFront() {
    database.add("https://github.com/acme/api/pull/42", title: "Retry card tokens (merged)", app: "com.google.Chrome",
                 start: 500_000, end: 510_000)
    database.add("https://github.com/acme/api/pull/42", source: .open, app: "com.google.Chrome", start: 900_000, end: 910_000)
    let hits = search("pull")
    #expect(hits.count == 1)
    #expect(hits.first?.lastSeenMs == 500_000)
    #expect(hits.first?.title == "Retry card tokens (merged)")
  }

  /// Many matching strings take the newest-first walk instead of the index lookup.
  @Test func commonWordsGiveTheNewestUpToTheLimit() {
    let many = DB.timeWarpSearchLookupLimit + 50
    for index in 0..<many {
      database.add("https://example.com/page/\(index)", start: 1_000_000 + Int64(index) * 1_000, end: 1_000_500 + Int64(index) * 1_000)
    }
    let hits = search("example.com/page")
    #expect(hits.count == DB.timeWarpSearchLimit)
    #expect(hits.first?.value == "https://example.com/page/\(many - 1)")
    #expect(hits.last?.value == "https://example.com/page/\(many - DB.timeWarpSearchLimit)")
    #expect(search("example.com/page/7", to: 1_009_000).map(\.value) == ["https://example.com/page/7"])
  }
}
