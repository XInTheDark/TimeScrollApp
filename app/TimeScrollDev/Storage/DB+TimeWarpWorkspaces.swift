import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Warp points as saved workspaces: their windows, names and removal.
extension DB {
  /// Most Warp points the list shows.
  static let timeWarpSavedPointLimit = 500

  /// Warp points, newest first, without their saved windows.
  func timeWarpSavedPoints(limit: Int = DB.timeWarpSavedPointLimit) throws -> [TimeWarpSavedPoint] {
    try onReadQueueSync { db in Self.timeWarpSavedPoints(limit: limit, db: db) }
  }

  func timeWarpWorkspace(pointId: Int64) throws -> TimeWarpWorkspace? {
    try onReadQueueSync { db in Self.timeWarpWorkspace(pointId: pointId, db: db) }
  }

  static func timeWarpSavedPoints(limit: Int, db: OpaquePointer) -> [TimeWarpSavedPoint] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT s.id, s.start_ms, v.value, a.value, w.windows, w.items
    FROM ts_tw_span s
    JOIN ts_tw_value v ON v.id = s.value_id
    LEFT JOIN ts_tw_value a ON a.id = s.app_id
    LEFT JOIN ts_tw_workspace w ON w.span_id = s.id
    WHERE s.kind = 'warpPoint'
    ORDER BY s.start_ms DESC
    LIMIT \(limit);
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    var points: [TimeWarpSavedPoint] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      points.append(TimeWarpSavedPoint(
        id: sqlite3_column_int64(stmt, 0), timeMs: sqlite3_column_int64(stmt, 1),
        name: sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? "",
        appBundleId: sqlite3_column_text(stmt, 3).map { String(cString: $0) },
        windowCount: Int(sqlite3_column_int64(stmt, 4)), itemCount: Int(sqlite3_column_int64(stmt, 5))))
    }
    return points
  }

  static func timeWarpWorkspace(pointId: Int64, db: OpaquePointer) -> TimeWarpWorkspace? {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, "SELECT data FROM ts_tw_workspace WHERE span_id = ?;", -1, &stmt, nil) == SQLITE_OK else { return nil }
    sqlite3_bind_int64(stmt, 1, pointId)
    guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
    let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
    return try? JSONDecoder().decode(TimeWarpWorkspace.self, from: data)
  }

  /// Does nothing if the Warp point was deleted in the meantime.
  static func timeWarpStoreWorkspace(_ data: Data, windows: Int, items: Int, spanId: Int64, db: OpaquePointer) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    INSERT OR REPLACE INTO ts_tw_workspace(span_id, windows, items, data)
    SELECT ?1, ?2, ?3, ?4 WHERE EXISTS (SELECT 1 FROM ts_tw_span WHERE id = ?1);
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    sqlite3_bind_int64(stmt, 1, spanId)
    sqlite3_bind_int64(stmt, 2, Int64(windows))
    sqlite3_bind_int64(stmt, 3, Int64(items))
    _ = data.withUnsafeBytes { sqlite3_bind_blob(stmt, 4, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT) }
    _ = sqlite3_step(stmt)
  }

  static func timeWarpRename(pointId: Int64, note: String, db: OpaquePointer, cache: TimeWarpValueCache) {
    guard let valueId = timeWarpValueId(domain: .note, value: note, db: db, cache: cache) else { return }
    timeWarpReplaceString(column: "value_id", spanId: pointId, newId: valueId, domain: .note, db: db, cache: cache)
  }

  static func timeWarpDeletePoint(id: Int64, db: OpaquePointer, cache: TimeWarpValueCache) {
    let point = "id = \(id) AND kind = 'warpPoint'"
    _ = sqlite3_exec(db, """
    \(timeWarpGoneValuesSQL(spansWhere: point))
    DELETE FROM ts_tw_span WHERE \(point);
    \(timeWarpOrphanedWorkspaceDeletionSQL)
    \(timeWarpUnusedValueDeletionSQL)
    """, nil, nil, nil)
    cache.removeAll()
  }
}
