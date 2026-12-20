import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Which still images compaction re-encodes, and recording the result.
extension DB {
  /// A still-image file to compact and the capture times of the rows that use it.
  struct CompactionCandidate: Equatable {
    let path: String
    let firstMs: Int64
    let lastMs: Int64
  }

  /// One entry per file, by path. Only plaintext still images can be re-encoded; audio, HEVC
  /// segments and vault files are skipped. Read on the read connection: the scan covers every old
  /// row, and capture writes must not wait for it.
  func compactionCandidates(cutoffMs: Int64, profile: String) throws -> [CompactionCandidate] {
    try onReadQueueSync { db in Self.compactionCandidates(cutoffMs: cutoffMs, profile: profile, db: db) }
  }

  /// Stores the re-encoded file's size and format on every row that uses it.
  func recordCompaction(_ candidate: CompactionCandidate, bytes: Int64, width: Int, height: Int,
                        format: String, profile: String) {
    _ = try? onQueueSync {
      try openIfNeeded()
      guard let db else { return }
      Self.recordCompaction(candidate, bytes: bytes, width: width, height: height, format: format, profile: profile, db: db)
    }
  }

  static func compactionCandidates(cutoffMs: Int64, profile: String, db: OpaquePointer) -> [CompactionCandidate] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    SELECT path, MIN(started_at_ms), MAX(started_at_ms) FROM ts_snapshot
    WHERE started_at_ms < ? AND COALESCE(compaction_profile, '') != ?
      AND capture_kind = 'screen'
      AND LOWER(COALESCE(format, '')) IN ('heic', 'jpg', 'jpeg', 'png')
      AND path NOT LIKE '%.tse'
    GROUP BY path ORDER BY path;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    sqlite3_bind_int64(stmt, 1, cutoffMs)
    sqlite3_bind_text(stmt, 2, profile, -1, SQLITE_TRANSIENT)
    var candidates: [CompactionCandidate] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      guard let path = sqlite3_column_text(stmt, 0) else { continue }
      candidates.append(CompactionCandidate(path: String(cString: path),
                                            firstMs: sqlite3_column_int64(stmt, 1),
                                            lastMs: sqlite3_column_int64(stmt, 2)))
    }
    return candidates
  }

  static func recordCompaction(_ candidate: CompactionCandidate, bytes: Int64, width: Int, height: Int,
                               format: String, profile: String, db: OpaquePointer) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    let sql = """
    UPDATE ts_snapshot SET bytes = ?, width = ?, height = ?, format = ?, compaction_profile = ?
    WHERE started_at_ms >= ? AND started_at_ms <= ? AND path = ?;
    """
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
    let bounds = mediaShareBounds(fromMs: candidate.firstMs, throughMs: candidate.lastMs)
    sqlite3_bind_int64(stmt, 1, bytes)
    sqlite3_bind_int(stmt, 2, Int32(width))
    sqlite3_bind_int(stmt, 3, Int32(height))
    sqlite3_bind_text(stmt, 4, format, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 5, profile, -1, SQLITE_TRANSIENT)
    sqlite3_bind_int64(stmt, 6, bounds.lowerBound)
    sqlite3_bind_int64(stmt, 7, bounds.upperBound)
    sqlite3_bind_text(stmt, 8, candidate.path, -1, SQLITE_TRANSIENT)
    _ = sqlite3_step(stmt)
  }
}
