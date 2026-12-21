import Foundation
import Testing
@testable import TimeScroll

struct TimeWarpTitlesTests {
  private let page = TimeWarpItem(kind: .page, value: "https://a.com/", title: "Loading…")

  private func titled(_ title: String) -> TimeWarpItem {
    TimeWarpItem(kind: .page, value: "https://a.com/", title: title)
  }

  private func opened(_ tracker: inout TimeWarpSpanTracker) {
    for case let .open(slot, start) in tracker.observeFront(appBundleId: "com.a", item: page, nowMs: 0, endMs: 0) {
      tracker.didOpen(slot, start: start, id: slot == .frontItem ? 7 : 8)
    }
  }

  @Test func theFirstNewTitleIsWrittenAtOnceAndLaterOnesAreRationed() {
    var tracker = TimeWarpSpanTracker()
    opened(&tracker)
    let first = tracker.observeFront(appBundleId: "com.a", item: titled("Inbox"), nowMs: 1_000, endMs: 1_000)
    #expect(first == [.retitle(id: 7, title: "Inbox")])
    let soon = tracker.observeFront(appBundleId: "com.a", item: titled("Draft"), nowMs: 2_000, endMs: 2_000)
    #expect(soon.isEmpty)
    let later = 1_000 + TimeWarpSpanTracker.retitleIntervalMs
    let again = tracker.observeFront(appBundleId: "com.a", item: titled("Sent"), nowMs: later, endMs: later)
    #expect(again == [.retitle(id: 7, title: "Sent")])
  }

  @Test func aRationedTitleIsWrittenWhenTheSpanEnds() {
    var tracker = TimeWarpSpanTracker()
    opened(&tracker)
    _ = tracker.observeFront(appBundleId: "com.a", item: titled("Inbox"), nowMs: 1_000, endMs: 1_000)
    _ = tracker.observeFront(appBundleId: "com.a", item: titled("Draft"), nowMs: 2_000, endMs: 2_000)
    let actions = tracker.pauseFront(endMs: 3_000)
    #expect(actions.first == .retitle(id: 7, title: "Draft"))
  }

  @Test func openItemsTakeNewTitlesWithoutStartingOver() {
    var tracker = TimeWarpSpanTracker()
    for case let .open(slot, start) in tracker.replaceOpenItems(appBundleId: "com.a", items: [page], nowMs: 0) {
      tracker.didOpen(slot, start: start, id: 3)
    }
    let actions = tracker.replaceOpenItems(appBundleId: "com.a", items: [titled("Inbox")], nowMs: 1_000)
    #expect(actions == [.retitle(id: 3, title: "Inbox")])
  }

  @Test(arguments: [
    ("⠋ build — Notes", "build"),
    ("✳ Refactor", "Refactor"),
    ("(12) Inbox", "Inbox"),
    ("general (Channel) - Acme - 2 new items", "general (Channel) - Acme"),
    ("Plan.md — Edited", "Plan.md"),
    ("Groceries - Notes", "Groceries"),
  ])
  func windowTitlesLoseWhatChangesWhileTheWindowStays(raw: String, cleaned: String) {
    #expect(TimeWarpWindowTitle.clean(raw, appName: "Notes") == cleaned)
  }

  @Test func titlesThatSayNothingAreDropped() {
    #expect(TimeWarpWindowTitle.clean("Notes", appName: "Notes") == nil)
    #expect(TimeWarpWindowTitle.clean("  ", appName: "Notes") == nil)
    #expect(TimeWarpWindowTitle.clean(nil, appName: nil) == nil)
  }

  @Test func terminalsAndBrowsersRecordNoWindowTitles() {
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "com.apple.Terminal"))
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "com.mitchellh.ghostty"))
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "com.google.Chrome"))
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "company.thebrowser.Browser"))
    #expect(TimeWarpWindowTitle.isRecorded(bundleId: "com.apple.Notes", webBrowsers: []))
  }

  /// A browser no catalog knows still shows page titles, so it is left out like the known ones.
  @Test func anAppThatOpensWebPagesRecordsNoWindowTitles() {
    let browsers: Set<String> = ["com.kagi.kagimacOS", "com.duckduckgo.macos.browser"]
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "com.kagi.kagimacOS", webBrowsers: browsers))
    #expect(!TimeWarpWindowTitle.isRecorded(bundleId: "com.duckduckgo.macos.browser", webBrowsers: browsers))
    #expect(TimeWarpWindowTitle.isRecorded(bundleId: "com.apple.Notes", webBrowsers: browsers))
    #expect(TimeWarpWindowTitle.isRecorded(bundleId: "com.kagi.kagimacOS", webBrowsers: []))
  }

  @Test func theBoundaryIsTheBurstsFirstChangeNotItsNoise() {
    var debounce = TimeWarpDebounce()
    debounce.note(at: 10, marksChange: false)
    #expect(debounce.changeTime == 10)
    debounce.note(at: 11)
    debounce.note(at: 11.2)
    #expect(debounce.changeTime == 11)
  }

  @Test func sameTitledWindowsOfTwoAppsAreListedApart() {
    let records = ["com.a", "com.b"].enumerated().map { index, app in
      TimeWarpSpanRecord(kind: .window, source: .front, value: "Settings", title: nil, appBundleId: app,
                         startMs: Int64(index) * 100_000, endMs: Int64(index) * 100_000 + 90_000)
    }
    let plan = TimeWarpPlanner.plan(records: records, fromMs: 0, toMs: 300_000, scope: .visited)
    let windows = plan.items(in: .windows)
    #expect(windows.count == 2)
    #expect(Set(windows.map(\.id)).count == 2)
  }
}
