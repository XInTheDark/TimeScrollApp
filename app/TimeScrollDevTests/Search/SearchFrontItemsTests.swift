import Foundation
import Testing
@testable import TimeScroll

struct SearchFrontItemsTests {
  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var ranges: [ClosedRange<Int64>] = []
    func note(_ from: Int64, _ to: Int64) { lock.withLock { ranges.append(from...to - 1) } }
    var count: Int { lock.withLock { ranges.count } }
  }

  private static let hour = SearchFrontItems.stretchMs
  private static let day: Int64 = 1_700_000_000_000 / hour * hour

  /// What search did before: one read for the moment itself.
  private func reference(_ database: TimeWarpTestDatabase, _ time: Int64, _ app: String) -> TimeWarpSpanRecord? {
    DB.timeWarpSpans(fromMs: time, toMs: time + 1, db: database.db)
      .filter { $0.source == .front && $0.kind != .app && $0.appBundleId == app }
      .max { $0.startMs < $1.startMs }
  }

  @Test func answersEveryMomentAsAReadOfThatMomentDoes() throws {
    let database = try TimeWarpTestDatabase()
    let t = Self.day, minute: Int64 = 60_000
    database.add("https://a.example/one", start: t + 5 * minute, end: t + 20 * minute)
    database.add("https://a.example/two", start: t + 20 * minute, end: t + 50 * minute)
    // Across the hour, and one that started with another.
    database.add("https://a.example/long", start: t + 50 * minute, end: t + 130 * minute)
    database.add("https://a.example/same-start", start: t + 50 * minute, end: t + 55 * minute)
    database.add("/Users/me/notes.txt", kind: .document, app: "com.b", start: t + 10 * minute, end: t + 70 * minute)
    // Not pages in front: an app, a tab only open, and another app's window.
    database.add("com.a", kind: .app, start: t, end: t + 180 * minute)
    database.add("https://a.example/background", source: .open, start: t, end: t + 180 * minute)
    database.add("Inbox", kind: .window, app: "com.c", start: t + 61 * minute, end: t + 62 * minute)
    // Still in progress when stored.
    database.add("https://a.example/open", start: t + 140 * minute, end: t + 140 * minute, isOpen: true)

    let reads = Reads()
    let items = SearchFrontItems { from, to in
      reads.note(from, to)
      return DB.timeWarpSpans(fromMs: from, toMs: to, db: database.db, frontItemsOnly: true)
    }
    var answered = 0
    for step in stride(from: Int64(-10), through: 200, by: 1) {
      for app in ["com.a", "com.b", "com.c", "com.none"] {
        for time in [t + step * minute, t + step * minute - 1] {
          let found = items.item(atMs: time, appBundleId: app)
          #expect(found == reference(database, time, app), "at \(step) min in \(app)")
          if found != nil { answered += 1 }
        }
      }
    }
    #expect(answered > 300)
    // Minus ten minutes to two hundred is five hours' worth.
    #expect(reads.count == 5)
  }

  @Test func theStretchesKeptAreBoundedAndReadAgainWhenNeeded() {
    let reads = Reads()
    let items = SearchFrontItems { from, to in
      reads.note(from, to)
      return [TimeWarpSpanRecord(kind: .page, source: .front, value: "p\(from)", title: nil, appBundleId: "com.a",
                                 startMs: from, endMs: to - 1)]
    }
    let hours = Int64(SearchFrontItems.maxStretches) + 6
    for hour in 0..<hours {
      #expect(items.item(atMs: hour * Self.hour + 5, appBundleId: "com.a")?.value == "p\(hour * Self.hour)")
    }
    #expect(reads.count == Int(hours))
    // The first hour was dropped when the store filled; the latest is still held.
    #expect(items.item(atMs: 5, appBundleId: "com.a")?.value == "p0")
    #expect(reads.count == Int(hours) + 1)
    #expect(items.item(atMs: (hours - 1) * Self.hour + 9, appBundleId: "com.a") != nil)
    #expect(reads.count == Int(hours) + 1)
  }

  @Test func timesBeforeTheEpochFallInTheirOwnHour() {
    let reads = Reads()
    let items = SearchFrontItems { from, to in
      reads.note(from, to)
      #expect(to - from == Self.hour)
      return []
    }
    _ = items.item(atMs: -1, appBundleId: "com.a")
    _ = items.item(atMs: -Self.hour, appBundleId: "com.a")
    _ = items.item(atMs: 0, appBundleId: "com.a")
    #expect(reads.count == 2)
  }
}
