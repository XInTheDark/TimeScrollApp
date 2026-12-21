import Foundation
import Testing
@testable import TimeScroll

/// A segment's file name gives its start in the local time it was recorded in. Read back in
/// another time zone it is hours off, which showed the wrong frame or none.
struct HEVCSegmentStartTests {
  private static let minute: Int64 = 60_000
  /// 10:04:00 on some day, on the minute.
  private static let start: Int64 = 1_797_406_800_000 / minute * minute
  private static let frame = start + 23_500

  @Test func aNameThatAgreesWithTheFrameIsUsed() {
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start, frameMs: Self.frame) == Self.start)
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start, frameMs: Self.start) == Self.start)
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start, frameMs: Self.start + Self.minute - 1) == Self.start)
  }

  /// The Mac moved to another time zone since: the name now reads hours before or after.
  @Test func aNameReadInAnotherTimeZoneGivesWayToTheFramesOwnMinute() {
    for hours in [-12, -7, -1, 1, 5, 9] as [Int64] {
      let shifted = Self.start + hours * 60 * Self.minute
      #expect(HEVCFrameExtractor.segmentStart(nameStart: shifted, frameMs: Self.frame) == Self.start)
    }
    // Zones a quarter or half hour apart as well.
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start + 30 * Self.minute, frameMs: Self.frame) == Self.start)
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start - 45 * Self.minute, frameMs: Self.frame) == Self.start)
  }

  /// The hour that happens twice when clocks go back: both are named alike, and the name reads
  /// as the first of them.
  @Test func theRepeatedHourIsReadFromTheFrame() {
    let secondPass = Self.frame + 60 * Self.minute
    #expect(HEVCFrameExtractor.segmentStart(nameStart: Self.start, frameMs: secondPass) == Self.start + 60 * Self.minute)
  }

  @Test func aFileWithNoTimeInItsNameStartsAtItsFrame() {
    #expect(HEVCFrameExtractor.segmentStart(nameStart: nil, frameMs: Self.frame) == Self.frame)
  }
}
