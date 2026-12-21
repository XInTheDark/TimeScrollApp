import Foundation
import CoreGraphics
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

extension DB {
    func insertSnapshot(
        startedAtMs: Int64,
        endedAtMs: Int64? = nil,
        path: String,
        text: String,
        appBundleId: String?,
        appName: String?,
        boxes: [OCRLine] = [],
        bytes: Int64? = nil,
        width: Int? = nil,
        height: Int? = nil,
        format: String? = nil,
        hash64: Int64? = nil,
        thumbPath: String? = nil,
        textRefId: Int64? = nil,
        captureKind: CaptureKind = .screen,
        sourceKind: AudioSourceKind? = nil,
        audioAssetId: Int64? = nil,
        displayKey: String? = nil,
        frontAppBundleId: String? = nil,
        frontAppName: String? = nil
    ) throws -> Int64 {
        try withWriteSavepoint {
        try openIfNeeded()
        guard let db = db else { throw NSError(domain: "TS.DB", code: 3) }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        let sql = """
        INSERT INTO ts_snapshot(started_at_ms, ended_at_ms, path, app_bundle_id, app_name, bytes, width, height, format, hash64, thumb_path, text_ref_id, capture_kind, source_kind, audio_asset_id, display_key, front_app_bundle_id, front_app_name)
        VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK {
            throw NSError(domain: "TS.DB", code: 4)
        }
        sqlite3_bind_int64(stmt, 1, startedAtMs)
        if let endedAtMs { sqlite3_bind_int64(stmt, 2, endedAtMs) } else { sqlite3_bind_null(stmt, 2) }
        sqlite3_bind_text(stmt, 3, path, -1, SQLITE_TRANSIENT)
        if let b = appBundleId { sqlite3_bind_text(stmt, 4, b, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 4) }
        if let n = appName { sqlite3_bind_text(stmt, 5, n, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 5) }
        if let v = bytes { sqlite3_bind_int64(stmt, 6, v) } else { sqlite3_bind_null(stmt, 6) }
        if let v = width { sqlite3_bind_int(stmt, 7, Int32(v)) } else { sqlite3_bind_null(stmt, 7) }
        if let v = height { sqlite3_bind_int(stmt, 8, Int32(v)) } else { sqlite3_bind_null(stmt, 8) }
        if let v = format { sqlite3_bind_text(stmt, 9, v, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 9) }
        if let v = hash64 { sqlite3_bind_int64(stmt, 10, v) } else { sqlite3_bind_null(stmt, 10) }
        if let v = thumbPath { sqlite3_bind_text(stmt, 11, v, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 11) }
        if let v = textRefId { sqlite3_bind_int64(stmt, 12, v) } else { sqlite3_bind_null(stmt, 12) }
        sqlite3_bind_text(stmt, 13, captureKind.rawValue, -1, SQLITE_TRANSIENT)
        if let sourceKind { sqlite3_bind_text(stmt, 14, sourceKind.rawValue, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 14) }
        if let audioAssetId { sqlite3_bind_int64(stmt, 15, audioAssetId) } else { sqlite3_bind_null(stmt, 15) }
        if let displayKey { sqlite3_bind_text(stmt, 16, displayKey, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 16) }
        if let frontAppBundleId { sqlite3_bind_text(stmt, 17, frontAppBundleId, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 17) }
        if let frontAppName { sqlite3_bind_text(stmt, 18, frontAppName, -1, SQLITE_TRANSIENT) } else { sqlite3_bind_null(stmt, 18) }
        if sqlite3_step(stmt) != SQLITE_DONE { throw NSError(domain: "TS.DB", code: 5) }
        let rowId = sqlite3_last_insert_rowid(db)

        if !boxes.isEmpty {
            try Self.writeOCRLayout(snapshotId: rowId, boxes: boxes, db: db)
        }
        if !text.isEmpty {
            try updateFTS(rowId: rowId, content: text)
        }
        return rowId
        }
    }

    /// Moves the rows that use `oldPath` (and the audio asset stored there) to `newPath`. `nearMs`
    /// is the capture time of one of those rows; see `mediaShareBounds`. Throws if no row moved.
    func updateSnapshotPath(oldPath: String, newPath: String, nearMs: Int64, bytes: Int64?, format: String?) throws {
        try withWriteSavepoint {
            try openIfNeeded()
            guard let db = db else { throw NSError(domain: "TS.DB", code: 3) }
            try Self.updateSnapshotPath(oldPath: oldPath, newPath: newPath, nearMs: nearMs, bytes: bytes, format: format, db: db)
        }
    }

    static func updateSnapshotPath(oldPath: String, newPath: String, nearMs: Int64, bytes: Int64?, format: String?, db: OpaquePointer) throws {
        let bounds = mediaShareBounds(fromMs: nearMs, throughMs: nearMs)
        var sets: [String] = ["path=?"]
        if bytes != nil { sets.append("bytes=?") }
        if format != nil { sets.append("format=?") }
        let sql = "UPDATE ts_snapshot SET \(sets.joined(separator: ", ")) WHERE started_at_ms >= ? AND started_at_ms <= ? AND path=?;"
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) != SQLITE_OK { throw NSError(domain: "TS.DB", code: 14) }
        var idx: Int32 = 1
        sqlite3_bind_text(stmt, idx, newPath, -1, SQLITE_TRANSIENT); idx += 1
        if let v = bytes { sqlite3_bind_int64(stmt, idx, v); idx += 1 }
        if let v = format { sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT); idx += 1 }
        sqlite3_bind_int64(stmt, idx, bounds.lowerBound); idx += 1
        sqlite3_bind_int64(stmt, idx, bounds.upperBound); idx += 1
        sqlite3_bind_text(stmt, idx, oldPath, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) > 0 else { throw NSError(domain: "TS.DB", code: 15) }
        // An audio asset starts when its capture row does.
        var audio: OpaquePointer?
        defer { sqlite3_finalize(audio) }
        let audioSQL = "UPDATE ts_audio_asset SET path=? WHERE started_at_ms >= ? AND started_at_ms <= ? AND path=?;"
        guard sqlite3_prepare_v2(db, audioSQL, -1, &audio, nil) == SQLITE_OK else { throw NSError(domain: "TS.DB", code: 16) }
        sqlite3_bind_text(audio, 1, newPath, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(audio, 2, bounds.lowerBound)
        sqlite3_bind_int64(audio, 3, bounds.upperBound)
        sqlite3_bind_text(audio, 4, oldPath, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(audio) == SQLITE_DONE else { throw NSError(domain: "TS.DB", code: 17) }
    }

    /// Scan all snapshots and rewrite any `path`/`thumb_path` entries that are not
    /// under the current `StoragePaths.snapshotsDir()` root to use the current root.
    /// Returns the number of rows updated (path + thumb updates counted separately).
    func updateSnapshotPathsToCurrentRoot() -> Int {
        return (try? onQueueSync { () -> Int in
            try openIfNeeded()
            guard let db = db else { return 0 }

            let snapshotsDirPath = StoragePaths.snapshotsDir().path

            // Select id, path, thumb_path
            var selStmt: OpaquePointer?
            defer { sqlite3_finalize(selStmt) }
            if sqlite3_prepare_v2(db, "SELECT id, path, thumb_path FROM ts_snapshot;", -1, &selStmt, nil) != SQLITE_OK { return 0 }

            // Prepare update statements by id
            var updPathStmt: OpaquePointer?
            var updThumbStmt: OpaquePointer?
            defer { sqlite3_finalize(updPathStmt); sqlite3_finalize(updThumbStmt) }
            let updPathSQL = "UPDATE ts_snapshot SET path=? WHERE id=?;"
            let updThumbSQL = "UPDATE ts_snapshot SET thumb_path=? WHERE id=?;"
            _ = sqlite3_prepare_v2(db, updPathSQL, -1, &updPathStmt, nil)
            _ = sqlite3_prepare_v2(db, updThumbSQL, -1, &updThumbStmt, nil)

            var changed = 0

            while sqlite3_step(selStmt) == SQLITE_ROW {
                let id = sqlite3_column_int64(selStmt, 0)
                guard let cpath = sqlite3_column_text(selStmt, 1) else { continue }
                let path = String(cString: cpath)
                var thumb: String? = nil
                if let cthumb = sqlite3_column_text(selStmt, 2) { thumb = String(cString: cthumb) }

                // If path not already under current snapshots dir, try to rewrite it.
                if !path.hasPrefix(snapshotsDirPath) {
                    var newPath: String? = nil
                    if let r = path.range(of: "/Snapshots/") {
                        let suffix = String(path[r.upperBound...])
                        newPath = (snapshotsDirPath as NSString).appendingPathComponent(suffix)
                    } else if let r = path.range(of: "Snapshots/") {
                        let suffix = String(path[r.upperBound...])
                        newPath = (snapshotsDirPath as NSString).appendingPathComponent(suffix)
                    } else {
                        // Fallback: move by filename into snapshots root
                        let filename = URL(fileURLWithPath: path).lastPathComponent
                        newPath = (snapshotsDirPath as NSString).appendingPathComponent(filename)
                    }
                    if let np = newPath {
                        if sqlite3_bind_text(updPathStmt, 1, np, -1, SQLITE_TRANSIENT) == SQLITE_OK && sqlite3_bind_int64(updPathStmt, 2, id) == SQLITE_OK {
                            _ = sqlite3_step(updPathStmt)
                            sqlite3_reset(updPathStmt)
                            changed += 1
                        }
                    }
                }

                // Thumb handling
                if let t = thumb, !t.hasPrefix(snapshotsDirPath) {
                    var newThumb: String? = nil
                    if let r = t.range(of: "/Snapshots/") {
                        let suffix = String(t[r.upperBound...])
                        newThumb = (snapshotsDirPath as NSString).appendingPathComponent(suffix)
                    } else if let r = t.range(of: "Snapshots/") {
                        let suffix = String(t[r.upperBound...])
                        newThumb = (snapshotsDirPath as NSString).appendingPathComponent(suffix)
                    } else {
                        let filename = URL(fileURLWithPath: t).lastPathComponent
                        newThumb = (snapshotsDirPath as NSString).appendingPathComponent(filename)
                    }
                    if let nt = newThumb {
                        if sqlite3_bind_text(updThumbStmt, 1, nt, -1, SQLITE_TRANSIENT) == SQLITE_OK && sqlite3_bind_int64(updThumbStmt, 2, id) == SQLITE_OK {
                            _ = sqlite3_step(updThumbStmt)
                            sqlite3_reset(updThumbStmt)
                            changed += 1
                        }
                    }
                }
            }

            return changed
        }) ?? 0 }

}
