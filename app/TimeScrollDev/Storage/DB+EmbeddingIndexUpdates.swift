import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// The embeddings written after a saved search index, so it can be brought up to date.
extension DB {
  func embeddingIndexEntries(requireDim: Int, requireProvider: String, requireModel: String,
                             updatedAfterMs: Int64, throughMs: Int64, limit: Int) throws -> [EmbeddingIndexEntry] {
    try onReadQueueSync { db in
      Self.embeddingIndexEntries(requireDim: requireDim, requireProvider: requireProvider, requireModel: requireModel,
                                 updatedAfterMs: updatedAfterMs, throughMs: throughMs, limit: limit, db: db)
    }
  }

  /// Filtered on `idx_ts_embedding_stats`, so only the rows returned have their vector read.
  static func embeddingIndexEntries(requireDim: Int, requireProvider: String, requireModel: String,
                                    updatedAfterMs: Int64, throughMs: Int64, limit: Int, db: OpaquePointer) -> [EmbeddingIndexEntry] {
    let sql = """
    SELECT s.id, s.started_at_ms, s.app_bundle_id, e.vec
    FROM ts_embedding e INDEXED BY idx_ts_embedding_stats
    JOIN ts_snapshot s ON s.id = e.snapshot_id
    WHERE e.provider = ? AND e.model = ? AND e.dim = ? AND e.updated_at_ms > ? AND e.updated_at_ms <= ?
    LIMIT ?;
    """
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    sqlite3_bind_text(stmt, 1, requireProvider, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 2, requireModel, -1, SQLITE_TRANSIENT)
    sqlite3_bind_int(stmt, 3, Int32(requireDim))
    sqlite3_bind_int64(stmt, 4, updatedAfterMs)
    sqlite3_bind_int64(stmt, 5, throughMs)
    sqlite3_bind_int64(stmt, 6, Int64(max(0, limit)))
    var rows: [EmbeddingIndexEntry] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let bytes = Int(sqlite3_column_bytes(stmt, 3))
      guard let blob = sqlite3_column_blob(stmt, 3), bytes >= requireDim * MemoryLayout<Float>.size else { continue }
      var vector = [Float](repeating: 0, count: requireDim)
      vector.withUnsafeMutableBytes { $0.copyMemory(from: UnsafeRawBufferPointer(start: blob, count: $0.count)) }
      rows.append(EmbeddingIndexEntry(snapshotId: sqlite3_column_int64(stmt, 0), startedAtMs: sqlite3_column_int64(stmt, 1),
                                      appBundleId: sqlite3_column_text(stmt, 2).map { String(cString: $0) }, vector: vector))
    }
    return rows
  }
}
