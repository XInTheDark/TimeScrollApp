import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Connected-display topology log (`ts_display_topology`), recording which display keys were
/// actively captured during each capture interval.
extension DB {
  static func createDisplayTopologyTableIfNeeded(db: OpaquePointer) {
    let sql = """
    CREATE TABLE IF NOT EXISTS ts_display_topology (
      id INTEGER PRIMARY KEY AUTOINCREMENT,
      started_at_ms INTEGER NOT NULL,
      ended_at_ms INTEGER,
      display_keys TEXT NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_ts_display_topology_started_at_ms
      ON ts_display_topology(started_at_ms);
    """
    _ = sqlite3_exec(db, sql, nil, nil, nil)
  }

  func beginDisplayTopology(startedAtMs: Int64, displayKeys: [String]) throws -> Int64 {
    try withWriteSavepoint {
      try openIfNeeded()
      guard let db else { throw NSError(domain: "TS.DB", code: 3) }
      return try Self.beginDisplayTopology(startedAtMs: startedAtMs, displayKeys: displayKeys, db: db)
    }
  }

  static func beginDisplayTopology(startedAtMs: Int64, displayKeys: [String], db: OpaquePointer) throws -> Int64 {
    // Close any previously open interval before opening the new one so intervals do not overlap.
    var closeStmt: OpaquePointer?
    defer { sqlite3_finalize(closeStmt) }
    let closeSQL = "UPDATE ts_display_topology SET ended_at_ms = MAX(started_at_ms, ?) WHERE ended_at_ms IS NULL;"
    if sqlite3_prepare_v2(db, closeSQL, -1, &closeStmt, nil) == SQLITE_OK {
      sqlite3_bind_int64(closeStmt, 1, startedAtMs)
      _ = sqlite3_step(closeStmt)
    }

    let encodedKeys = encodeDisplayKeys(displayKeys)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = "INSERT INTO ts_display_topology(started_at_ms, ended_at_ms, display_keys) VALUES(?, NULL, ?);"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 630)
    }
    sqlite3_bind_int64(stmt, 1, startedAtMs)
    sqlite3_bind_text(stmt, 2, encodedKeys, -1, SQLITE_TRANSIENT)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw NSError(domain: "TS.DB", code: 631)
    }
    return sqlite3_last_insert_rowid(db)
  }

  func insertClosedDisplayTopology(startedAtMs: Int64, endedAtMs: Int64, displayKeys: [String]) throws {
    try withWriteSavepoint {
      try openIfNeeded()
      guard let db else { throw NSError(domain: "TS.DB", code: 3) }
      try Self.insertClosedDisplayTopology(startedAtMs: startedAtMs, endedAtMs: endedAtMs, displayKeys: displayKeys, db: db)
    }
  }

  static func insertClosedDisplayTopology(startedAtMs: Int64, endedAtMs: Int64, displayKeys: [String], db: OpaquePointer) throws {
    let encodedKeys = encodeDisplayKeys(displayKeys)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = "INSERT INTO ts_display_topology(started_at_ms, ended_at_ms, display_keys) VALUES(?, ?, ?);"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 632)
    }
    sqlite3_bind_int64(stmt, 1, startedAtMs)
    sqlite3_bind_int64(stmt, 2, max(startedAtMs, endedAtMs))
    sqlite3_bind_text(stmt, 3, encodedKeys, -1, SQLITE_TRANSIENT)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw NSError(domain: "TS.DB", code: 633)
    }
  }

  func endDisplayTopology(id: Int64, endedAtMs: Int64) throws {
    try onQueueSync {
      try openIfNeeded()
      guard let db else { return }
      Self.endDisplayTopology(id: id, endedAtMs: endedAtMs, db: db)
    }
  }

  static func endDisplayTopology(id: Int64, endedAtMs: Int64, db: OpaquePointer) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = "UPDATE ts_display_topology SET ended_at_ms = MAX(started_at_ms, ?) WHERE id = ? AND ended_at_ms IS NULL;"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    sqlite3_bind_int64(stmt, 1, endedAtMs)
    sqlite3_bind_int64(stmt, 2, id)
    _ = sqlite3_step(stmt)
  }

  /// Closes intervals left open by a previous run (crash/force-quit) using their last recorded snapshot.
  @discardableResult
  func closeOrphanedDisplayTopologies(startedBeforeMs launchMs: Int64) -> Bool {
    let closed: Bool? = try? onQueueSync {
      try openIfNeeded()
      guard let db else { return false }
      return Self.closeOrphanedDisplayTopologies(startedBeforeMs: launchMs, db: db)
    }
    return closed ?? false
  }

  static func closeOrphanedDisplayTopologies(startedBeforeMs launchMs: Int64, db: OpaquePointer) -> Bool {
    let sql = """
    UPDATE ts_display_topology
    SET ended_at_ms = COALESCE(
      (SELECT MAX(started_at_ms)
       FROM ts_snapshot
       WHERE capture_kind = 'screen'
         AND started_at_ms >= ts_display_topology.started_at_ms
         AND started_at_ms < COALESCE(
           (SELECT MIN(next.started_at_ms) FROM ts_display_topology AS next
            WHERE next.started_at_ms > ts_display_topology.started_at_ms AND next.started_at_ms < ?1),
           ?1)),
      started_at_ms
    )
    WHERE ended_at_ms IS NULL AND started_at_ms < ?1;
    """
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
    sqlite3_bind_int64(stmt, 1, launchMs)
    return sqlite3_step(stmt) == SQLITE_DONE
  }

  /// Drops intervals that ended before `cutoffMs`, as retention drops the snapshots they describe.
  /// An interval still open is kept whatever its age.
  static func pruneDisplayTopology(endedBefore cutoffMs: Int64, db: OpaquePointer) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = "DELETE FROM ts_display_topology WHERE ended_at_ms IS NOT NULL AND ended_at_ms < ?;"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    sqlite3_bind_int64(stmt, 1, cutoffMs)
    _ = sqlite3_step(stmt)
  }

  /// Topology intervals overlapping `[fromMs, toMs]`, sorted ascending by `started_at_ms`.
  func displayTopologyIntervals(fromMs: Int64, toMs: Int64) throws -> [DisplayTopologyInterval] {
    try onReadQueueSync { Self.displayTopologyIntervals(fromMs: fromMs, toMs: toMs, db: $0) }
  }

  static func displayTopologyIntervals(fromMs: Int64, toMs: Int64, db: OpaquePointer) -> [DisplayTopologyInterval] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT id, started_at_ms, ended_at_ms, display_keys
    FROM ts_display_topology
    WHERE started_at_ms <= ? AND (ended_at_ms IS NULL OR ended_at_ms >= ?)
    ORDER BY started_at_ms ASC, id ASC;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    sqlite3_bind_int64(stmt, 1, toMs)
    sqlite3_bind_int64(stmt, 2, fromMs)
    var rows: [DisplayTopologyInterval] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      if let interval = readDisplayTopologyRow(stmt) {
        rows.append(interval)
      }
    }
    return rows
  }

  /// The topology interval covering `timeMs`, preferring a strict match and falling back to a
  /// small boundary tolerance for frames captured right as streams start or stop.
  static func displayTopologyInterval(at timeMs: Int64,
                                      toleranceMs: Int64 = 10_000,
                                      db: OpaquePointer) -> DisplayTopologyInterval? {
    let candidates = displayTopologyIntervals(fromMs: timeMs - toleranceMs,
                                              toMs: timeMs + toleranceMs,
                                              db: db)
    guard !candidates.isEmpty else { return nil }
    if let strict = candidates.last(where: { $0.contains(timeMs, toleranceMs: 0) }) {
      return strict
    }
    return candidates
      .filter { $0.contains(timeMs, toleranceMs: toleranceMs) }
      .min { distance(from: $0, to: timeMs) < distance(from: $1, to: timeMs) }
  }

  private static func distance(from interval: DisplayTopologyInterval, to timeMs: Int64) -> Int64 {
    if timeMs < interval.startedAtMs { return interval.startedAtMs - timeMs }
    if let end = interval.endedAtMs, timeMs > end { return timeMs - end }
    return 0
  }

  private static func readDisplayTopologyRow(_ stmt: OpaquePointer?) -> DisplayTopologyInterval? {
    guard let stmt, let cKeys = sqlite3_column_text(stmt, 3) else { return nil }
    let id = sqlite3_column_int64(stmt, 0)
    let startedAtMs = sqlite3_column_int64(stmt, 1)
    let endedAtMs = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 2)
    let keys = decodeDisplayKeys(String(cString: cKeys))
    guard !keys.isEmpty else { return nil }
    return DisplayTopologyInterval(id: id, startedAtMs: startedAtMs, endedAtMs: endedAtMs, displayKeys: keys)
  }

  private static func encodeDisplayKeys(_ keys: [String]) -> String {
    let unique = Array(Set(keys.filter { !$0.isEmpty })).sorted()
    guard let data = try? JSONEncoder().encode(unique),
          let text = String(data: data, encoding: .utf8) else {
      return "[]"
    }
    return text
  }

  private static func decodeDisplayKeys(_ text: String) -> Set<String> {
    guard let data = text.data(using: .utf8),
          let keys = try? JSONDecoder().decode([String].self, from: data) else {
      return []
    }
    return Set(keys.filter { !$0.isEmpty })
  }
}
