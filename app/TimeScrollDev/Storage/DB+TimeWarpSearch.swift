import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Searches pages, files, folders and windows, on the read connection. Strings are stored once, so
/// they are matched first; records are then read newest first and only until enough are found.
extension DB {
  static let timeWarpSearchLimit = 30
  /// Up to this many matching strings, their records are looked up through the string indexes;
  /// above it, walking all records newest first finds results sooner.
  static let timeWarpSearchLookupLimit = 400

  private struct TimeWarpSearchRecord {
    let kind: TimeWarpItemKind
    let isFront: Bool
    let valueId: Int64
    let titleId: Int64?
    let appId: Int64?
    let startMs: Int64
  }

  private struct TimeWarpSearchKey: Hashable {
    let valueId: Int64
    let windowApp: Int64?
  }

  func timeWarpSearch(_ query: TimeWarpSearchQuery, limit: Int = DB.timeWarpSearchLimit) throws -> [TimeWarpSearchHit] {
    try onReadQueueSync { db in Self.timeWarpSearch(query, limit: limit, db: db) }
  }

  /// Newest first. Every term must appear in an item's address, path or title.
  static func timeWarpSearch(_ query: TimeWarpSearchQuery, limit: Int, db: OpaquePointer) -> [TimeWarpSearchHit] {
    let matches = query.terms.map { timeWarpStringIds(matching: $0, db: db) }
    guard let narrowest = matches.min(by: { $0.count < $1.count }), !narrowest.isEmpty else { return [] }
    let apps = query.appBundleIds.isEmpty ? nil : timeWarpAppIds(query.appBundleIds, db: db)

    var found: [TimeWarpSearchKey: TimeWarpSearchRecord] = [:]
    var order: [TimeWarpSearchKey] = []
    let sql = timeWarpSearchSQL(query, among: narrowest.count <= timeWarpSearchLookupLimit ? narrowest : nil)
    timeWarpEachSearchRecord(sql, db: db) { record in
      let isMatch = matches.allSatisfy { ids in ids.contains(record.valueId) || record.titleId.map(ids.contains) == true }
      guard isMatch, apps.map({ record.appId.map($0.contains) == true }) ?? true else { return true }
      let key = TimeWarpSearchKey(valueId: record.valueId, windowApp: record.kind == .window ? record.appId : nil)
      if let seen = found[key] {
        // The moment to show is when it was last in front, not merely open.
        if !seen.isFront, record.isFront { found[key] = record }
      } else {
        guard order.count < limit else { return false }
        found[key] = record
        order.append(key)
      }
      return true
    }
    return order.compactMap { found[$0] }.compactMap { timeWarpSearchHit($0, db: db) }
  }

  private static func timeWarpStringIds(matching term: String, db: OpaquePointer) -> Set<Int64> {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = "SELECT id FROM ts_tw_value WHERE domain IN ('url','path','window','title') AND value LIKE ? ESCAPE '\\';"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    sqlite3_bind_text(stmt, 1, TimeWarpSearchQuery.pattern(term), -1, SQLITE_TRANSIENT)
    var ids = Set<Int64>()
    while sqlite3_step(stmt) == SQLITE_ROW { ids.insert(sqlite3_column_int64(stmt, 0)) }
    return ids
  }

  private static func timeWarpAppIds(_ bundleIds: [String], db: OpaquePointer) -> Set<Int64> {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let marks = bundleIds.map { _ in "?" }.joined(separator: ",")
    let sql = "SELECT id FROM ts_tw_value WHERE domain = 'app' AND value IN (\(marks));"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    for (index, bundleId) in bundleIds.enumerated() {
      sqlite3_bind_text(stmt, Int32(index + 1), bundleId, -1, SQLITE_TRANSIENT)
    }
    var ids = Set<Int64>()
    while sqlite3_step(stmt) == SQLITE_ROW { ids.insert(sqlite3_column_int64(stmt, 0)) }
    return ids
  }

  /// `among` are strings one of which a record must use; nil walks every record.
  private static func timeWarpSearchSQL(_ query: TimeWarpSearchQuery, among: Set<Int64>?) -> String {
    var conditions = ["kind IN ('page','document','folder','window')"]
    if let start = query.startMs { conditions.append("start_ms >= \(start)") }
    if let end = query.endMs { conditions.append("start_ms <= \(end)") }
    if let among {
      let ids = among.map(String.init).joined(separator: ",")
      conditions.append("""
      id IN (SELECT id FROM ts_tw_span WHERE value_id IN (\(ids))
             UNION SELECT id FROM ts_tw_span WHERE title_id IN (\(ids)))
      """)
    }
    return """
    SELECT kind, source, value_id, title_id, app_id, start_ms FROM ts_tw_span
    WHERE \(conditions.joined(separator: " AND ")) ORDER BY start_ms DESC;
    """
  }

  /// Reads records until `body` returns false.
  private static func timeWarpEachSearchRecord(_ sql: String, db: OpaquePointer, body: (TimeWarpSearchRecord) -> Bool) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    while sqlite3_step(stmt) == SQLITE_ROW {
      guard let kindText = sqlite3_column_text(stmt, 0), let kind = TimeWarpItemKind(rawValue: String(cString: kindText)),
            let source = sqlite3_column_text(stmt, 1) else { continue }
      let record = TimeWarpSearchRecord(
        kind: kind, isFront: String(cString: source) == TimeWarpSource.front.rawValue,
        valueId: sqlite3_column_int64(stmt, 2),
        titleId: sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 3),
        appId: sqlite3_column_type(stmt, 4) == SQLITE_NULL ? nil : sqlite3_column_int64(stmt, 4),
        startMs: sqlite3_column_int64(stmt, 5))
      if !body(record) { return }
    }
  }

  private static func timeWarpSearchHit(_ record: TimeWarpSearchRecord, db: OpaquePointer) -> TimeWarpSearchHit? {
    func string(_ id: Int64?) -> String? {
      guard let id else { return nil }
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, "SELECT value FROM ts_tw_value WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return nil }
      sqlite3_bind_int64(stmt, 1, id)
      guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
      return sqlite3_column_text(stmt, 0).map { String(cString: $0) }
    }
    guard let value = string(record.valueId) else { return nil }
    return TimeWarpSearchHit(kind: record.kind, value: value, title: string(record.titleId),
                             appBundleId: string(record.appId), lastSeenMs: record.startMs, wasInFront: record.isFront)
  }
}
