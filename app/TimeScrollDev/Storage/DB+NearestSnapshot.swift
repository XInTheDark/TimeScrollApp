import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// A screen capture found by time.
struct ScreenCaptureRef: Equatable, Sendable {
  let id: Int64
  let startedAtMs: Int64
  let appBundleId: String?
  let appName: String?
  let path: String
  let displayKey: String?

  init(id: Int64,
       startedAtMs: Int64,
       appBundleId: String?,
       appName: String?,
       path: String,
       displayKey: String? = nil) {
    self.id = id
    self.startedAtMs = startedAtMs
    self.appBundleId = appBundleId
    self.appName = appName
    self.path = path
    self.displayKey = displayKey
  }
}

/// Finding the screen capture for a moment. Each lookup reads one row through the
/// capture-kind and time index.
extension DB {
  /// The last capture at or before `timeMs`: what was on screen then, if capture was running.
  func screenCapture(atOrBeforeMs timeMs: Int64) throws -> ScreenCaptureRef? {
    try onReadQueueSync { Self.screenCapture(atOrBeforeMs: timeMs, db: $0) }
  }

  /// Latest capture at or before `timeMs` for each display active at `timeMs`, ordered by physical
  /// display arrangement. Uses `ts_display_topology` when available so unplugged displays are omitted.
  func screenCapturesByDisplay(atOrBeforeMs timeMs: Int64) throws -> [ScreenCaptureRef] {
    try onReadQueueSync { Self.screenCapturesByDisplay(atOrBeforeMs: timeMs, db: $0) }
  }

  func screenCapture(afterMs timeMs: Int64) throws -> ScreenCaptureRef? {
    try onReadQueueSync { Self.screenCapture(afterMs: timeMs, db: $0) }
  }

  /// The capture closest in time, for going to a moment. The earlier one wins a tie.
  func screenCaptureNearest(toMs timeMs: Int64) throws -> ScreenCaptureRef? {
    try onReadQueueSync { Self.screenCaptureNearest(toMs: timeMs, db: $0) }
  }

  static func screenCapture(atOrBeforeMs timeMs: Int64, db: OpaquePointer) -> ScreenCaptureRef? {
    screenCapture(where: "started_at_ms <= ?", order: "DESC", timeMs: timeMs, db: db)
  }

  static func screenCapturesByDisplay(atOrBeforeMs timeMs: Int64, db: OpaquePointer) -> [ScreenCaptureRef] {
    let displays = allDisplays(db: db)
    let topology = displayTopologyInterval(at: timeMs, db: db)
    let candidateKeys: [String]
    let lowerBoundMs: Int64?
    if let topology {
      let orderedKnown = displays.map(\.key).filter { topology.displayKeys.contains($0) }
      let extras = topology.displayKeys.subtracting(orderedKnown).sorted()
      candidateKeys = orderedKnown + extras
      lowerBoundMs = topology.startedAtMs - 10_000
    } else if displays.count > 1 {
      candidateKeys = displays.map(\.key)
      lowerBoundMs = nil
    } else {
      return screenCapture(atOrBeforeMs: timeMs, db: db).map { [$0] } ?? []
    }

    var results: [ScreenCaptureRef] = []
    results.reserveCapacity(candidateKeys.count)
    for key in candidateKeys {
      if let capture = screenCapture(atOrBeforeMs: timeMs, displayKey: key, minStartedAtMs: lowerBoundMs, db: db) {
        results.append(capture)
      }
    }
    if results.isEmpty, let fallback = screenCapture(atOrBeforeMs: timeMs, db: db) {
      return [fallback]
    }
    return results
  }

  static func screenCapture(afterMs timeMs: Int64, db: OpaquePointer) -> ScreenCaptureRef? {
    screenCapture(where: "started_at_ms > ?", order: "ASC", timeMs: timeMs, db: db)
  }

  static func screenCaptureNearest(toMs timeMs: Int64, db: OpaquePointer) -> ScreenCaptureRef? {
    let before = screenCapture(atOrBeforeMs: timeMs, db: db)
    let after = screenCapture(afterMs: timeMs, db: db)
    guard let before else { return after }
    guard let after else { return before }
    return after.startedAtMs - timeMs < timeMs - before.startedAtMs ? after : before
  }

  private static func screenCapture(atOrBeforeMs timeMs: Int64,
                                    displayKey: String,
                                    minStartedAtMs: Int64?,
                                    db: OpaquePointer) -> ScreenCaptureRef? {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    var sql = """
    SELECT id, started_at_ms, app_bundle_id, app_name, path, display_key FROM ts_snapshot
    WHERE capture_kind = 'screen' AND display_key = ? AND started_at_ms <= ?
    """
    if minStartedAtMs != nil {
      sql += " AND started_at_ms >= ?"
    }
    sql += " ORDER BY started_at_ms DESC LIMIT 1;"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    sqlite3_bind_text(stmt, 1, displayKey, -1, SQLITE_TRANSIENT)
    sqlite3_bind_int64(stmt, 2, timeMs)
    if let minStartedAtMs {
      sqlite3_bind_int64(stmt, 3, minStartedAtMs)
    }
    return readScreenCaptureRef(stmt)
  }

  private static func screenCapture(where condition: String, order: String, timeMs: Int64, db: OpaquePointer) -> ScreenCaptureRef? {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT id, started_at_ms, app_bundle_id, app_name, path, display_key FROM ts_snapshot
    WHERE capture_kind = 'screen' AND \(condition) ORDER BY started_at_ms \(order) LIMIT 1;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    sqlite3_bind_int64(stmt, 1, timeMs)
    return readScreenCaptureRef(stmt)
  }

  private static func readScreenCaptureRef(_ stmt: OpaquePointer?) -> ScreenCaptureRef? {
    guard let stmt, sqlite3_step(stmt) == SQLITE_ROW, let path = sqlite3_column_text(stmt, 4) else { return nil }
    let displayKey = sqlite3_column_count(stmt) > 5
      ? sqlite3_column_text(stmt, 5).map { String(cString: $0) }
      : nil
    return ScreenCaptureRef(id: sqlite3_column_int64(stmt, 0),
                            startedAtMs: sqlite3_column_int64(stmt, 1),
                            appBundleId: sqlite3_column_text(stmt, 2).map { String(cString: $0) },
                            appName: sqlite3_column_text(stmt, 3).map { String(cString: $0) },
                            path: String(cString: path),
                            displayKey: displayKey)
  }
}
