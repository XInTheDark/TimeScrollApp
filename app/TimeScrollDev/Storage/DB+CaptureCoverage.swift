import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Whether capture was running over a stretch of time, from the recorded capture sessions.
extension DB {
    func captureRan(fromMs: Int64, toMs: Int64) throws -> Bool {
        try onReadQueueSync { Self.captureRan(fromMs: fromMs, toMs: toMs, db: $0) }
    }

    /// True when one capture session covers all of `[fromMs, toMs]`. A session still running has
    /// no end yet and covers everything after its start.
    static func captureRan(fromMs: Int64, toMs: Int64, db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT 1 FROM ts_usage_session WHERE start_s <= ? AND (end_s IS NULL OR end_s >= ?) LIMIT 1;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return false }
        sqlite3_bind_double(stmt, 1, Double(fromMs) / 1000)
        sqlite3_bind_double(stmt, 2, Double(toMs) / 1000)
        return sqlite3_step(stmt) == SQLITE_ROW
    }
}
