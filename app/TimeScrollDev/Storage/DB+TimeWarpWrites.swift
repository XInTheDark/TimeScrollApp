import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Applies Time Warp changes in one transaction: one commit however many records changed.
extension DB {
  /// Throws when the database can't be opened (locked vault), leaving nothing changed. `ids` maps
  /// provisional ids to real ones and gains an entry for each provisional record applied.
  func timeWarpApply(_ writes: [TimeWarpWrite], resolving ids: inout [Int64: Int64]) throws -> [Int64?] {
    guard !writes.isEmpty else { return [] }
    var known = ids
    let results = try onQueueSync { () -> [Int64?] in
      try openIfNeeded()
      guard let db else { throw NSError(domain: "TS.DB", code: 3) }
      return try Self.timeWarpApply(writes, resolving: &known, db: db, cache: Self.timeWarpValueCache)
    }
    ids = known
    return results
  }

  var timeWarpIsWritable: Bool {
    onQueueSync { (try? openIfNeeded()) != nil && db != nil }
  }

  /// Spans left open by a crash or forced quit are closed where they are. `live` are still running.
  func timeWarpCloseAbandonedSpans(excluding live: Set<Int64>) throws {
    try onQueueSync {
      try openIfNeeded()
      guard let db else { throw NSError(domain: "TS.DB", code: 3) }
      Self.timeWarpCloseAbandonedSpans(excluding: live, db: db)
    }
  }

  static func timeWarpCloseAbandonedSpans(excluding live: Set<Int64>, db: OpaquePointer) {
    let keep = live.map(String.init).joined(separator: ",")
    _ = sqlite3_exec(db, "UPDATE ts_tw_span SET is_open = 0 WHERE is_open = 1 AND id NOT IN (\(keep));", nil, nil, nil)
  }

  static func timeWarpApply(_ writes: [TimeWarpWrite], resolving ids: inout [Int64: Int64],
                            db: OpaquePointer, cache: TimeWarpValueCache) throws -> [Int64?] {
    guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 91)
    }
    var known = ids
    let results = writes.map { timeWarpPerform($0, ids: &known, db: db, cache: cache) }
    guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
      _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
      cache.removeAll() // ids inserted by the rolled-back transaction no longer exist
      throw NSError(domain: "TS.DB", code: 92)
    }
    ids = known
    return results
  }

  private static func timeWarpPerform(_ write: TimeWarpWrite, ids: inout [Int64: Int64],
                                      db: OpaquePointer, cache: TimeWarpValueCache) -> Int64? {
    // A provisional id means nothing until the record that carries it was applied.
    func real(_ id: Int64) -> Int64? { id < 0 ? ids[id] : id }
    switch write {
    case let .open(start):
      return timeWarpInsert(start, endMs: start.startMs, isOpen: true, db: db, cache: cache)
    case let .record(start, endMs, provisional):
      let id = timeWarpExisting(start, db: db) ?? timeWarpInsert(start, endMs: endMs, isOpen: false, db: db, cache: cache)
      if provisional < 0, let id { ids[provisional] = id }
      return id
    case let .close(spanIds, endMs):
      _ = timeWarpUpdate(ids: spanIds.compactMap(real), sql: timeWarpCloseSQL, endMs: endMs, db: db)
    case let .retitle(id, title):
      if let id = real(id) { timeWarpRetitle(spanId: id, title: title, db: db, cache: cache) }
    case let .workspace(id, windows, items, data):
      if let id = real(id) { timeWarpStoreWorkspace(data, windows: windows, items: items, spanId: id, db: db) }
    case let .rename(id, note):
      if let id = real(id) { timeWarpRename(pointId: id, note: note, db: db, cache: cache) }
    case let .delete(id):
      if let id = real(id) { timeWarpDeletePoint(id: id, db: db, cache: cache) }
    }
    return nil
  }

  /// The record already there, when a replay runs again after a crash. A Warp point may have been
  /// renamed since, so only its time identifies it.
  private static func timeWarpExisting(_ start: TimeWarpSpanStart, db: OpaquePointer) -> Int64? {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT s.id FROM ts_tw_span s JOIN ts_tw_value v ON v.id = s.value_id
    WHERE s.start_ms = ? AND s.kind = ? AND s.source = ? AND (s.kind = 'warpPoint' OR v.value = ?) LIMIT 1;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    sqlite3_bind_int64(stmt, 1, start.startMs)
    sqlite3_bind_text(stmt, 2, start.item.kind.rawValue, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 3, start.source.rawValue, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 4, start.item.value, -1, SQLITE_TRANSIENT)
    return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : nil
  }

  private static func timeWarpRetitle(spanId: Int64, title: String, db: OpaquePointer, cache: TimeWarpValueCache) {
    guard let titleId = timeWarpValueId(domain: .title, value: title, db: db, cache: cache) else { return }
    timeWarpReplaceString(column: "title_id", spanId: spanId, newId: titleId, domain: .title, db: db, cache: cache)
  }

  /// Points one span's string column at `newId`, and deletes the old string if nothing else uses it.
  static func timeWarpReplaceString(column: String, spanId: Int64, newId: Int64, domain: TimeWarpValueDomain,
                                    db: OpaquePointer, cache: TimeWarpValueCache) {
    var select: OpaquePointer?
    var old: (id: Int64, value: String)?
    let sql = "SELECT v.id, v.value FROM ts_tw_span s JOIN ts_tw_value v ON v.id = s.\(column) WHERE s.id = \(spanId);"
    if sqlite3_prepare_v2(db, sql, -1, &select, nil) == SQLITE_OK, sqlite3_step(select) == SQLITE_ROW,
       let text = sqlite3_column_text(select, 1) {
      old = (sqlite3_column_int64(select, 0), String(cString: text))
    }
    sqlite3_finalize(select)
    _ = sqlite3_exec(db, "UPDATE ts_tw_span SET \(column) = \(newId) WHERE id = \(spanId);", nil, nil, nil)
    guard let old, old.id != newId else { return }
    // Both string columns used here are indexed.
    _ = sqlite3_exec(db, "DELETE FROM ts_tw_value WHERE id = \(old.id) AND NOT EXISTS (SELECT 1 FROM ts_tw_span WHERE \(column) = \(old.id));", nil, nil, nil)
    if sqlite3_changes(db) > 0 { cache.remove(domain: domain, value: old.value) }
  }
}
