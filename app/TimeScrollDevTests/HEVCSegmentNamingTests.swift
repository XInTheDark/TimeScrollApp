import Foundation
import Testing
@testable import TimeScroll

struct HEVCSegmentNamingTests {
  private let start: Int64 = 1_800_000_000_000 - (1_800_000_000_000 % 60_000)

  private final class Tags: @unchecked Sendable {
    var next = 0
    func make() -> String { next += 1; return "t\(next)" }
  }

  private func naming(_ tags: Tags = Tags()) -> HEVCSegmentNaming {
    HEVCSegmentNaming(segmentMs: 60_000, base: { "seg-\($0)" }, makeTag: tags.make)
  }

  private func key(_ startMs: Int64, encrypt: Bool = true, width: Int = 640, height: Int = 360) -> HEVCSegmentNaming.Key {
    .init(startMs: startMs, encrypt: encrypt, width: width, height: height)
  }

  @Test func framesOfOneSegmentShareAStem() {
    let n = naming()
    let a = n.stem(for: key(start), timestampMs: start + 1_000)
    let b = n.stem(for: key(start), timestampMs: start + 30_000)
    #expect(a == b)
    #expect(a == "seg-\(start)-t1")
  }

  @Test func eachChangeOfSizeVaultOrMinuteOpensANewStem() {
    let n = naming()
    let first = n.stem(for: key(start), timestampMs: start + 1_000)
    let resized = n.stem(for: key(start, width: 320, height: 180), timestampMs: start + 2_000)
    let plain = n.stem(for: key(start, encrypt: false, width: 320, height: 180), timestampMs: start + 3_000)
    let back = n.stem(for: key(start), timestampMs: start + 4_000)
    let next = n.stem(for: key(start + 60_000), timestampMs: start + 61_000)
    #expect(Set([first, resized, plain, back, next]).count == 5, "returning to an earlier size must not reuse its name")
  }

  @Test func lastMillisecondFrameClosesTheSegment() {
    let n = naming()
    let a = n.stem(for: key(start), timestampMs: start + 59_999)
    let b = n.stem(for: key(start), timestampMs: start + 59_999)
    #expect(a != b)
  }

  @Test func expiryCloseOnlyAfterTheMinute() {
    let n = naming()
    let a = n.stem(for: key(start), timestampMs: start + 10_000)
    #expect(n.closeIfExpired(nowMs: start + 59_000) == nil)
    #expect(n.stem(for: key(start), timestampMs: start + 20_000) == a)
    #expect(n.closeIfExpired(nowMs: start + 60_000) == a)
    #expect(n.closeIfExpired(nowMs: start + 61_000) == nil, "already closed")
    #expect(n.stem(for: key(start), timestampMs: start + 59_500) != a)
  }

  @Test func closeAllForcesANewStem() {
    let n = naming()
    let a = n.stem(for: key(start), timestampMs: start + 1_000)
    n.closeAll()
    #expect(n.stem(for: key(start), timestampMs: start + 2_000) != a)
  }

  @Test func randomTagsDiffer() {
    let tags = Set((0..<100).map { _ in HEVCSegmentNaming.randomTag() })
    #expect(tags.count == 100)
    #expect(tags.allSatisfy { $0.count == 8 })
  }

  @Test func taggedNamesStillParseAsSegments() {
    let url = URL(fileURLWithPath: "/tmp/seg-2026-11-15-10-04-00-d3-ab12cd34.tse")
    #expect(OrphanSegmentPlanner.stem(ofFileName: url.lastPathComponent) == "seg-2026-11-15-10-04-00-d3-ab12cd34")
    #expect(HEVCFrameExtractor.startFromSegmentURL(url) == TimelapseSegmentTime.startMs(for: url))
    #expect(HEVCFrameExtractor.startFromSegmentURL(url) != nil)
  }
}
