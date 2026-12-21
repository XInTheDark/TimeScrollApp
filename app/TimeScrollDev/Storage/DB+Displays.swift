import CoreGraphics
import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Display catalog storage and one-time HEVC path backfill for pre-display-aware history.
extension DB {
  private static let displayBackfillMetaKey = "display_backfill_v1"
  /// Set by the second pass. A database that had the first pass can since have been recorded to by
  /// a version that writes no display keys; this pass keys those rows as well.
  private static let displayBackfillSecondPassMetaKey = "display_backfill_v2"

  static func createDisplayTableIfNeeded(db: OpaquePointer) {
    let sql = """
    CREATE TABLE IF NOT EXISTS ts_display (
      display_key TEXT PRIMARY KEY,
      display_id INTEGER,
      name TEXT NOT NULL,
      bounds_x REAL NOT NULL DEFAULT 0,
      bounds_y REAL NOT NULL DEFAULT 0,
      bounds_w REAL NOT NULL DEFAULT 0,
      bounds_h REAL NOT NULL DEFAULT 0,
      is_main INTEGER NOT NULL DEFAULT 0,
      updated_at_ms INTEGER NOT NULL DEFAULT 0
    );
    """
    _ = sqlite3_exec(db, sql, nil, nil, nil)
  }

  /// Backfills `ts_snapshot.display_key` once by parsing `-d<id>` from existing HEVC segment paths.
  /// Only rows without a key are touched, so a second pass over a database that had the first
  /// reads just the rows added since.
  static func backfillLegacyDisplayKeysIfNeeded(db: OpaquePointer) {
    guard metaInt(displayBackfillSecondPassMetaKey, db: db) == nil else { return }

    var selectStmt: OpaquePointer?
    defer { sqlite3_finalize(selectStmt) }
    let selectSQL = """
    SELECT id, path FROM ts_snapshot
    WHERE capture_kind = 'screen' AND display_key IS NULL AND path LIKE '%seg-%-d%';
    """
    guard sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK else { return }

    var updates: [(id: Int64, key: String)] = []
    var discoveredKeys: Set<String> = []
    while sqlite3_step(selectStmt) == SQLITE_ROW {
      let id = sqlite3_column_int64(selectStmt, 0)
      guard let cPath = sqlite3_column_text(selectStmt, 1) else { continue }
      let path = String(cString: cPath)
      if let key = DisplayInfo.legacyDisplayKey(fromHEVCPath: path) {
        updates.append((id, key))
        discoveredKeys.insert(key)
      }
    }
    sqlite3_finalize(selectStmt)
    selectStmt = nil

    guard sqlite3_exec(db, "SAVEPOINT ts_display_backfill;", nil, nil, nil) == SQLITE_OK else { return }
    do {
      if !updates.isEmpty {
        var updStmt: OpaquePointer?
        defer { sqlite3_finalize(updStmt) }
        guard sqlite3_prepare_v2(db, "UPDATE ts_snapshot SET display_key = ? WHERE id = ?;", -1, &updStmt, nil) == SQLITE_OK else {
          throw NSError(domain: "TS.DB", code: 610)
        }
        for row in updates {
          sqlite3_reset(updStmt)
          sqlite3_clear_bindings(updStmt)
          sqlite3_bind_text(updStmt, 1, row.key, -1, SQLITE_TRANSIENT)
          sqlite3_bind_int64(updStmt, 2, row.id)
          guard sqlite3_step(updStmt) == SQLITE_DONE else {
            throw NSError(domain: "TS.DB", code: 611)
          }
        }
      }

      if !discoveredKeys.isEmpty {
        var insStmt: OpaquePointer?
        defer { sqlite3_finalize(insStmt) }
        let insSQL = """
        INSERT OR IGNORE INTO ts_display(display_key, display_id, name, bounds_x, bounds_y, bounds_w, bounds_h, is_main, updated_at_ms)
        VALUES(?, ?, ?, 0, 0, 0, 0, 0, 0);
        """
        guard sqlite3_prepare_v2(db, insSQL, -1, &insStmt, nil) == SQLITE_OK else {
          throw NSError(domain: "TS.DB", code: 612)
        }
        for (index, key) in discoveredKeys.sorted().enumerated() {
          sqlite3_reset(insStmt)
          sqlite3_clear_bindings(insStmt)
          sqlite3_bind_text(insStmt, 1, key, -1, SQLITE_TRANSIENT)
          if key.hasPrefix("legacy:"), let rawID = Int64(key.dropFirst("legacy:".count)) {
            sqlite3_bind_int64(insStmt, 2, rawID)
          } else {
            sqlite3_bind_null(insStmt, 2)
          }
          sqlite3_bind_text(insStmt, 3, "Display \(index + 1)", -1, SQLITE_TRANSIENT)
          guard sqlite3_step(insStmt) == SQLITE_DONE else {
            throw NSError(domain: "TS.DB", code: 613)
          }
        }
      }

      try setMetaInt(displayBackfillMetaKey, 1, db: db)
      try setMetaInt(displayBackfillSecondPassMetaKey, 1, db: db)
      _ = sqlite3_exec(db, "RELEASE SAVEPOINT ts_display_backfill;", nil, nil, nil)
    } catch {
      _ = sqlite3_exec(db, "ROLLBACK TO SAVEPOINT ts_display_backfill; RELEASE SAVEPOINT ts_display_backfill;", nil, nil, nil)
    }
  }

