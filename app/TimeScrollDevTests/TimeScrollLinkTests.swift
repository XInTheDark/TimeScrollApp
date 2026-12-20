import Foundation
import Testing
@testable import TimeScroll

struct TimeScrollLinkTests {
  private let now: Int64 = 1_797_000_000_000

  private func parse(_ text: String) -> TimeScrollLink? {
    URL(string: text).flatMap { TimeScrollLink(url: $0, nowMs: now) }
  }

  @Test func aLinkRoundTrips() {
    let text = TimeScrollLink.moment(1_796_999_000_000)
    #expect(text == "timescroll://moment?t=1796999000000")
    #expect(parse(text) == .moment(timeMs: 1_796_999_000_000))
  }

  @Test func schemeAndHostIgnoreCase() {
    #expect(parse("TimeScroll://Moment?t=1796999000000") == .moment(timeMs: 1_796_999_000_000))
  }

  @Test func otherSchemesAndHostsAreRefused() {
    #expect(parse("https://moment?t=1796999000000") == nil)
    #expect(parse("timescroll://search?t=1796999000000") == nil)
    #expect(parse("timescroll://search?q=secret") == nil)
    #expect(parse("timescroll:moment?t=1796999000000") == nil)
  }

  @Test func theTimeMustBeAWholeNumber() {
    #expect(parse("timescroll://moment") == nil)
    #expect(parse("timescroll://moment?t=") == nil)
    #expect(parse("timescroll://moment?t=yesterday") == nil)
    #expect(parse("timescroll://moment?t=1796999000000.5") == nil)
    #expect(parse("timescroll://moment?t=99999999999999999999999") == nil)
  }

  @Test func timesOutsideTheAppsLifetimeAreRefused() {
    #expect(parse("timescroll://moment?t=\(TimeScrollLink.earliestMs - 1)") == nil)
    #expect(parse("timescroll://moment?t=\(TimeScrollLink.earliestMs)") != nil)
    #expect(parse("timescroll://moment?t=\(now + 86_400_000)") != nil)
    #expect(parse("timescroll://moment?t=\(now + 86_400_001)") == nil)
    #expect(parse("timescroll://moment?t=-5") == nil)
  }

  @Test func otherQueryItemsAreIgnored() {
    #expect(parse("timescroll://moment?q=delete&t=1796999000000&run=1") == .moment(timeMs: 1_796_999_000_000))
    #expect(parse("timescroll://moment/extra/path?t=1796999000000#frag") == .moment(timeMs: 1_796_999_000_000))
  }
}
