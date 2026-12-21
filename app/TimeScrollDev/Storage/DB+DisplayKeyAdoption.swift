import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// History recorded before displays had durable keys is filed under `legacy:<display id>`, read
/// from its video file's name. When that display is seen again its history takes the display's
/// real key, so one monitor stays one display on the timeline instead of becoming two.
extension DB {
  /// Posted on the main queue after history moved to another display key: rows already loaded
  /// carry the old key and must be read again. `adoptedDisplayKeys(in:)` reads which keys moved.
  static let displayKeysAdoptedNotification = Notification.Name("com.muzhen.TimeScroll.displayKeysAdopted")
  private static let adoptedKeysUserInfoKey = "newKeyByOldKey"

  /// The new key for each old one, from a `displayKeysAdoptedNotification`.
  static func adoptedDisplayKeys(in notification: Notification) -> [String: String] {
    notification.userInfo?[adoptedKeysUserInfoKey] as? [String: String] ?? [:]
  }

  /// Rows re-keyed per transaction, so capture writes queued behind an adoption wait for one
  /// short batch, not for the whole history.
  static let displayKeyAdoptionBatchSize = 5_000

  /// Files each display's `legacy:<id>` history under its real key. Costs one index probe per
  /// display when there is nothing to adopt. Returns the rows re-keyed.
  @discardableResult
  func adoptLegacyDisplayKeys(for displays: [DisplayInfo],
                              batchSize: Int = DB.displayKeyAdoptionBatchSize) -> Int {
    var total = 0
    var newKeyByOldKey: [String: String] = [:]
    for display in displays {
      guard let displayID = display.displayID else { continue }
      let legacyKey = DisplayInfo.legacyKey(displayID: displayID)
      guard display.key != legacyKey, !display.key.isEmpty else { continue }
      while true {
        let moved = (try? withWriteSavepoint { () throws -> Int in
          guard let db else { throw NSError(domain: "TS.DB", code: 3) }
          return try Self.adoptLegacyDisplayKeyBatch(from: legacyKey, to: display.key, limit: batchSize, db: db)
        }) ?? 0
        total += moved
        if moved > 0 { newKeyByOldKey[legacyKey] = display.key }
        // A short batch is the last one; a failed one is tried again at the next capture start.
        if moved < max(1, batchSize) { break }
      }
    }
    if !newKeyByOldKey.isEmpty {
      DispatchQueue.main.async {
        NotificationCenter.default.post(name: DB.displayKeysAdoptedNotification, object: nil,
                                        userInfo: [DB.adoptedKeysUserInfoKey: newKeyByOldKey])
      }
    }
    return total
  }

  /// Moves up to `limit` rows from `legacyKey` to `key`. Once none are left, the stand-in display
  /// the backfill made for `legacyKey` is removed with them. Returns the rows moved.
  static func adoptLegacyDisplayKeyBatch(from legacyKey: String, to key: String, limit: Int,
                                         db: OpaquePointer) throws -> Int {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    UPDATE ts_snapshot SET display_key = ?
    WHERE id IN (SELECT id FROM ts_snapshot WHERE display_key = ? LIMIT ?);
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 630)
    }
    sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 2, legacyKey, -1, SQLITE_TRANSIENT)
    sqlite3_bind_int64(stmt, 3, Int64(max(1, limit)))
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw NSError(domain: "TS.DB", code: 631)
    }
    let moved = Int(sqlite3_changes(db))
    if moved < max(1, limit) {
      try removeDisplay(key: legacyKey, db: db)
    }
    return moved
  }

  private static func removeDisplay(key: String, db: OpaquePointer) throws {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, "DELETE FROM ts_display WHERE display_key = ?;", -1, &stmt, nil) == SQLITE_OK else {
      throw NSError(domain: "TS.DB", code: 632)
    }
    sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)
    guard sqlite3_step(stmt) == SQLITE_DONE else {
      throw NSError(domain: "TS.DB", code: 633)
    }
  }
}
