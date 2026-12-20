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
}

/// Finding the screen capture for a moment. Each lookup reads one row through the
/// capture-kind and time index.
extension DB {
  /// The last capture at or before `timeMs`: what was on screen then, if capture was running.
  func screenCapture(atOrBeforeMs timeMs: Int64) throws -> ScreenCaptureRef? {
    try onReadQueueSync { Self.screenCapture(atOrBeforeMs: timeMs, db: $0) }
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

  private static func screenCapture(where condition: String, order: String, timeMs: Int64, db: OpaquePointer) -> ScreenCaptureRef? {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT id, started_at_ms, app_bundle_id, app_name, path FROM ts_snapshot
    WHERE capture_kind = 'screen' AND \(condition) ORDER BY started_at_ms \(order) LIMIT 1;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    sqlite3_bind_int64(stmt, 1, timeMs)
    guard sqlite3_step(stmt) == SQLITE_ROW, let path = sqlite3_column_text(stmt, 4) else { return nil }
    return ScreenCaptureRef(id: sqlite3_column_int64(stmt, 0),
                            startedAtMs: sqlite3_column_int64(stmt, 1),
                            appBundleId: sqlite3_column_text(stmt, 2).map { String(cString: $0) },
                            appName: sqlite3_column_text(stmt, 3).map { String(cString: $0) },
                            path: String(cString: path))
  }
}
