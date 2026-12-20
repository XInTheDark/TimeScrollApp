import Foundation
import Testing
@testable import TimeScroll

struct TimeWarpSpanTrackerTests {
  private let page = TimeWarpItem(kind: .page, value: "https://a.com/")
  private let other = TimeWarpItem(kind: .page, value: "https://b.com/")

  /// Gives every opened span the next id, like the database would.
  private final class FakeStore: TimeWarpSpanStore {
    var nextId: Int64 = 1
    var spans: [Int64: (start: TimeWarpSpanStart, endMs: Int64, isOpen: Bool)] = [:]
    /// Each apply, so tests can check what was written together.
    var batches: [[TimeWarpWrite]] = []

    func timeWarpApply(_ writes: [TimeWarpWrite]) -> [Int64?] {
      batches.append(writes)
      return writes.map { write in
        switch write {
        case let .open(start):
          defer { nextId += 1 }
          spans[nextId] = (start, start.startMs, true)
          return nextId
        case let .close(ids, endMs):
          for id in ids where spans[id]?.isOpen == true {
            spans[id]!.endMs = max(spans[id]!.start.startMs, endMs)
            spans[id]!.isOpen = false
          }
        case let .retitle(id, title):
          if let span = spans[id] { spans[id] = (span.start.titled(title), span.endMs, span.isOpen) }
        default:
          break
        }
        return nil
      }
    }
    func timeWarpCloseAbandonedSpans() {}
    func timeWarpFlush() {}
  }

  private func run(_ tracker: inout TimeWarpSpanTracker, _ store: FakeStore, nowMs: Int64,
                   _ body: (inout TimeWarpSpanTracker) -> [TimeWarpSpanTracker.Action]) {
    let actions = body(&tracker)
    TimeWarpSpanWriter.apply(actions, to: &tracker, store: store)
  }

  @Test func firstObservationOpensAppAndItem() {
    var tracker = TimeWarpSpanTracker()
    let actions = tracker.observeFront(appBundleId: "com.google.Chrome", item: page, nowMs: 100, endMs: 100)
    #expect(actions.count == 2)
    #expect(tracker.start(of: .frontApp)?.item == TimeWarpItem(kind: .app, value: "com.google.Chrome"))
    #expect(tracker.start(of: .frontItem)?.item == page)
  }

