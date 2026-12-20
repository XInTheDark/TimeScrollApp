import CoreGraphics
import Foundation
import Testing
@testable import TimeScroll

/// Where capture times sit on the timeline's x axis, linear and compressed.
@MainActor
struct TimelineAxisLayoutTests {
  private func layout(_ times: [Int64], compressed: Bool, msPerPoint: Double = 1_000) -> TimelineAxisLayout {
    TimelineAxisLayout(timesAsc: times, isCompressed: compressed, msPerPoint: msPerPoint)
  }

  @Test func emptyTimelineHasOnlyItsTrailingPadding() {
    for compressed in [true, false] {
      let empty = layout([], compressed: compressed)
      #expect(empty.contentWidth == TimelineAxisLayout.trailingPadding)
      #expect(empty.x(for: 5_000) == 0)
      #expect(empty.time(atX: 40) == 0)
      #expect(empty.times(from: 0, through: 10_000).isEmpty)
    }
  }

  @Test func oneCaptureSitsAtTheOrigin() {
    for compressed in [true, false] {
      let one = layout([7_000], compressed: compressed)
      #expect(one.x(for: 7_000) == 0)
      #expect(one.x(for: 99_000) == 0)
      #expect(one.time(atX: 500) == 7_000)
      #expect(one.contentWidth == TimelineAxisLayout.trailingPadding)
    }
  }

  @Test func linearAxisIsProportionalToTime() {
    let linear = layout([10_000, 20_000, 70_000], compressed: false)
    #expect(linear.x(for: 10_000) == 0)
    #expect(linear.x(for: 20_000) == 10)
    #expect(linear.x(for: 45_000) == 35)
    #expect(linear.x(for: 5_000) == 0)
    #expect(linear.time(atX: 35) == 45_000)
    #expect(linear.contentWidth == 60 + TimelineAxisLayout.trailingPadding)
  }

  @Test func linearTimeLookupClampsToTheLoadedRange() {
    let linear = layout([10_000, 70_000], compressed: false)
    #expect(linear.time(atX: -50) == 10_000)
    #expect(linear.time(atX: 9_999) == 70_000)
  }

  @Test func compressedAxisCapsLongGaps() {
    // 5 s apart is 5 pt; the hour-long gap is capped at the compressed gap width.
    let compressed = layout([0, 5_000, 3_605_000, 3_610_000], compressed: true)
    let gap = TimelineAxisLayout.compressedGapWidth
    #expect(compressed.positionsAsc == [0, 5, 5 + gap, 10 + gap])
    #expect(compressed.contentWidth == 10 + gap + TimelineAxisLayout.trailingPadding)
  }

  @Test func compressedAxisInterpolatesInsideAGapBothWays() {
    let compressed = layout([0, 5_000, 3_605_000], compressed: true)
    let gap = TimelineAxisLayout.compressedGapWidth
    let middle: Int64 = 5_000 + 1_800_000
    #expect(compressed.x(for: middle) == 5 + gap / 2)
    #expect(compressed.time(atX: 5 + gap / 2) == middle)
    #expect(compressed.x(for: -1) == 0)
    #expect(compressed.x(for: 9_999_999) == 5 + gap)
    #expect(compressed.time(atX: 9_999) == 3_605_000)
  }

  @Test func everyCaptureRoundTripsThroughItsPosition() {
    let times: [Int64] = [0, 900, 4_000, 4_100, 900_000, 905_000, 86_400_000]
    for compressed in [true, false] {
      let axis = layout(times, compressed: compressed, msPerPoint: 100)
      // Captures closer than the axis can resolve share a position; the rest come back exactly.
      for time in times where axis.x(for: time) != axis.x(for: time - 1) || time == 0 {
        #expect(axis.time(atX: axis.x(for: time)) == time)
      }
    }
  }

  @Test func msPerPointBelowOneIsTreatedAsOne() {
    #expect(layout([0, 100], compressed: false, msPerPoint: 0).x(for: 100) == 100)
  }

  @Test func timesInARangeAreInclusiveAndAscending() {
    let axis = layout([10, 20, 30, 40], compressed: true)
    #expect(axis.times(from: 20, through: 30) == [20, 30])
    #expect(axis.times(from: 0, through: 15) == [10])
    #expect(axis.times(from: 41, through: 99).isEmpty)
    #expect(axis.times(from: 30, through: 20).isEmpty)
  }

  @Test func hugeHistoryStaysMonotonic() {
    let times = (0..<100_000).map { Int64($0) * 7_000 }
    for compressed in [true, false] {
      let axis = layout(times, compressed: compressed)
      #expect(axis.positionsAsc.count == times.count)
      #expect(zip(axis.positionsAsc, axis.positionsAsc.dropFirst()).allSatisfy { $0 <= $1 })
      #expect(axis.time(atX: axis.x(for: times[54_321])) == times[54_321])
    }
  }
}
