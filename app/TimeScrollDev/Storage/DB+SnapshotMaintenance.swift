import Foundation
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

extension DB {
    func clearFTS() throws {
        try onQueueSync {
            try openIfNeeded()
            guard let db = db else { return }
            _ = sqlite3_exec(db, "INSERT INTO ts_text_index(ts_text_index) VALUES('delete-all');", nil, nil, nil)
            _ = sqlite3_exec(db, "DELETE FROM ts_text;", nil, nil, nil)
            _ = sqlite3_exec(db, "DELETE FROM ts_text_chunk;", nil, nil, nil)
            _ = sqlite3_exec(db, "DELETE FROM ts_text_store;", nil, nil, nil)
            _ = sqlite3_exec(db, "UPDATE ts_snapshot SET text_ref_id=NULL, text_store_id=NULL;", nil, nil, nil)
            _ = sqlite3_exec(db, "DELETE FROM ts_session_sketch; \(Self.allSessionDaysDeletionSQL)", nil, nil, nil)
            _ = sqlite3_exec(db, Self.allRangeSummariesDeletionSQL, nil, nil, nil)
        }
    }

    /// Deletes rows older than `days`, then removes their media once the deletion is committed.
    /// Returns the number of snapshot rows removed.
    @discardableResult
    func purgeOlderThan(days: Int) throws -> Int {
        let cutoff = Int64(Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970 * 1000)
        let (removedRows, unreferencedPaths) = try onQueueSync { () -> (Int, [String]) in
            try openIfNeeded()
            guard let db = db else { return (0, []) }
            var candidates = Set<String>()
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            if sqlite3_prepare_v2(db, "SELECT path, thumb_path FROM ts_snapshot WHERE started_at_ms < ?;", -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int64(stmt, 1, cutoff)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let c = sqlite3_column_text(stmt, 0) { candidates.insert(String(cString: c)) }
                    if let c = sqlite3_column_text(stmt, 1) { candidates.insert(String(cString: c)) }
                }
            }
            // Time Warp records do not depend on media, so they are purged even when no media expired.
            try? purgeTimeWarpRecords(olderThan: cutoff)
            // Nor does the log of which displays were connected.
            Self.pruneDisplayTopology(endedBefore: cutoff, db: db)
            guard !candidates.isEmpty else { return (0, []) }

            let expiredIds = "SELECT id FROM ts_snapshot WHERE started_at_ms < \(cutoff)"
            let textDeletes = Self.textIndexDeletionSQL(snapshotIdsSQL: expiredIds, legacyTablesExist: Self.legacyTextTablesExist(db: db))
            let sql = """
            BEGIN IMMEDIATE;
            \(textDeletes)
            \(Self.ocrLayoutDeletionSQL(snapshotIdsSQL: expiredIds))
            DELETE FROM ts_embedding WHERE snapshot_id IN (SELECT id FROM ts_snapshot WHERE started_at_ms < \(cutoff));
            DELETE FROM ts_snapshot WHERE started_at_ms < \(cutoff);
            DELETE FROM ts_text_store WHERE id NOT IN (SELECT DISTINCT text_store_id FROM ts_snapshot WHERE text_store_id IS NOT NULL);
            \(Self.orphanedSessionSketchDeletionSQL)
            DELETE FROM ts_session_day WHERE window_start_ms < \(cutoff);
            \(Self.orphanedActivitySessionDeletionSQL)
            \(Self.summaryRetentionSQL(cutoffMs: cutoff))
            COMMIT;
            """
            let before = sqlite3_total_changes(db)
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                let message = String(cString: sqlite3_errmsg(db))
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                throw NSError(domain: "TS.DB", code: 80, userInfo: [NSLocalizedDescriptionKey: message])
            }
            let removed = Int(sqlite3_total_changes(db) - before)
            // A 60 s HEVC segment can straddle the cutoff; keep media still referenced by newer rows.
            let stillReferenced = mediaPathsReferenced(fromMs: cutoff, toMs: cutoff + 5 * 60_000, db: db)
            return (removed, Array(candidates.subtracting(stillReferenced)))
        }
        let fm = FileManager.default
        for path in unreferencedPaths {
            let url = URL(fileURLWithPath: path)
            if !StoragePaths.archiveSnapshotToBackupIfEnabled(url) { _ = try? fm.removeItem(at: url) }
        }
        purgeOrphanedAudioAssets()
        return removedRows
    }

    private func mediaPathsReferenced(fromMs: Int64, toMs: Int64, db: OpaquePointer) -> Set<String> {
        var referenced = Set<String>()
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = "SELECT path, thumb_path FROM ts_snapshot WHERE started_at_ms >= ? AND started_at_ms < ?;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return referenced }
        sqlite3_bind_int64(stmt, 1, fromMs)
        sqlite3_bind_int64(stmt, 2, toMs)
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let c = sqlite3_column_text(stmt, 0) { referenced.insert(String(cString: c)) }
            if let c = sqlite3_column_text(stmt, 1) { referenced.insert(String(cString: c)) }
        }
        return referenced
    }

    /// Deletes one snapshot row, then removes media no remaining row uses once the deletion is
    /// committed. A shared HEVC segment stays while other snapshots of its minute remain.
    func deleteSnapshot(id: Int64) throws {
        let files = try onQueueSync { () -> [String] in
            try openIfNeeded()
            guard let db = db else { return [] }
            let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
            let files = try Self.deleteSnapshot(id: id, nowMs: nowMs, db: db)
            Self.timeWarpValueCache.removeAll()
            return files
        }
        let fm = FileManager.default
        for file in files { _ = try? fm.removeItem(atPath: file) }
        purgeOrphanedAudioAssets()
    }

    /// Deletes one snapshot row and its dependent records on `db`, returning media paths that no
    /// remaining row nearby still uses. Uses indexes (`id`, `text_store_id`, `started_at_ms`) so
    /// single-row deletes never scan `ts_snapshot` or `ts_text_store`.
    static func deleteSnapshot(id: Int64, nowMs: Int64, db: OpaquePointer) throws -> [String] {
        var path: String?
        var thumbPath: String?
        var startedAtMs: Int64 = 0
        var isScreen = false
        var textStoreId: Int64?
        var found = false
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let selectSQL = "SELECT path, thumb_path, started_at_ms, capture_kind, text_store_id FROM ts_snapshot WHERE id=? LIMIT 1;"
        if sqlite3_prepare_v2(db, selectSQL, -1, &stmt, nil) == SQLITE_OK {
            sqlite3_bind_int64(stmt, 1, id)
            if sqlite3_step(stmt) == SQLITE_ROW {
                found = true
                if let c = sqlite3_column_text(stmt, 0) { path = String(cString: c) }
                if let c = sqlite3_column_text(stmt, 1) { thumbPath = String(cString: c) }
                startedAtMs = sqlite3_column_int64(stmt, 2)
                isScreen = sqlite3_column_text(stmt, 3).map { String(cString: $0) } == CaptureKind.screen.rawValue
                if sqlite3_column_type(stmt, 4) != SQLITE_NULL {
                    textStoreId = sqlite3_column_int64(stmt, 4)
                }
            }
        }
        guard found else { return [] }

        // The frame stood for the time until the next one; its Time Warp records go with it.
        if isScreen {
            let frameEndMs = Self.timeWarpFrameEndMs(startedAtMs: startedAtMs, db: db)
            try Self.deleteTimeWarpRecords(fromMs: startedAtMs, toMs: frameEndMs, db: db)
        }

        let textCleanupSQL: String
        if let textStoreId {
            textCleanupSQL = """
            DELETE FROM ts_text_store WHERE id = \(textStoreId) AND NOT EXISTS (SELECT 1 FROM ts_snapshot WHERE text_store_id = \(textStoreId));
            DELETE FROM ts_session_sketch WHERE text_store_id = \(textStoreId) AND NOT EXISTS (SELECT 1 FROM ts_text_store WHERE id = \(textStoreId));
            """
        } else {
            textCleanupSQL = ""
        }

        let sql = """
        BEGIN IMMEDIATE;
        \(Self.textIndexDeletionSQL(snapshotIdsSQL: "\(id)", legacyTablesExist: Self.legacyTextTablesExist(db: db)))
        \(Self.ocrLayoutDeletionSQL(snapshotIdsSQL: "\(id)"))
        DELETE FROM ts_embedding WHERE snapshot_id=\(id);
        DELETE FROM ts_snapshot WHERE id=\(id);
        \(textCleanupSQL)
        \(Self.sessionDayInvalidationSQL(windowContaining: "\(startedAtMs)"))
        \(Self.summaryInvalidationSQL(captureAt: "\(startedAtMs)"))
        COMMIT;
        """
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let message = String(cString: sqlite3_errmsg(db))
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            throw NSError(domain: "TS.DB", code: 81, userInfo: [NSLocalizedDescriptionKey: message])
        }
        return DeletedSnapshotMedia.filesToRemove(path: path, thumbPath: thumbPath, startedAtMs: startedAtMs, nowMs: nowMs) { file in
            // Unknown (query failed) counts as referenced, so the file is kept.
            isMediaReferenced(DeletedSnapshotMedia.equivalentPaths(of: file), nearMs: startedAtMs, db: db) ?? true
        }
    }

    /// Whether any remaining row near `nearMs` uses one of `paths` as its media or thumbnail;
    /// nil if the query fails. Rows share media only within one segment (~1 min), so scoping to
    /// `mediaShareBounds` stays on `idx_ts_snapshot_started_at_ms` instead of scanning the table.
    private static func isMediaReferenced(_ paths: [String], nearMs: Int64, db: OpaquePointer) -> Bool? {
        let bounds = mediaShareBounds(fromMs: nearMs, throughMs: nearMs)
        let placeholders = paths.map { _ in "?" }.joined(separator: ",")
        let sql = """
        SELECT 1 FROM ts_snapshot
        WHERE started_at_ms >= ? AND started_at_ms <= ?
          AND (path IN (\(placeholders)) OR thumb_path IN (\(placeholders)))
        LIMIT 1;
        """
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        sqlite3_bind_int64(stmt, 1, bounds.lowerBound)
        sqlite3_bind_int64(stmt, 2, bounds.upperBound)
        for (offset, path) in (paths + paths).enumerated() {
            sqlite3_bind_text(stmt, Int32(offset + 3), path, -1, SQLITE_TRANSIENT)
        }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: return nil
        }
    }
}
