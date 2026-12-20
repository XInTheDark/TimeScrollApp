import Foundation

/// Writes Time Warp changes to the database, and keeps them while it can't be written (a locked
/// vault): finished records go to the spool, and spans still in progress stay in memory under
/// provisional ids until they end or the database is back. Used from one queue.
final class TimeWarpDeferredStore: TimeWarpSpanStore {
  private let database: TimeWarpDatabase
  private let spool: TimeWarpSpool
  private let makeProvisionalId: () -> Int64
  /// Spans in progress that the database never saw.
  private var held: [Int64: TimeWarpSpanStart] = [:]
  /// Provisional ids to the rows they became.
  private var ids: [Int64: Int64] = [:]
  /// Rows opened here and not closed yet, which the crash cleanup must leave alone.
  private var live = Set<Int64>()
  private var needsAbandonedClose = false
  private var hasSpool: Bool

  init(database: TimeWarpDatabase = DB.shared, spool: TimeWarpSpool = TimeWarpSpool(),
       makeProvisionalId: @escaping () -> Int64 = { -Int64.random(in: 1...(Int64.max / 2)) }) {
    self.database = database
    self.spool = spool
    self.makeProvisionalId = makeProvisionalId
    hasSpool = spool.hasContent
  }

  func timeWarpApply(_ writes: [TimeWarpWrite]) -> [Int64?] {
    guard !writes.isEmpty else { return [] }
    timeWarpFlush()
    // Changes kept earlier go in first; while they can't, these are kept behind them.
    guard !hasSpool, held.isEmpty else { return keep(writes) }
    var known = ids
    guard let results = try? database.timeWarpApply(writes, resolving: &known) else { return keep(writes) }
    ids = known
    track(writes, results: results)
    return results
  }

  func timeWarpCloseAbandonedSpans() {
    needsAbandonedClose = true
    timeWarpFlush()
  }

  func timeWarpFlush() {
    guard needsAbandonedClose || hasSpool || !held.isEmpty, database.timeWarpIsWritable else { return }
    do {
      // Kept changes first: a span that ended while locked must close before the cleanup below.
      if hasSpool { try replaySpool() }
      if needsAbandonedClose {
        try database.timeWarpCloseAbandonedSpans(excluding: live)
        needsAbandonedClose = false
      }
      try promoteHeld()
    } catch {
      // Locked again in the meantime, or the key isn't here yet; everything not yet written is still kept.
    }
  }

  private struct AwaitingKey: Error {}

  private func replaySpool() throws {
    guard !spool.awaitsKey else { throw AwaitingKey() }
    // Unreadable with the key here means it was sealed to a key that is gone.
    if let writes = spool.read() { _ = try database.timeWarpApply(writes, resolving: &ids) }
    spool.remove()
    hasSpool = false
  }

  private func promoteHeld() throws {
    guard !held.isEmpty else { return }
    let spans = Array(held)
    let results = try database.timeWarpApply(spans.map { .open($0.value) }, resolving: &ids)
    for (span, id) in zip(spans, results) {
      held[span.key] = nil
      guard let id else { continue }
      ids[span.key] = id
      live.insert(id)
    }
  }

  private func track(_ writes: [TimeWarpWrite], results: [Int64?]) {
    for (write, id) in zip(writes, results) {
      switch write {
      case .open:
        if let id { live.insert(id) }
      case let .close(closed, _):
        for spanId in closed { live.remove(ids[spanId] ?? spanId) }
      default:
        break
      }
    }
  }

  /// The database is unavailable: keep each change for later, in order.
  private func keep(_ writes: [TimeWarpWrite]) -> [Int64?] {
    var kept: [TimeWarpWrite] = []
    let results: [Int64?] = writes.map { write in
      switch write {
      case let .open(start):
        let id = makeProvisionalId()
        held[id] = start
        return id
      case let .record(start, endMs, _):
        let id = makeProvisionalId()
        kept.append(.record(start, endMs: endMs, id: id))
        return id
      case let .close(spanIds, endMs):
        for id in spanIds {
          if let start = held.removeValue(forKey: id) {
            kept.append(.record(start, endMs: endMs, id: id))
          } else {
            live.remove(ids[id] ?? id)
            kept.append(.close(ids: [ids[id] ?? id], endMs: endMs))
          }
        }
      case let .retitle(id, title):
        if let start = held[id] { held[id] = start.titled(title) } else { kept.append(.retitle(id: ids[id] ?? id, title: title)) }
      default:
        kept.append(write)
      }
      return nil
    }
    if !kept.isEmpty {
      spool.append(kept)
      hasSpool = true
    }
    return results
  }
}
