import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

struct SnapshotDeletePerformanceTests {
  private func makeDatabase() throws -> SnapshotRangeTestDatabase {
    let database = try SnapshotRangeTestDatabase()
    DB.createTimeWarpTablesIfNeeded(db: database.db)
    return database
  }

  @Test func deletesUnsharedTextAndKeepsSharedTextAndSharedSegment() throws {
    let database = try makeDatabase()
    let t: Int64 = 1_700_000_000_000
    let nowMs: Int64 = t + 3_600_000

    let id1 = database.addSnapshot(at: t, path: "/v/unique.heic", textStoreId: 10)
    let id2 = database.addSnapshot(at: t + 10_000, path: "/v/shared.mov", textStoreId: 20)
    let id3 = database.addSnapshot(at: t + 20_000, path: "/v/shared.mov", textStoreId: 20)

    // Deleting row 1 removes its unique text, sketch, and media path.
    let files1 = try DB.deleteSnapshot(id: id1, nowMs: nowMs, db: database.db)
    #expect(files1 == ["/v/unique.heic"])
    #expect(database.count("SELECT COUNT(*) FROM ts_text_store WHERE id = 10;") == 0)
    #expect(database.count("SELECT COUNT(*) FROM ts_session_sketch WHERE text_store_id = 10;") == 0)
    #expect(database.count("SELECT COUNT(*) FROM ts_text_store WHERE id = 20;") == 1)

    // Deleting row 2 keeps shared text 20 and shared segment /v/shared.mov because row 3 still uses both.
    let files2 = try DB.deleteSnapshot(id: id2, nowMs: nowMs, db: database.db)
    #expect(files2.isEmpty)
    #expect(database.count("SELECT COUNT(*) FROM ts_text_store WHERE id = 20;") == 1)
    #expect(database.count("SELECT COUNT(*) FROM ts_session_sketch WHERE text_store_id = 20;") == 1)

    // Deleting row 3 now frees both shared text 20 and /v/shared.mov.
    let files3 = try DB.deleteSnapshot(id: id3, nowMs: nowMs, db: database.db)
    #expect(files3 == ["/v/shared.mov"])
    #expect(database.count("SELECT COUNT(*) FROM ts_text_store WHERE id = 20;") == 0)
    #expect(database.count("SELECT COUNT(*) FROM ts_session_sketch WHERE text_store_id = 20;") == 0)
  }

  @Test func missingSnapshotReturnsEmptyWithoutError() throws {
    let database = try makeDatabase()
    let files = try DB.deleteSnapshot(id: 999_999, nowMs: 1_700_000_000_000, db: database.db)
    #expect(files.isEmpty)
  }

  @Test func mediaReferenceLookupUsesTimeIndex() throws {
    let database = try makeDatabase()
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    EXPLAIN QUERY PLAN SELECT 1 FROM ts_snapshot
    WHERE started_at_ms >= ? AND started_at_ms <= ? AND (path IN (?) OR thumb_path IN (?))
    LIMIT 1;
    """
    #expect(sqlite3_prepare_v2(database.db, sql, -1, &stmt, nil) == SQLITE_OK)
    var plan: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      plan.append(String(cString: sqlite3_column_text(stmt, 3)))
    }
    #expect(plan.contains { $0.contains("USING INDEX idx_started") })
  }
}
