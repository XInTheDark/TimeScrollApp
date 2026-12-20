import AppKit
import Testing
@testable import TimeScroll

struct TimelineSearchMarksTests {
  private func mark(_ time: Int64, _ row: String = "a") -> TimelineSearchMarks.Mark {
    TimelineSearchMarks.Mark(timeMs: time, rowID: row, screenIndex: 0)
  }

  @Test func onlyMarksInsideTheLoadedRowsArePlaced() {
    let marks = TimelineSearchMarks(marks: [mark(300), mark(100), mark(50), mark(900)], loaded: 100...500, x: { CGFloat($0) })
    #expect(marks.xs == [100, 300])
    #expect(TimelineSearchMarks(marks: [mark(1)], loaded: nil, x: { CGFloat($0) }).xs.isEmpty)
    #expect(marks.indices(from: 150, to: 400) == 1..<2)
  }

  @Test func dotsAreClickedAtTheBottom() {
    let marks = TimelineSearchMarks(marks: [mark(100, "a"), mark(108, "b")], loaded: 0...500, x: { CGFloat($0) })
    let y = 100 - TimelineSearchMarks.dotInset
    #expect(marks.hit(NSPoint(x: 101, y: y), height: 100)?.rowID == "a")
    #expect(marks.hit(NSPoint(x: 107, y: y), height: 100)?.rowID == "b")
    #expect(marks.hit(NSPoint(x: 200, y: y), height: 100) == nil)
    // Higher up, a click scrubs the timeline as before.
    #expect(marks.hit(NSPoint(x: 100, y: 50), height: 100) == nil)
  }

  @Test func eachVisitHasOneMark() {
    var row = SearchRow(id: "r", tier: 2, order: 0)
    for time: Int64 in [0, 1_000, 9_000_000] { row.insert(SearchFixtures.screen(time + 1, at: time)) }
    let marks = TimelineSearchMarks.marks(of: [row])
    #expect(marks.map(\.timeMs) == [9_000_000, 1_000])
    #expect(marks.map(\.screenIndex) == [0, 1])
  }
}
