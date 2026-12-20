import Foundation

/// The page, file or window in front when each screen of a search was captured. A search's screens
/// fall close together in time, so the records of an hour are read once and answer every screen in
/// it, in place of a database read for each screen. Lives as long as one search.
final class SearchFrontItems: @unchecked Sendable {
  /// Front records (pages, files and windows, not apps) overlapping `[fromMs, toMs)`.
  typealias Read = @Sendable (_ fromMs: Int64, _ toMs: Int64) -> [TimeWarpSpanRecord]

  static let stretchMs: Int64 = 60 * 60_000
  /// Stretches kept; past this they are dropped and read again when next asked for.
  static let maxStretches = 64

  private let read: Read
  private let lock = NSLock()
  private var stretches: [Int64: [TimeWarpSpanRecord]] = [:]

  init(read: @escaping Read) {
    self.read = read
  }

  func item(atMs timeMs: Int64, appBundleId: String) -> TimeWarpSpanRecord? {
    let stretch = timeMs >= 0 ? timeMs / Self.stretchMs : (timeMs - Self.stretchMs + 1) / Self.stretchMs
    lock.lock()
    let known = stretches[stretch]
    lock.unlock()
    if let known { return Self.front(in: known, atMs: timeMs, appBundleId: appBundleId) }
    // Read outside the lock; two readers of one stretch store the same records.
    let records = read(stretch * Self.stretchMs, (stretch + 1) * Self.stretchMs)
    lock.lock()
    if stretches.count >= Self.maxStretches { stretches.removeAll(keepingCapacity: true) }
    stretches[stretch] = records
    lock.unlock()
    return Self.front(in: records, atMs: timeMs, appBundleId: appBundleId)
  }

  /// The latest started of the app's front records that cover the moment; of two started together,
  /// the first, as `DB.timeWarpFrontItem` picks.
  static func front(in records: [TimeWarpSpanRecord], atMs timeMs: Int64, appBundleId: String) -> TimeWarpSpanRecord? {
    var best: TimeWarpSpanRecord?
    for record in records
    where record.source == .front && record.kind != .app && record.appBundleId == appBundleId
      && record.startMs <= timeMs && record.endMs >= timeMs && best.map({ record.startMs > $0.startMs }) ?? true {
      best = record
    }
    return best
  }
}
