import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

struct EmbeddingStats: Hashable {
    let count: Int
    let maxUpdatedAtMs: Int64
}

struct EmbeddingIndexEntry: Hashable {
    let snapshotId: Int64
    let startedAtMs: Int64
    let appBundleId: String?
    let vector: [Float]
}

struct EmbeddingCandidate: Hashable {
    let result: SearchResult
    let vector: [Float]
    let dim: Int
}

extension DB {
    // MARK: - Embeddings

    @discardableResult
    func upsertEmbedding(snapshotId: Int64, dim: Int, vec: [Float], provider: String, model: String) throws -> Int64 {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { throw NSError(domain: "TS.DB", code: 190, userInfo: [NSLocalizedDescriptionKey: "db is nil"]) }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "INSERT INTO ts_embedding(snapshot_id, dim, vec, updated_at_ms, provider, model) VALUES(?, ?, ?, ?, ?, ?)\n                       ON CONFLICT(snapshot_id, provider, model) DO UPDATE SET dim=excluded.dim, vec=excluded.vec, updated_at_ms=excluded.updated_at_ms;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
                let msg = String(cString: sqlite3_errmsg(db))
                throw NSError(domain: "TS.DB", code: 191, userInfo: [NSLocalizedDescriptionKey: "prepare failed: \(msg)"])
            }
            sqlite3_bind_int64(stmt, 1, snapshotId)
            sqlite3_bind_int(stmt, 2, Int32(dim))
            // Store as raw Float32 contiguous data
            let data = vec.withUnsafeBufferPointer { Data(buffer: $0) }
            _ = data.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 3, raw.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
            }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            sqlite3_bind_int64(stmt, 4, nowMs)
            sqlite3_bind_text(stmt, 5, provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 6, model, -1, SQLITE_TRANSIENT)
            let step = sqlite3_step(stmt)
            if step != SQLITE_DONE {
                let msg = String(cString: sqlite3_errmsg(db))
                throw NSError(domain: "TS.DB", code: 192, userInfo: [NSLocalizedDescriptionKey: "step failed: \(step) \(msg)"])
            }
            return nowMs
        }
    }

    func deleteEmbeddings(provider: String, model: String) throws {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "DELETE FROM ts_embedding WHERE provider = ? AND model = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
            sqlite3_bind_text(stmt, 1, provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, model, -1, SQLITE_TRANSIENT)
            _ = sqlite3_step(stmt)
        }
    }

    /// Atomically replaces `model` vectors with the `stagingModel` vectors built for the same
    /// snapshots. Snapshots without a staged vector keep their current one.
    func promoteStagedEmbeddings(provider: String, stagingModel: String, model: String) throws {
        try withWriteSavepoint {
            try openIfNeeded()
            guard let db = db else { return }
            func run(_ sql: String, _ binds: [String]) throws {
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                    throw NSError(domain: "TS.DB", code: 195, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
                }
                for (index, value) in binds.enumerated() {
                    sqlite3_bind_text(stmt, Int32(index + 1), value, -1, SQLITE_TRANSIENT)
                }
                guard sqlite3_step(stmt) == SQLITE_DONE else {
                    throw NSError(domain: "TS.DB", code: 196, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
                }
            }
            try run("DELETE FROM ts_embedding WHERE provider = ?1 AND model = ?2 AND snapshot_id IN (SELECT snapshot_id FROM ts_embedding WHERE provider = ?1 AND model = ?3);",
                    [provider, model, stagingModel])
            try run("UPDATE ts_embedding SET model = ?1 WHERE provider = ?2 AND model = ?3;", [model, provider, stagingModel])
        }
    }

    func embeddingCount(provider: String, model: String) throws -> Int {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return 0 }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT COUNT(*) FROM ts_embedding WHERE provider = ? AND model = ?;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
            sqlite3_bind_text(stmt, 1, provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 2, model, -1, SQLITE_TRANSIENT)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    /// Lightweight counts for embedding availability. Used for debugging AI search filters.
    func embeddingCandidateCounts(requireDim: Int?, requireProvider: String?, requireModel: String?) throws -> (total: Int, dimOnly: Int, dimProviderModel: Int) {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return (0, 0, 0) }

            func count(_ sql: String, _ binds: ((OpaquePointer?) -> Void)? = nil) -> Int {
                var stmt: OpaquePointer?
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
                binds?(stmt)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    return Int(sqlite3_column_int64(stmt, 0))
                }
                return 0
            }

            let total = count("SELECT COUNT(*) FROM ts_embedding;")

            let dimOnly: Int
            if let dim = requireDim {
                dimOnly = count("SELECT COUNT(*) FROM ts_embedding WHERE dim = ?;") { stmt in
                    sqlite3_bind_int(stmt, 1, Int32(dim))
                }
            } else {
                dimOnly = total
            }

            let dimProviderModel: Int
            if let dim = requireDim, let prov = requireProvider, let model = requireModel {
                dimProviderModel = count("SELECT COUNT(*) FROM ts_embedding WHERE dim = ? AND provider = ? AND model = ?;") { stmt in
                    sqlite3_bind_int(stmt, 1, Int32(dim))
                    sqlite3_bind_text(stmt, 2, prov, -1, SQLITE_TRANSIENT)
                    sqlite3_bind_text(stmt, 3, model, -1, SQLITE_TRANSIENT)
                }
            } else {
                dimProviderModel = dimOnly
            }

            return (total, dimOnly, dimProviderModel)
        }
    }

    func embeddingStats(requireDim: Int, requireProvider: String, requireModel: String) throws -> EmbeddingStats {
        try onReadQueueSync { db in
            Self.embeddingStats(requireDim: requireDim, requireProvider: requireProvider, requireModel: requireModel, db: db)
        }
    }

    /// Count and newest update of the identity's embeddings whose snapshot still exists.
    /// Answered from `idx_ts_embedding_stats` without reading any vector.
    static func embeddingStats(requireDim: Int, requireProvider: String, requireModel: String, db: OpaquePointer) -> EmbeddingStats {
        let sql = """
        SELECT COUNT(*), COALESCE(MAX(e.updated_at_ms), 0)
        FROM ts_embedding e
        JOIN ts_snapshot s ON s.id = e.snapshot_id
        WHERE e.dim = ? AND e.provider = ? AND e.model = ?;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            return EmbeddingStats(count: 0, maxUpdatedAtMs: 0)
        }
        sqlite3_bind_int(stmt, 1, Int32(requireDim))
        sqlite3_bind_text(stmt, 2, requireProvider, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 3, requireModel, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            return EmbeddingStats(count: 0, maxUpdatedAtMs: 0)
        }
        return EmbeddingStats(
            count: Int(sqlite3_column_int64(stmt, 0)),
            maxUpdatedAtMs: sqlite3_column_int64(stmt, 1)
        )
    }

    func embeddingIndexEntries(requireDim: Int, requireProvider: String, requireModel: String) throws -> [EmbeddingIndexEntry] {
        try embeddingIndexEntries(requireDim: requireDim,
                                  requireProvider: requireProvider,
                                  requireModel: requireModel,
                                  limit: Int.max,
                                  offset: 0)
    }

    func embeddingIndexEntries(requireDim: Int,
                               requireProvider: String,
                               requireModel: String,
                               limit: Int,
                               offset: Int) throws -> [EmbeddingIndexEntry] {
        try embeddingIndexEntries(requireDim: requireDim,
                                  requireProvider: requireProvider,
                                  requireModel: requireModel,
                                  limit: limit,
                                  beforeStartedAtMs: nil,
                                  beforeSnapshotId: nil,
                                  offset: offset)
    }

    func embeddingIndexEntries(requireDim: Int,
                               requireProvider: String,
                               requireModel: String,
                               limit: Int,
                               beforeStartedAtMs: Int64?,
                               beforeSnapshotId: Int64?) throws -> [EmbeddingIndexEntry] {
        try embeddingIndexEntries(requireDim: requireDim,
                                  requireProvider: requireProvider,
                                  requireModel: requireModel,
                                  limit: limit,
                                  beforeStartedAtMs: beforeStartedAtMs,
                                  beforeSnapshotId: beforeSnapshotId,
                                  offset: nil)
    }

    private func embeddingIndexEntries(requireDim: Int,
                                       requireProvider: String,
                                       requireModel: String,
                                       limit: Int,
                                       beforeStartedAtMs: Int64?,
                                       beforeSnapshotId: Int64?,
                                       offset: Int?) throws -> [EmbeddingIndexEntry] {
        try onReadQueueSync { db in
            var sql = """
            SELECT s.id, s.started_at_ms, s.app_bundle_id, e.vec, e.dim
            FROM ts_embedding e
            JOIN ts_snapshot s ON s.id = e.snapshot_id
            WHERE e.dim = ? AND e.provider = ? AND e.model = ?
            """
            if beforeStartedAtMs != nil, beforeSnapshotId != nil {
                sql += " AND (s.started_at_ms < ? OR (s.started_at_ms = ? AND s.id < ?))"
            }
            sql += " ORDER BY s.started_at_ms DESC, s.id DESC LIMIT ?"
            if offset != nil {
                sql += " OFFSET ?"
            }
            sql += ";"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_int(stmt, 1, Int32(requireDim))
            sqlite3_bind_text(stmt, 2, requireProvider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, requireModel, -1, SQLITE_TRANSIENT)
            var bindIndex: Int32 = 4
            if let beforeStartedAtMs, let beforeSnapshotId {
                sqlite3_bind_int64(stmt, bindIndex, beforeStartedAtMs); bindIndex += 1
                sqlite3_bind_int64(stmt, bindIndex, beforeStartedAtMs); bindIndex += 1
                sqlite3_bind_int64(stmt, bindIndex, beforeSnapshotId); bindIndex += 1
            }
            sqlite3_bind_int64(stmt, bindIndex, Int64(max(0, limit))); bindIndex += 1
            if let offset {
                sqlite3_bind_int64(stmt, bindIndex, Int64(max(0, offset)))
            }
            var rows: [EmbeddingIndexEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let snapshotId = sqlite3_column_int64(stmt, 0)
                let startedAtMs = sqlite3_column_int64(stmt, 1)
                let appBundleId = sqlite3_column_text(stmt, 2).map { String(cString: $0) }
                let blobPtr = sqlite3_column_blob(stmt, 3)
                let blobLen = Int(sqlite3_column_bytes(stmt, 3))
                let dim = Int(sqlite3_column_int(stmt, 4))
                guard let ptr = blobPtr, blobLen >= dim * MemoryLayout<Float>.size else { continue }
                let count = blobLen / MemoryLayout<Float>.size
                let vector = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: Float.self), count: count))
                rows.append(EmbeddingIndexEntry(snapshotId: snapshotId,
                                                startedAtMs: startedAtMs,
                                                appBundleId: appBundleId,
                                                vector: vector))
            }
            return rows
        }
    }

    /// Streams embedding rows directly into `visit` without allocating a `[Float]` per row.
    /// The buffer passed to `visit` is valid only for the duration of the callback.
    func streamEmbeddingMatrixRows(provider: String,
                                   model: String,
                                   dim: Int,
                                   afterRowId: Int64,
                                   limit: Int,
                                   visit: (_ snapshotId: Int64,
                                           _ startedAtMs: Int64,
                                           _ appBundleId: String?,
                                           _ captureKind: CaptureKind,
                                           _ audioSourceKind: AudioSourceKind?,
                                           _ updatedAtMs: Int64,
                                           _ vector: UnsafeBufferPointer<Float>) -> Void) throws -> (scanned: Int, lastRowId: Int64?) {
        try onReadQueueSync { db in
            let sql = """
            SELECT e.rowid, s.id, s.started_at_ms, s.app_bundle_id, s.capture_kind, s.source_kind, e.vec, e.updated_at_ms
            FROM ts_embedding e
            JOIN ts_snapshot s ON s.id = e.snapshot_id
            WHERE e.dim = ? AND e.provider = ? AND e.model = ? AND e.rowid > ?
            ORDER BY e.rowid
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return (0, nil) }
            sqlite3_bind_int(stmt, 1, Int32(dim))
            sqlite3_bind_text(stmt, 2, provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, model, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 4, afterRowId)
            sqlite3_bind_int(stmt, 5, Int32(limit))
            var scanned = 0
            var lastRowId: Int64?
            let requiredBytes = dim * MemoryLayout<Float>.size
            let floatAlignment = MemoryLayout<Float>.alignment
            var alignedScratch: [Float] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                scanned += 1
                lastRowId = sqlite3_column_int64(stmt, 0)
                let blobLen = Int(sqlite3_column_bytes(stmt, 6))
                guard let blob = sqlite3_column_blob(stmt, 6), blobLen >= requiredBytes else { continue }
                let snapshotId = sqlite3_column_int64(stmt, 1)
                let startedAtMs = sqlite3_column_int64(stmt, 2)
                let appBundleId = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
                let kindRaw = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? CaptureKind.screen.rawValue
                let captureKind = CaptureKind(rawValue: kindRaw) ?? .screen
                let audioSourceKind = sqlite3_column_text(stmt, 5).flatMap { AudioSourceKind(rawValue: String(cString: $0)) }
                let updatedAtMs = sqlite3_column_int64(stmt, 7)
                if Int(bitPattern: blob) % floatAlignment == 0 {
                    let vector = UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: dim)
                    visit(snapshotId, startedAtMs, appBundleId, captureKind, audioSourceKind, updatedAtMs, vector)
                } else {
                    if alignedScratch.count != dim { alignedScratch = [Float](repeating: 0, count: dim) }
                    alignedScratch.withUnsafeMutableBytes { dst in
                        _ = memcpy(dst.baseAddress!, blob, requiredBytes)
                    }
                    alignedScratch.withUnsafeBufferPointer { vector in
                        visit(snapshotId, startedAtMs, appBundleId, captureKind, audioSourceKind, updatedAtMs, vector)
                    }
                }
            }
            return (scanned, lastRowId)
        }
    }

    /// Streams embedding rows (with the snapshot fields used for filtering) in ts_embedding
    /// rowid order, for building the in-memory search matrix.
    func embeddingMatrixRows(provider: String, model: String, dim: Int, afterRowId: Int64, limit: Int) throws -> (rows: [EmbeddingMatrixRow], lastRowId: Int64?) {
        try onReadQueueSync { db in
            let sql = """
            SELECT e.rowid, s.id, s.started_at_ms, s.app_bundle_id, s.capture_kind, s.source_kind, e.vec, e.updated_at_ms
            FROM ts_embedding e
            JOIN ts_snapshot s ON s.id = e.snapshot_id
            WHERE e.dim = ? AND e.provider = ? AND e.model = ? AND e.rowid > ?
            ORDER BY e.rowid
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return ([], nil) }
            sqlite3_bind_int(stmt, 1, Int32(dim))
            sqlite3_bind_text(stmt, 2, provider, -1, SQLITE_TRANSIENT)
            sqlite3_bind_text(stmt, 3, model, -1, SQLITE_TRANSIENT)
            sqlite3_bind_int64(stmt, 4, afterRowId)
            sqlite3_bind_int(stmt, 5, Int32(limit))
            var rows: [EmbeddingMatrixRow] = []
            var lastRowId: Int64?
            while sqlite3_step(stmt) == SQLITE_ROW {
                lastRowId = sqlite3_column_int64(stmt, 0)
                let blobLen = Int(sqlite3_column_bytes(stmt, 6))
                guard let blob = sqlite3_column_blob(stmt, 6), blobLen >= dim * MemoryLayout<Float>.size else { continue }
                let vector = Array(UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: dim))
                let kindRaw = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? CaptureKind.screen.rawValue
                rows.append(EmbeddingMatrixRow(
                    snapshotId: sqlite3_column_int64(stmt, 1),
                    startedAtMs: sqlite3_column_int64(stmt, 2),
                    appBundleId: sqlite3_column_text(stmt, 3).map { String(cString: $0) },
                    captureKind: CaptureKind(rawValue: kindRaw) ?? .screen,
                    audioSourceKind: sqlite3_column_text(stmt, 5).flatMap { AudioSourceKind(rawValue: String(cString: $0)) },
                    vector: vector,
                    updatedAtMs: sqlite3_column_int64(stmt, 7)))
            }
            return (rows, lastRowId)
        }
    }

    /// Returns counts of embeddings grouped by model for the given provider+dim. Used to detect mismatched model strings.
    func embeddingModelStats(requireDim: Int, requireProvider: String) throws -> [(model: String, count: Int)] {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return [] }
            let sql = "SELECT model, COUNT(*) FROM ts_embedding WHERE dim = ? AND provider = ? GROUP BY model ORDER BY COUNT(*) DESC;"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            sqlite3_bind_int(stmt, 1, Int32(requireDim))
            sqlite3_bind_text(stmt, 2, requireProvider, -1, SQLITE_TRANSIENT)
            var out: [(String, Int)] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let model = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                let count = Int(sqlite3_column_int64(stmt, 1))
                out.append((model, count))
            }
            return out
        }
    }

    func embeddingCandidates(appBundleIds: [String]? = nil,
                              startMs: Int64? = nil,
                              endMs: Int64? = nil,
                              captureKinds: [CaptureKind]? = nil,
                              audioSourceKinds: [AudioSourceKind]? = nil,
                              displayKeys: [String]? = nil,
                              limit: Int = 2000,
                              offset: Int = 0,
                              requireDim: Int,
                              requireProvider: String,
                              requireModel: String) throws -> [EmbeddingCandidate] {
        try onReadQueueSync { db in
            var sql = """
            SELECT s.id, s.started_at_ms, s.ended_at_ms, s.path, s.app_bundle_id, s.app_name, s.thumb_path, s.capture_kind, s.source_kind, s.audio_asset_id, a.duration_ms, s.display_key, e.vec, e.dim
            FROM ts_embedding e
            JOIN ts_snapshot s ON s.id = e.snapshot_id
            LEFT JOIN ts_audio_asset a ON a.id = s.audio_asset_id
            WHERE e.dim = ? AND e.provider = ? AND e.model = ?
            """
            if let s = startMs { sql += " AND s.started_at_ms >= \(s)" }
            if let e = endMs { sql += " AND s.started_at_ms <= \(e)" }
            if let ids = appBundleIds, !ids.isEmpty {
                let placeholders = Array(repeating: "?", count: ids.count).joined(separator: ",")
                sql += " AND s.app_bundle_id IN (\(placeholders))"
            }
            appendCaptureFilterSQL(to: &sql,
                                   alias: "s",
                                   captureKinds: captureKinds,
                                   audioSourceKinds: audioSourceKinds,
                                   displayKeys: displayKeys)
            sql += " ORDER BY s.started_at_ms DESC LIMIT ? OFFSET ?;"
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            var idx: Int32 = 1
            sqlite3_bind_int(stmt, idx, Int32(requireDim)); idx += 1
            sqlite3_bind_text(stmt, idx, requireProvider, -1, SQLITE_TRANSIENT); idx += 1
            sqlite3_bind_text(stmt, idx, requireModel, -1, SQLITE_TRANSIENT); idx += 1
            if let ids = appBundleIds, !ids.isEmpty {
                for bid in ids { sqlite3_bind_text(stmt, idx, bid, -1, SQLITE_TRANSIENT); idx += 1 }
            }
            bindCaptureFilters(stmt: stmt,
                               index: &idx,
                               captureKinds: captureKinds,
                               audioSourceKinds: audioSourceKinds,
                               displayKeys: displayKeys)
            sqlite3_bind_int(stmt, idx, Int32(limit)); idx += 1
            sqlite3_bind_int(stmt, idx, Int32(offset))
            var rows: [EmbeddingCandidate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let row = makeSearchRowUnified(from: stmt) else { continue }
                let blobPtr = sqlite3_column_blob(stmt, 12)
                let blobLen = Int(sqlite3_column_bytes(stmt, 12))
                let dim = Int(sqlite3_column_int(stmt, 13))
                var vector: [Float] = []
                if let ptr = blobPtr, blobLen >= dim * MemoryLayout<Float>.size {
                    let count = blobLen / MemoryLayout<Float>.size
                    vector = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: Float.self), count: count))
                }
                rows.append(EmbeddingCandidate(result: makeSearchResult(from: row), vector: vector, dim: dim))
            }
            return rows
        }
    }

    func embeddingCandidates(snapshotIds: [Int64],
                             requireDim: Int,
                             requireProvider: String,
                             requireModel: String) throws -> [EmbeddingCandidate] {
        guard !snapshotIds.isEmpty else { return [] }
        return try onReadQueueSync { db in
            let placeholders = Array(repeating: "?", count: snapshotIds.count).joined(separator: ",")
            let sql = """
            SELECT s.id, s.started_at_ms, s.ended_at_ms, s.path, s.app_bundle_id, s.app_name, s.thumb_path, s.capture_kind, s.source_kind, s.audio_asset_id, a.duration_ms, s.display_key, e.vec, e.dim
            FROM ts_embedding e
            JOIN ts_snapshot s ON s.id = e.snapshot_id
            LEFT JOIN ts_audio_asset a ON a.id = s.audio_asset_id
            WHERE e.dim = ? AND e.provider = ? AND e.model = ? AND s.id IN (\(placeholders))
            ORDER BY s.started_at_ms DESC;
            """
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            var idx: Int32 = 1
            sqlite3_bind_int(stmt, idx, Int32(requireDim)); idx += 1
            sqlite3_bind_text(stmt, idx, requireProvider, -1, SQLITE_TRANSIENT); idx += 1
            sqlite3_bind_text(stmt, idx, requireModel, -1, SQLITE_TRANSIENT); idx += 1
            for snapshotId in snapshotIds {
                sqlite3_bind_int64(stmt, idx, snapshotId)
                idx += 1
            }
            var rows: [EmbeddingCandidate] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let row = makeSearchRowUnified(from: stmt) else { continue }
                let blobPtr = sqlite3_column_blob(stmt, 12)
                let blobLen = Int(sqlite3_column_bytes(stmt, 12))
                let dim = Int(sqlite3_column_int(stmt, 13))
                var vector: [Float] = []
                if let ptr = blobPtr, blobLen >= dim * MemoryLayout<Float>.size {
                    let count = blobLen / MemoryLayout<Float>.size
                    vector = Array(UnsafeBufferPointer(start: ptr.assumingMemoryBound(to: Float.self), count: count))
                }
                rows.append(EmbeddingCandidate(result: makeSearchResult(from: row), vector: vector, dim: dim))
            }
            return rows
        }
    }
}
