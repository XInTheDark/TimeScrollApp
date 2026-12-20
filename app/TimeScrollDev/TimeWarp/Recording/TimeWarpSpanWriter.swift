import Foundation

/// Carries the tracker's actions out against a store and reports the new ids back to it.
enum TimeWarpSpanWriter {
  static func apply(_ actions: [TimeWarpSpanTracker.Action], to tracker: inout TimeWarpSpanTracker,
                    store: TimeWarpSpanStore) {
    guard !actions.isEmpty else { return }
    let writes: [TimeWarpWrite] = actions.map { action in
      switch action {
      case let .open(_, start): return .open(start)
      case let .close(ids, endMs): return .close(ids: ids, endMs: endMs)
      case let .retitle(id, title): return .retitle(id: id, title: title)
      }
    }
    for (action, id) in zip(actions, store.timeWarpApply(writes)) {
      if case let .open(slot, start) = action { tracker.didOpen(slot, start: start, id: id) }
    }
  }
}
