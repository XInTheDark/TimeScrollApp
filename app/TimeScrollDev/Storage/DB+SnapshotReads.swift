import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

extension DB {
    /// Whether a row for this capture is already stored.
    func snapshotExists(startedAtMs: Int64, path: String) throws -> Bool {
        try onReadQueueSync { db in
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT 1 FROM ts_snapshot WHERE started_at_ms = ? AND path = ? LIMIT 1;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw NSError(domain: "TS.DB", code: 19, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
            sqlite3_bind_int64(stmt, 1, startedAtMs)
            sqlite3_bind_text(stmt, 2, path, -1, SQLITE_TRANSIENT)
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: return true
            case SQLITE_DONE: return false
            default: throw NSError(domain: "TS.DB", code: 20, userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
    }

    func distinctApps() throws -> [(bundleId: String, name: String)] {
        try onReadQueueSync { db in
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        // Use latest observed app_name per bundle id for better label accuracy
        let sql = """
        SELECT s.app_bundle_id,
               (
                   SELECT s2.app_name
                   FROM ts_snapshot s2
                   WHERE s2.app_bundle_id = s.app_bundle_id AND s2.app_name IS NOT NULL
                   ORDER BY s2.started_at_ms DESC
                   LIMIT 1
               ) AS name
        FROM ts_snapshot s
        WHERE s.app_bundle_id IS NOT NULL
        GROUP BY s.app_bundle_id
        ORDER BY COALESCE(name, s.app_bundle_id);
        """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            return []
        }
        var result: [(String, String)] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let bidC = sqlite3_column_text(stmt, 0) {
                let bid = String(cString: bidC)
                let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? bid
                result.append((bid, name))
            }
        }
        return result
        }
    }

    struct SnapshotRow: Identifiable, Hashable { let id: Int64; let startedAtMs: Int64; let path: String }
    struct EmbeddingRebuildRow: Identifiable, Hashable {
        let id: Int64
        let startedAtMs: Int64
        let path: String
        let thumbPath: String?
        let captureKind: CaptureKind
    }

    func listSnapshots(limit: Int = 50) throws -> [SnapshotRow] {
        try onQueueSync {
        try openIfNeeded()
        guard let db = db else { return [] }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "SELECT id, started_at_ms, path FROM ts_snapshot ORDER BY started_at_ms DESC LIMIT ?;", -1, &stmt, nil) != SQLITE_OK {
            return []
        }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var rows: [SnapshotRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let id = sqlite3_column_int64(stmt, 0)
            let ts = sqlite3_column_int64(stmt, 1)
            let path = String(cString: sqlite3_column_text(stmt, 2))
            rows.append(SnapshotRow(id: id, startedAtMs: ts, path: path))
        }
        return rows
        }
    }

    func listPlaintextSnapshots(limit: Int = 10_000, afterID: Int64 = 0) throws -> [SnapshotRow] {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return [] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT id, started_at_ms, path FROM ts_snapshot WHERE path NOT LIKE '%.tse' AND id > ? ORDER BY id ASC LIMIT ?;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK { throw NSError(domain: "TS.DB", code: 18) }
            sqlite3_bind_int64(stmt, 1, afterID)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            var rows: [SnapshotRow] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let ts = sqlite3_column_int64(stmt, 1)
                let path = String(cString: sqlite3_column_text(stmt, 2))
                rows.append(SnapshotRow(id: id, startedAtMs: ts, path: path))
            }
            return rows
        }
    }

    /// Rows whose poster is still a plaintext file; `path` holds the poster path.
    func listPlaintextThumbs(limit: Int = 10_000, afterID: Int64 = 0) throws -> [SnapshotRow] {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return [] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT id, started_at_ms, thumb_path FROM ts_snapshot WHERE thumb_path IS NOT NULL AND thumb_path <> '' AND thumb_path NOT LIKE '%.tse' AND id > ? ORDER BY id ASC LIMIT ?;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK { throw NSError(domain: "TS.DB", code: 18) }
            sqlite3_bind_int64(stmt, 1, afterID)
            sqlite3_bind_int(stmt, 2, Int32(limit))
            var rows: [SnapshotRow] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let ts = sqlite3_column_int64(stmt, 1)
                let path = String(cString: sqlite3_column_text(stmt, 2))
                rows.append(SnapshotRow(id: id, startedAtMs: ts, path: path))
            }
            return rows
        }
    }

    func listSnapshotsForEmbeddingRebuild() throws -> [EmbeddingRebuildRow] {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return [] }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            let sql = "SELECT id, started_at_ms, path, thumb_path, capture_kind FROM ts_snapshot ORDER BY started_at_ms ASC;"
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            var rows: [EmbeddingRebuildRow] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(stmt, 0)
                let startedAtMs = sqlite3_column_int64(stmt, 1)
                let path = String(cString: sqlite3_column_text(stmt, 2))
                let thumbPath = sqlite3_column_text(stmt, 3).map { String(cString: $0) }
                let captureKind = captureKindValue(from: sqlite3_column_text(stmt, 4))
                rows.append(EmbeddingRebuildRow(id: id,
                                                startedAtMs: startedAtMs,
                                                path: path,
                                                thumbPath: thumbPath,
                                                captureKind: captureKind))
            }
            return rows
        }
    }

}