  @Test func sameItemAgainDoesNothing() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100) }
    #expect(tracker.observeFront(appBundleId: "com.a", item: page, nowMs: 200, endMs: 200).isEmpty)
  }

  @Test func changingItemClosesOldAtEndAndOpensNew() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100) }
    run(&tracker, store, nowMs: 500) { $0.observeFront(appBundleId: "com.a", item: other, nowMs: 500, endMs: 450) }
    let pageSpan = store.spans.values.first { $0.start.item == page }!
    #expect(pageSpan.isOpen == false)
    #expect(pageSpan.endMs == 450)
    #expect(store.spans.values.contains { $0.start.item == other && $0.isOpen && $0.start.startMs == 500 })
    // The app did not change, so its span continues.
    #expect(store.spans.values.filter { $0.start.item.kind == .app }.count == 1)
  }

  @Test func sameItemInAnotherAppIsANewSpan() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100) }
    run(&tracker, store, nowMs: 200) { $0.observeFront(appBundleId: "com.b", item: page, nowMs: 200, endMs: 200) }
    #expect(store.spans.values.filter { $0.start.item == page }.count == 2)
  }

  @Test func pauseClosesFrontButKeepsOpenItems() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100) }
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.a", items: [page, other], nowMs: 100) }
    run(&tracker, store, nowMs: 300) { $0.pauseFront(endMs: 300) }
    #expect(tracker.start(of: .frontItem) == nil)
    #expect(tracker.openItemSlots.count == 2)
    #expect(store.spans.values.filter { $0.isOpen }.count == 2)
  }

  @Test func replaceOpenItemsDiffs() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.a", items: [page, other], nowMs: 100) }
    let actions = tracker.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 200)
    #expect(actions.count == 1)
    guard case let .close(ids, endMs) = actions.first else { Issue.record("expected close"); return }
    #expect(endMs == 200)
    #expect(ids.count == 1)
    #expect(tracker.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 300).isEmpty)
  }

  @Test func emptyOpenItemsCloseEverythingForThatAppOnly() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.a", items: [page], nowMs: 100) }
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.b", items: [page], nowMs: 100) }
    run(&tracker, store, nowMs: 200) { $0.closeOpenItems(appBundleId: "com.a", endMs: 200) }
    #expect(tracker.openItemSlots == [.open(appBundleId: "com.b", item: page)])
  }

  @Test func closingExcludedAppsEndsOnlyTheirSpans() {
    var tracker = TimeWarpSpanTracker()
    let store = FakeStore()
    run(&tracker, store, nowMs: 100) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100) }
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 100) }
    run(&tracker, store, nowMs: 100) { $0.replaceOpenItems(appBundleId: "com.b", items: [other], nowMs: 100) }
    run(&tracker, store, nowMs: 400) { $0.closeApps(["com.a"], endMs: 300) }
    #expect(tracker.start(of: .frontApp) == nil)
    #expect(tracker.start(of: .frontItem) == nil)
    #expect(tracker.openItemSlots == [.open(appBundleId: "com.b", item: other)])
    let stillOpen = store.spans.values.filter(\.isOpen)
    #expect(stillOpen.count == 1)
    #expect(stillOpen.first?.start.appBundleId == "com.b")
    #expect(store.spans.values.filter { !$0.isOpen }.allSatisfy { $0.endMs == 300 })
    let none = tracker.closeApps([], endMs: 500)
    let unknown = tracker.closeApps(["com.z"], endMs: 500)
    #expect(none.isEmpty)
    #expect(unknown.isEmpty)
  }

  @Test func closeNeverExceedsTheHardLimit() {
    var tracker = TimeWarpSpanTracker(hardLimitMs: 1_500)
    let store = FakeStore()
    run(&tracker, store, nowMs: 0) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 0, endMs: 0) }
    run(&tracker, store, nowMs: 99_000) { $0.stopAll(endMs: 99_000) }
    #expect(store.spans.values.allSatisfy { !$0.isOpen && $0.endMs == 1_500 })
  }

  @Test func longRunningSpansContinueInsteadOfBeingCutAtTheLimit() {
    var tracker = TimeWarpSpanTracker(hardLimitMs: 6_000)
    let store = FakeStore()
    run(&tracker, store, nowMs: 0) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 0, endMs: 0) }
    run(&tracker, store, nowMs: 0) { $0.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 0) }
    // Seen again and again for longer than the limit; every look gives the tracker a chance to roll over.
    for nowMs in stride(from: Int64(1_000), through: 20_000, by: 1_000) {
      run(&tracker, store, nowMs: nowMs) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: nowMs, endMs: nowMs) }
      run(&tracker, store, nowMs: nowMs) { $0.rollOver(nowMs: nowMs, frontEndMs: nowMs) }
    }
    run(&tracker, store, nowMs: 20_000) { $0.stopAll(endMs: 20_000) }

    for item in [page, other, TimeWarpItem(kind: .app, value: "com.a")] {
      let spans = store.spans.values.filter { $0.start.item == item }.sorted { $0.start.startMs < $1.start.startMs }
      #expect(spans.first?.start.startMs == 0)
      #expect(spans.last?.endMs == 20_000, "covered until it stopped, not cut at the limit")
      #expect(spans.allSatisfy { $0.endMs - $0.start.startMs <= 6_000 })
      // Each span ends where the next one starts: no gap and no overlap.
      #expect(zip(spans, spans.dropFirst()).allSatisfy { $0.endMs == $1.start.startMs })
      #expect(spans.dropLast().allSatisfy { $0.start.source == spans[0].start.source && $0.start.appBundleId == "com.a" })
    }
  }

  @Test func rollOverLeavesYoungSpansAlone() {
    var tracker = TimeWarpSpanTracker(hardLimitMs: 6_000)
    let store = FakeStore()
    run(&tracker, store, nowMs: 0) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 0, endMs: 0) }
    #expect(tracker.rollOver(nowMs: tracker.rolloverMs - 1, frontEndMs: tracker.rolloverMs - 1).isEmpty)
    #expect(tracker.start(of: .frontItem)?.startMs == 0)
  }

  @Test func rolledFrontSpansEndBeforeIdleTimeAndOpenItemsAtNow() {
    var tracker = TimeWarpSpanTracker(hardLimitMs: 6_000)
    let store = FakeStore()
    run(&tracker, store, nowMs: 0) { $0.observeFront(appBundleId: "com.a", item: page, nowMs: 0, endMs: 0) }
    run(&tracker, store, nowMs: 0) { $0.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 0) }
    run(&tracker, store, nowMs: 4_000) { $0.rollOver(nowMs: 4_000, frontEndMs: 3_500) }

    let closed = store.spans.values.filter { !$0.isOpen }
    #expect(closed.first { $0.start.item == page }?.endMs == 3_500)
    #expect(closed.first { $0.start.item == other }?.endMs == 4_000)
    #expect(tracker.start(of: .frontItem)?.startMs == 4_000)
    #expect(tracker.start(of: .open(appBundleId: "com.a", item: other))?.startMs == 4_000)
    #expect(store.spans.values.filter { $0.isOpen }.count == 3, "app, page and open tab continue")
  }

  @Test func rollOverSkipsASpanNotStoredYet() {
    var tracker = TimeWarpSpanTracker(hardLimitMs: 6_000)
    let actions = tracker.replaceOpenItems(appBundleId: "com.a", items: [other], nowMs: 0)
    #expect(actions.count == 1)
    // Its write has not reported an id: there is nothing stored to continue.
    #expect(tracker.rollOver(nowMs: 5_000, frontEndMs: 5_000).isEmpty)
  }

  @Test func failedWriteForgetsTheSlot() {
    var tracker = TimeWarpSpanTracker()
    let actions = tracker.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100)
    for case let .open(slot, start) in actions { tracker.didOpen(slot, start: start, id: nil) }
    #expect(tracker.isEmpty)
    // The next look tries again.
    #expect(tracker.observeFront(appBundleId: "com.a", item: page, nowMs: 200, endMs: 200).count == 2)
  }

  @Test func staleWriteResultIsIgnored() {
    var tracker = TimeWarpSpanTracker()
    let first = tracker.observeFront(appBundleId: "com.a", item: page, nowMs: 100, endMs: 100)
    _ = tracker.observeFront(appBundleId: "com.a", item: other, nowMs: 200, endMs: 200)
    for case let .open(slot, start) in first where slot == .frontItem { tracker.didOpen(slot, start: start, id: 7) }
    #expect(tracker.start(of: .frontItem)?.item == other)
    // The newer span has no id yet, so stopping writes no close for it.
    #expect(tracker.stopAll(endMs: 300).allSatisfy { if case let .close(ids, _) = $0 { return !ids.contains(7) } else { return false } })
  }
}
