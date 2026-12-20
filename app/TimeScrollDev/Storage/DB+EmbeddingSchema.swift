import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

/// Indexes on `ts_embedding`. Each row holds its vector inline (about 2 KB for 512 floats), so
/// any query the indexes cannot answer on their own reads every vector it passes.
extension DB {
    static func createEmbeddingIndexesIfNeeded(db: OpaquePointer) {
        // Upsert conflict target, and lookups by snapshot (deletion, session representatives).
        _ = sqlite3_exec(db, "CREATE UNIQUE INDEX IF NOT EXISTS idx_ts_embedding_identity ON ts_embedding(snapshot_id, provider, model);", nil, nil, nil)
        // Deleting and promoting a model's vectors, and the matrix load, which pages in rowid order.
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_embedding_provider_model ON ts_embedding(provider, model);", nil, nil, nil)
        // Covers `embeddingStats`, the check before every AI search: count and newest update come
        // from the index alone, and the snapshot join visits snapshots in id order.
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_embedding_stats ON ts_embedding(provider, model, dim, snapshot_id, updated_at_ms);", nil, nil, nil)
        // Superseded by the indexes above; nothing filters on these columns alone.
        _ = sqlite3_exec(db, "DROP INDEX IF EXISTS idx_ts_embedding_dim;", nil, nil, nil)
        _ = sqlite3_exec(db, "DROP INDEX IF EXISTS idx_ts_embedding_model;", nil, nil, nil)
    }
}