  func upsertDisplay(_ info: DisplayInfo) throws {
    try withWriteSavepoint {
      try openIfNeeded()
      guard let db else { throw NSError(domain: "TS.DB", code: 3) }
      try Self.upsertDisplay(info, db: db)
    }
  }

  /// Details from an older moment (a capture queued while locked and brought in later) fill in
  /// what is missing but never replace what a newer one recorded.
  static func upsertDisplay(_ info: DisplayInfo, db: OpaquePointer) throws {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let newer = "excluded.updated_at_ms >= ts_display.updated_at_ms"
    let hasBounds = "excluded.bounds_w > 0 AND excluded.bounds_h > 0"
    let replacesBounds = "\(hasBounds) AND (\(newer) OR ts_display.bounds_w <= 0 OR ts_display.bounds_h <= 0)"
    let sql = """
    INSERT INTO ts_display(display_key, display_id, name, bounds_x, bounds_y, bounds_w, bounds_h, is_main, updated_at_ms)
    VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
    ON CONFLICT(display_key) DO UPDATE SET
      display_id = CASE WHEN \(newer) THEN COALESCE(excluded.display_id, ts_display.display_id)
                        ELSE COALESCE(ts_display.display_id, excluded.display_id) END,
      name = CASE WHEN excluded.name != '' AND (\(newer) OR ts_display.name = '') THEN excluded.name ELSE ts_display.name END,
      bounds_x = CASE WHEN \(replacesBounds) THEN excluded.bounds_x ELSE ts_display.bounds_x END,
      bounds_y = CASE WHEN \(replacesBounds) THEN excluded.bounds_y ELSE ts_display.bounds_y END,
      bounds_w = CASE WHEN \(replacesBounds) THEN excluded.bounds_w ELSE ts_display.bounds_w END,
      bounds_h = CASE WHEN \(replacesBounds) THEN excluded.bounds_h ELSE ts_display.bounds_h END,
      is_main = CASE WHEN \(newer) THEN excluded.is_main ELSE ts_display.is_main END,
      updated_at_ms = MAX(ts_display.updated_at_ms, excluded.updated_at_ms);
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 620)
    }
    sqlite3_bind_text(stmt, 1, info.key, -1, SQLITE_TRANSIENT)
    if let displayID = info.displayID {
      sqlite3_bind_int64(stmt, 2, Int64(displayID))
    } else {
      sqlite3_bind_null(stmt, 2)
    }
    sqlite3_bind_text(stmt, 3, info.name, -1, SQLITE_TRANSIENT)
    sqlite3_bind_double(stmt, 4, Double(info.bounds.origin.x))
    sqlite3_bind_double(stmt, 5, Double(info.bounds.origin.y))
    sqlite3_bind_double(stmt, 6, Double(info.bounds.size.width))
    sqlite3_bind_double(stmt, 7, Double(info.bounds.size.height))
    sqlite3_bind_int(stmt, 8, info.isMain ? 1 : 0)
    sqlite3_bind_int64(stmt, 9, info.updatedAtMs)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw NSError(domain: "TS.DB", code: 621)
    }
  }

  func allDisplays() throws -> [DisplayInfo] {
    try onReadQueueSync { Self.allDisplays(db: $0) }
  }

  static func allDisplays(db: OpaquePointer) -> [DisplayInfo] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT display_key, display_id, name, bounds_x, bounds_y, bounds_w, bounds_h, is_main, updated_at_ms
    FROM ts_display;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    var rows: [DisplayInfo] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      if let info = readDisplayRow(stmt) {
        rows.append(info)
      }
    }
    return DisplayInfo.orderedPhysically(rows)
  }

  /// Displays that have at least one screen snapshot in `[fromMs, toMs]`, with their snapshot counts.
  func displaysInRange(fromMs: Int64, toMs: Int64) throws -> [(display: DisplayInfo, count: Int)] {
    try onReadQueueSync { Self.displaysInRange(fromMs: fromMs, toMs: toMs, db: $0) }
  }

  static func displaysInRange(fromMs: Int64, toMs: Int64, db: OpaquePointer) -> [(display: DisplayInfo, count: Int)] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT s.display_key,
           COUNT(*),
           d.display_id,
           d.name,
           d.bounds_x,
           d.bounds_y,
           d.bounds_w,
           d.bounds_h,
           d.is_main,
           d.updated_at_ms
    FROM ts_snapshot s
    LEFT JOIN ts_display d ON d.display_key = s.display_key
    WHERE s.capture_kind = 'screen'
      AND s.started_at_ms >= ?
      AND s.started_at_ms <= ?
      AND s.display_key IS NOT NULL
    GROUP BY s.display_key;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    sqlite3_bind_int64(stmt, 1, fromMs)
    sqlite3_bind_int64(stmt, 2, toMs)

    var countsByKey: [String: Int] = [:]
    var infos: [DisplayInfo] = []
    var fallbackIndex = 1
    while sqlite3_step(stmt) == SQLITE_ROW {
      guard let cKey = sqlite3_column_text(stmt, 0) else { continue }
      let key = String(cString: cKey)
      let count = Int(sqlite3_column_int64(stmt, 1))
      let displayID = sqlite3_column_type(stmt, 2) == SQLITE_NULL ? nil : UInt32(clamping: sqlite3_column_int64(stmt, 2))
      let name = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "Display \(fallbackIndex)"
      if sqlite3_column_type(stmt, 3) == SQLITE_NULL { fallbackIndex += 1 }
      let bounds = CGRect(x: sqlite3_column_double(stmt, 4),
                          y: sqlite3_column_double(stmt, 5),
                          width: sqlite3_column_double(stmt, 6),
                          height: sqlite3_column_double(stmt, 7))
      let isMain = sqlite3_column_int(stmt, 8) != 0
      let updatedAtMs = sqlite3_column_int64(stmt, 9)
      countsByKey[key] = count
      infos.append(DisplayInfo(key: key,
                               displayID: displayID,
                               name: name,
                               bounds: bounds,
                               isMain: isMain,
                               updatedAtMs: updatedAtMs))
    }
    return DisplayInfo.orderedPhysically(infos).map { info in
      (display: info, count: countsByKey[info.key] ?? 0)
    }
  }

  private static func readDisplayRow(_ stmt: OpaquePointer?) -> DisplayInfo? {
    guard let stmt, let cKey = sqlite3_column_text(stmt, 0), let cName = sqlite3_column_text(stmt, 2) else {
      return nil
    }
    let key = String(cString: cKey)
    let displayID = sqlite3_column_type(stmt, 1) == SQLITE_NULL ? nil : UInt32(clamping: sqlite3_column_int64(stmt, 1))
    let name = String(cString: cName)
    let bounds = CGRect(x: sqlite3_column_double(stmt, 3),
                        y: sqlite3_column_double(stmt, 4),
                        width: sqlite3_column_double(stmt, 5),
                        height: sqlite3_column_double(stmt, 6))
    let isMain = sqlite3_column_int(stmt, 7) != 0
    let updatedAtMs = sqlite3_column_int64(stmt, 8)
    return DisplayInfo(key: key,
                       displayID: displayID,
                       name: name,
                       bounds: bounds,
                       isMain: isMain,
                       updatedAtMs: updatedAtMs)
  }

  /// Latest screen snapshot strictly before `beforeMs` (and at or after `floorByDisplayKey[key]`,
  /// when provided) for each requested display key. Used so static secondary displays whose last
  /// frame fell past the timeline's 1000-row page boundary stay visible in multi-display views.
  func carryInScreenMetas(beforeMs: Int64,
                          floorByDisplayKey: [String: Int64],
                          appBundleIds: [String]? = nil) throws -> [String: SnapshotMeta] {
    guard !floorByDisplayKey.isEmpty else { return [:] }
    return try onReadQueueSync { db in
      var sql = """
      SELECT s.id, s.started_at_ms, s.ended_at_ms, s.path, s.app_bundle_id, s.app_name, s.thumb_path, s.capture_kind, s.source_kind, s.audio_asset_id, a.duration_ms, s.display_key
      FROM ts_snapshot s
      LEFT JOIN ts_audio_asset a ON a.id = s.audio_asset_id
      WHERE s.capture_kind = 'screen'
        AND s.display_key = ?
        AND s.started_at_ms < ?
        AND s.started_at_ms >= ?
      """
      if let ids = appBundleIds, !ids.isEmpty {
        let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
        sql += " AND s.app_bundle_id IN (\(placeholders))"
      }
      sql += " ORDER BY s.started_at_ms DESC LIMIT 1;"

      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [:] }

      var result: [String: SnapshotMeta] = [:]
      for (key, floorMs) in floorByDisplayKey {
        guard floorMs < beforeMs else { continue }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        var idx: Int32 = 1
        sqlite3_bind_text(stmt, idx, key, -1, SQLITE_TRANSIENT); idx += 1
        sqlite3_bind_int64(stmt, idx, beforeMs); idx += 1
        sqlite3_bind_int64(stmt, idx, floorMs); idx += 1
        if let ids = appBundleIds, !ids.isEmpty {
          for bid in ids {
            sqlite3_bind_text(stmt, idx, bid, -1, SQLITE_TRANSIENT); idx += 1
          }
        }
        if sqlite3_step(stmt) == SQLITE_ROW, let row = makeSearchRowUnified(from: stmt) {
          result[key] = makeSnapshotMeta(from: row)
        }
      }
      return result
    }
  }
}
