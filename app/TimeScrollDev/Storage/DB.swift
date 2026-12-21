import Foundation
import CoreGraphics
import Vision
#if canImport(SQLCipher)
import SQLCipher
#else
import SQLite3
#endif

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

// Compact metadata row for timeline/search without N+1 lookups.
struct SnapshotMeta: Identifiable, Hashable {
    let id: Int64
    let startedAtMs: Int64
    let endedAtMs: Int64?
    let path: String
    let appBundleId: String?
    let appName: String?
    let thumbPath: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?
    let audioAssetId: Int64?
    let audioDurationMs: Int64?
    let displayKey: String?

    init(id: Int64,
         startedAtMs: Int64,
         endedAtMs: Int64?,
         path: String,
         appBundleId: String?,
         appName: String?,
         thumbPath: String?,
         captureKind: CaptureKind,
         audioSourceKind: AudioSourceKind?,
         audioAssetId: Int64?,
         audioDurationMs: Int64?,
         displayKey: String? = nil) {
        self.id = id
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.path = path
        self.appBundleId = appBundleId
        self.appName = appName
        self.thumbPath = thumbPath
        self.captureKind = captureKind
        self.audioSourceKind = audioSourceKind
        self.audioAssetId = audioAssetId
        self.audioDurationMs = audioDurationMs
        self.displayKey = displayKey
    }
}

// Search result row including raw text content for snippet building in UI
struct SearchResult: Identifiable, Hashable {
    let id: Int64
    let startedAtMs: Int64
    let endedAtMs: Int64?
    let path: String
    let appBundleId: String?
    let appName: String?
    let thumbPath: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?
    let audioAssetId: Int64?
    let audioDurationMs: Int64?
    let content: String
    let displayKey: String?

    init(id: Int64,
         startedAtMs: Int64,
         endedAtMs: Int64?,
         path: String,
         appBundleId: String?,
         appName: String?,
         thumbPath: String?,
         captureKind: CaptureKind,
         audioSourceKind: AudioSourceKind?,
         audioAssetId: Int64?,
         audioDurationMs: Int64?,
         content: String,
         displayKey: String? = nil) {
        self.id = id
        self.startedAtMs = startedAtMs
        self.endedAtMs = endedAtMs
        self.path = path
        self.appBundleId = appBundleId
        self.appName = appName
        self.thumbPath = thumbPath
        self.captureKind = captureKind
        self.audioSourceKind = audioSourceKind
        self.audioAssetId = audioAssetId
        self.audioDurationMs = audioDurationMs
        self.content = content
        self.displayKey = displayKey
    }
}


final class DB {
    static let shared = DB()
    private init() { queue.setSpecific(key: queueKey, value: true) }

    private(set) var db: OpaquePointer?
    private(set) var dbURL: URL?
    /// True while `db` was opened with the vault key (see `openWithSqlcipher`).
    private(set) var isKeyed = false
    private let plaintextOpenLock = NSLock()
    private var plaintextOpenBlockedValue = false
    /// Set while the vault converts the database file or a storage move relocates it: a plaintext
    /// connection opened then would write into a file that is about to be replaced or moved away.
    var plaintextOpenBlocked: Bool {
        get { plaintextOpenLock.lock(); defer { plaintextOpenLock.unlock() }; return plaintextOpenBlockedValue }
        set { plaintextOpenLock.lock(); plaintextOpenBlockedValue = newValue; plaintextOpenLock.unlock() }
    }
    private let queue = DispatchQueue(label: "com.timescroll.db")
    private let queueKey = DispatchSpecificKey<Bool>()
    private let reader = DBReadConnection()
    static let writerCacheSizeKiB = 16_000

    /// Runs a read-only block on the dedicated read connection. Blocks must not write and must
    /// not call back into writer methods (`onQueueSync`).
    func onReadQueueSync<T>(_ block: (OpaquePointer) throws -> T) throws -> T {
        if !reader.isConfigured {
            // Opening the writer creates/migrates the schema and publishes connection parameters.
            try onQueueSync { try openIfNeeded() }
        }
        return try reader.sync(block)
    }

    func onQueueSync<T>(_ block: () throws -> T) rethrows -> T {
        if DispatchQueue.getSpecific(key: queueKey) == true {
            return try block()
        }
        return try queue.sync { try block() }
    }

    func withWriteSavepoint<T>(_ block: () throws -> T) throws -> T {
        try onQueueSync {
            try openIfNeeded()
            guard let db else { throw NSError(domain: "TS.DB", code: 3) }
            func execute(_ sql: String) throws {
                let result = sqlite3_exec(db, sql, nil, nil, nil)
                guard result == SQLITE_OK else {
                    throw NSError(domain: "TS.DB", code: Int(result), userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
                }
            }
            // SQLite stacks identically named savepoints, so nested text writes remain atomic.
            try execute("SAVEPOINT snapshot_write;")
            do {
                let value = try block()
                try execute("RELEASE SAVEPOINT snapshot_write;")
                return value
            } catch {
                try? execute("ROLLBACK TO SAVEPOINT snapshot_write;")
                try? execute("RELEASE SAVEPOINT snapshot_write;")
                throw error
            }
        }
    }

    struct OCRBoxRow {
        let text: String
        let rect: CGRect
    }

    func openIfNeeded() throws {
        if db != nil { return }
        // Its file may be in another folder, half moved; opening here would start an empty one.
        if StorageMoveRecovery.isBlocking { throw StorageMoveRecovery.databaseError }
        try StoragePaths.withSecurityScope {
        // If vault is enabled but not unlocked, block DB access to avoid leaking metadata
        let vaultOn = (StoragePaths.sharedObject(forKey: "settings.vaultEnabled") != nil)
            ? StoragePaths.sharedBool(forKey: "settings.vaultEnabled")
            : false
        let unlocked = VaultKeys.shared.isUnlocked
        // When vault is enabled & unlocked the caller should have already opened via SQLCipherBridge.
        // We defensively refuse plaintext open in that case to avoid accidental downgrade.
        if vaultOn && unlocked { throw NSError(domain: "TS.DB", code: -101, userInfo: [NSLocalizedDescriptionKey: "Encrypted vault active; use SQLCipherBridge.openWithUnwrappedKeySilently() first"]) }
        if vaultOn && !unlocked { throw NSError(domain: "TS.DB", code: -100, userInfo: [NSLocalizedDescriptionKey: "Vault locked"]) }
        if plaintextOpenBlocked { throw NSError(domain: "TS.DB", code: -102, userInfo: [NSLocalizedDescriptionKey: "The database is being converted or moved"]) }
        // Resolve storage root (user-selected or default) and ensure it exists
        try StoragePaths.ensureRootExists()
        let url = StoragePaths.dbURL()
        dbURL = url
        var handle: OpaquePointer?
        if sqlite3_open(url.path, &handle) != SQLITE_OK { throw NSError(domain: "TS.DB", code: 1) }
        self.db = handle
        sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA temp_store=MEMORY;", nil, nil, nil)
        sqlite3_exec(handle, "PRAGMA cache_size=-\(Self.writerCacheSizeKiB);", nil, nil, nil)
        do {
            try createSchema()
            try migrateIfNeeded()
        } catch {
            // An encrypted file opened without a key must not stay half-open.
            close()
            throw error
        }
        reader.configure(url: url, key: nil)
        if let u = dbURL { fputs("[DB] opened at \(u.path)\n", stderr) }
        }
    }

    /// Opens the encrypted database with `key`. Throws (leaving the database closed) when
    /// SQLCipher is unavailable or the file cannot be read with this key and the vault settings.
    func openWithSqlcipher(key: Data) throws {
        if StorageMoveRecovery.isBlocking { throw StorageMoveRecovery.databaseError }
        // On the database queue, like every other use of the connection.
        try onQueueSync {
        try StoragePaths.withSecurityScope {
        // An open connection is reused only if it was keyed; never infer that from cipher_version.
        if db != nil {
            if isKeyed { return }
            close()
        }
        try StoragePaths.ensureRootExists()
        let url = StoragePaths.dbURL()
        dbURL = url
        var handle: OpaquePointer?
        guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
            sqlite3_close(handle)
            throw NSError(domain: "TS.DB", code: 1)
        }
        do {
            try SQLCipherSettings.apply(key: key, to: handle)
            try SQLCipherSettings.verifyReadable(handle)
        } catch {
            sqlite3_close(handle)
            throw error
        }
        self.db = handle
        isKeyed = true
        _ = sqlite3_exec(handle, "PRAGMA foreign_keys = ON;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA synchronous=NORMAL;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA temp_store=MEMORY;", nil, nil, nil)
        _ = sqlite3_exec(handle, "PRAGMA cache_size=-\(Self.writerCacheSizeKiB);", nil, nil, nil)
        // Immediately checkpoint and truncate WAL to avoid stale WAL pages causing HMAC issues
        _ = sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE);", nil, nil, nil)
        do {
            try createSchema()
            try migrateIfNeeded()
        } catch {
            close()
            throw error
        }
        reader.configure(url: url, key: key)
        // After schema ensures at least one write, verify the on-disk header is no longer the plaintext SQLite magic.
        verifyEncryptedHeader()
        }
        }
    }

    /// Waits for the write in progress, so the connection is never closed under it.
    func close() {
        reader.close()
        onQueueSync {
        // A new connection can reuse the old handle's address; its string ids must not carry over.
        Self.timeWarpValueCache.removeAll()
        if let handle = db, sqlite3_close(handle) != SQLITE_OK {
            // Unfinalized statements keep the file open; close as soon as they are released.
            fputs("[DB] close deferred: \(String(cString: sqlite3_errmsg(handle)))\n", stderr)
            sqlite3_close_v2(handle)
        }
        db = nil
        isKeyed = false
        }
    }

    // Log SQLCipher version if available; useful to verify encryption at runtime
    func logCipherVersion() {
        onQueueSync {
            guard let db = db else { return }
            var stmt: OpaquePointer?
            defer { sqlite3_finalize(stmt) }
            if sqlite3_prepare_v2(db, "PRAGMA cipher_version;", -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW, let c = sqlite3_column_text(stmt, 0) {
                    fputs("[SQLCipher] cipher_version=\(String(cString: c))\n", stderr)
                } else {
                    fputs("[SQLCipher] cipher_version=(unavailable)\n", stderr)
                }
            }
        }
    }

    private func createSchema() throws {
        guard let db = db else { return }
        let schema = """
        CREATE TABLE IF NOT EXISTS ts_snapshot (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at_ms INTEGER NOT NULL,
            ended_at_ms INTEGER,
            path TEXT NOT NULL,
            app_bundle_id TEXT,
            app_name TEXT,
            text_ref_id INTEGER,
            text_store_id INTEGER,
            capture_kind TEXT NOT NULL DEFAULT 'screen',
            source_kind TEXT,
            audio_asset_id INTEGER,
            compaction_profile TEXT,
            display_key TEXT,
            front_app_bundle_id TEXT,
            front_app_name TEXT
        );
        CREATE TABLE IF NOT EXISTS ts_audio_asset (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            started_at_ms INTEGER NOT NULL,
            ended_at_ms INTEGER NOT NULL,
            path TEXT NOT NULL,
            source_kind TEXT NOT NULL,
            bytes INTEGER,
            duration_ms INTEGER,
            mime TEXT NOT NULL DEFAULT 'audio/mp4',
            sample_rate INTEGER,
            channels INTEGER,
            transcript_json BLOB,
            transcription_status TEXT NOT NULL DEFAULT 'completed',
            transcription_error TEXT,
            transcription_model_id TEXT
        );
        -- L2-normalized sentence embeddings for semantic search
        CREATE TABLE IF NOT EXISTS ts_embedding (
            snapshot_id INTEGER NOT NULL,
            dim INTEGER NOT NULL,
            vec BLOB NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            provider TEXT NOT NULL DEFAULT 'apple-nl',
            model TEXT NOT NULL DEFAULT ''
        );
        CREATE TABLE IF NOT EXISTS ts_ocr_boxes (
            snapshot_id INTEGER NOT NULL,
            text TEXT NOT NULL,
            x REAL NOT NULL,
            y REAL NOT NULL,
            w REAL NOT NULL,
            h REAL NOT NULL
        );
        CREATE TABLE IF NOT EXISTS ts_usage_session (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            start_s REAL NOT NULL,
            end_s REAL
        );
        CREATE TABLE IF NOT EXISTS ts_text_store (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            sha256 TEXT NOT NULL UNIQUE,
            codec TEXT NOT NULL,
            original_bytes INTEGER NOT NULL,
            data BLOB NOT NULL
        );
        """
        if sqlite3_exec(db, schema, nil, nil, nil) != SQLITE_OK { throw NSError(domain: "TS.DB", code: 2) }
        Self.createMetaTableIfNeeded(db: db)
        Self.createDisplayTableIfNeeded(db: db)
        Self.createDisplayTopologyTableIfNeeded(db: db)
        Self.createOCRLayoutTableIfNeeded(db: db)
        Self.createTextIndexIfNeeded(db: db)
        Self.createSessionSketchTableIfNeeded(db: db)
        Self.createActivitySessionTablesIfNeeded(db: db)
        _ = sqlite3_exec(db, Self.orphanedActivitySessionDeletionSQL, nil, nil, nil)
        Self.createSummaryTablesIfNeeded(db: db)
        Self.createTimeWarpTablesIfNeeded(db: db)
        // Indices for faster joins and scans
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_started_at_ms ON ts_snapshot(started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_app_bundle_started_at_ms ON ts_snapshot(app_bundle_id, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_capture_kind_started_at_ms ON ts_snapshot(capture_kind, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_source_kind_started_at_ms ON ts_snapshot(source_kind, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_audio_asset_id ON ts_snapshot(audio_asset_id);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_text_store_id ON ts_snapshot(text_store_id);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_ocr_boxes_snapshot_id ON ts_ocr_boxes(snapshot_id);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_started_at_ms ON ts_audio_asset(started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_source_kind ON ts_audio_asset(source_kind);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_transcription_status ON ts_audio_asset(transcription_status);", nil, nil, nil)
        // Embedding indexes are created in `migrateIfNeeded`, once older tables have every column.
    }

    // Best-effort on-disk header verification; if the first 16 bytes still show the plain SQLite header
    // after opening with a key and creating schema, we warn so the user knows encryption isn't active.
    private func verifyEncryptedHeader() {
        guard let url = dbURL else { return }
        if let fh = try? FileHandle(forReadingFrom: url) {
            defer { try? fh.close() }
            let head = try? fh.read(upToCount: 16) ?? Data()
            if let head = head, let s = String(data: head, encoding: .utf8), s.hasPrefix("SQLite format 3") {
                fputs("[SQLCipher][WARN] On-disk header still plaintext. This indicates SQLCipher is not actually applied. Ensure the SQLCipher package is imported (import SQLCipher) and system libsqlite3 is not used.\n", stderr)
            } else {
                fputs("[SQLCipher] On-disk header does not match plaintext magic; looks encrypted.\n", stderr)
            }
        }
    }

    private func tableExists(_ name: String) -> Bool {
        guard let db = db else { return false }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "SELECT name FROM sqlite_master WHERE type='table' AND name=?;", -1, &stmt, nil) != SQLITE_OK { return false }
        sqlite3_bind_text(stmt, 1, name, -1, SQLITE_TRANSIENT)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private func columnExists(_ table: String, column: String) -> Bool {
        guard let db = db else { return false }
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) != SQLITE_OK { return false }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let cstr = sqlite3_column_text(stmt, 1) {
                if String(cString: cstr) == column { return true }
            }
        }
        return false
    }

    private func migrateIfNeeded() throws {
        guard let db = db else { return }
        defer { Self.repairUsageSessionsIfNeeded(db: db) }
        if tableExists("ts_snapshot") {
            if !columnExists("ts_snapshot", column: "ended_at_ms") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN ended_at_ms INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "app_bundle_id") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN app_bundle_id TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "app_name") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN app_name TEXT;", nil, nil, nil)
            }
            // Storage/metadata columns
            if !columnExists("ts_snapshot", column: "bytes") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN bytes INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "width") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN width INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "height") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN height INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "format") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN format TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "hash64") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN hash64 INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "thumb_path") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN thumb_path TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "text_ref_id") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN text_ref_id INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "text_store_id") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN text_store_id INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "capture_kind") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN capture_kind TEXT NOT NULL DEFAULT 'screen';", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "source_kind") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN source_kind TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "audio_asset_id") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN audio_asset_id INTEGER;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "compaction_profile") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN compaction_profile TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "display_key") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN display_key TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "front_app_bundle_id") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN front_app_bundle_id TEXT;", nil, nil, nil)
            }
            if !columnExists("ts_snapshot", column: "front_app_name") {
                _ = sqlite3_exec(db, "ALTER TABLE ts_snapshot ADD COLUMN front_app_name TEXT;", nil, nil, nil)
            }
            Self.createDisplayTableIfNeeded(db: db)
            Self.createDisplayTopologyTableIfNeeded(db: db)
            Self.backfillLegacyDisplayKeysIfNeeded(db: db)
            // After the backfill: building the index once is cheaper than updating it for every
            // backfilled row.
            _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_display_key_started_at_ms ON ts_snapshot(display_key, started_at_ms DESC);", nil, nil, nil)
            // Few rows have a front app that differs from their own; without this, looking one
            // up by it reads the whole table.
            _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_front_app ON ts_snapshot(front_app_bundle_id, started_at_ms DESC) WHERE front_app_bundle_id IS NOT NULL;", nil, nil, nil)
        }
        if !tableExists("ts_audio_asset") {
            let sql = """
            CREATE TABLE ts_audio_asset (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at_ms INTEGER NOT NULL,
                ended_at_ms INTEGER NOT NULL,
                path TEXT NOT NULL,
                source_kind TEXT NOT NULL,
                bytes INTEGER,
                duration_ms INTEGER,
                mime TEXT NOT NULL DEFAULT 'audio/mp4',
                sample_rate INTEGER,
                channels INTEGER,
                transcript_json BLOB,
                transcription_status TEXT NOT NULL DEFAULT 'completed',
                transcription_error TEXT,
                transcription_model_id TEXT
            );
            """
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
        if tableExists("ts_audio_asset") && !columnExists("ts_audio_asset", column: "transcription_status") {
            _ = sqlite3_exec(db, "ALTER TABLE ts_audio_asset ADD COLUMN transcription_status TEXT NOT NULL DEFAULT 'completed';", nil, nil, nil)
        }
        if tableExists("ts_audio_asset") && !columnExists("ts_audio_asset", column: "transcription_error") {
            _ = sqlite3_exec(db, "ALTER TABLE ts_audio_asset ADD COLUMN transcription_error TEXT;", nil, nil, nil)
        }
        if tableExists("ts_audio_asset") && !columnExists("ts_audio_asset", column: "transcription_model_id") {
            _ = sqlite3_exec(db, "ALTER TABLE ts_audio_asset ADD COLUMN transcription_model_id TEXT;", nil, nil, nil)
        }
        if !tableExists("ts_ocr_boxes") {
            let sql = "CREATE TABLE ts_ocr_boxes (snapshot_id INTEGER NOT NULL, text TEXT NOT NULL, x REAL NOT NULL, y REAL NOT NULL, w REAL NOT NULL, h REAL NOT NULL);"
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_ocr_boxes_snapshot_id ON ts_ocr_boxes(snapshot_id);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_app_bundle_started_at_ms ON ts_snapshot(app_bundle_id, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_capture_kind_started_at_ms ON ts_snapshot(capture_kind, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_source_kind_started_at_ms ON ts_snapshot(source_kind, started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_audio_asset_id ON ts_snapshot(audio_asset_id);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_started_at_ms ON ts_audio_asset(started_at_ms DESC);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_source_kind ON ts_audio_asset(source_kind);", nil, nil, nil)
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_audio_asset_transcription_status ON ts_audio_asset(transcription_status);", nil, nil, nil)
        if !tableExists("ts_text_store") {
            let sql = "CREATE TABLE ts_text_store (id INTEGER PRIMARY KEY AUTOINCREMENT, sha256 TEXT NOT NULL UNIQUE, codec TEXT NOT NULL, original_bytes INTEGER NOT NULL, data BLOB NOT NULL);"
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
        _ = sqlite3_exec(db, "CREATE INDEX IF NOT EXISTS idx_ts_snapshot_text_store_id ON ts_snapshot(text_store_id);", nil, nil, nil)
        if !tableExists("ts_embedding") {
            let sql = "CREATE TABLE ts_embedding (snapshot_id INTEGER NOT NULL, dim INTEGER NOT NULL, vec BLOB NOT NULL, updated_at_ms INTEGER NOT NULL, provider TEXT NOT NULL DEFAULT 'apple-nl', model TEXT NOT NULL DEFAULT '');"
            _ = sqlite3_exec(db, sql, nil, nil, nil)
        }
        // Migrate existing ts_embedding to add provider column
        if tableExists("ts_embedding") && !columnExists("ts_embedding", column: "provider") {
            _ = sqlite3_exec(db, "ALTER TABLE ts_embedding ADD COLUMN provider TEXT NOT NULL DEFAULT 'apple-nl';", nil, nil, nil)
        }
        // Add model column if missing
        if tableExists("ts_embedding") && !columnExists("ts_embedding", column: "model") {
            _ = sqlite3_exec(db, "ALTER TABLE ts_embedding ADD COLUMN model TEXT NOT NULL DEFAULT '';", nil, nil, nil)
        }
        if tableExists("ts_embedding") {
            migrateEmbeddingIdentityIfNeeded(db: db)
            Self.createEmbeddingIndexesIfNeeded(db: db)
        }
    }

    private func migrateEmbeddingIdentityIfNeeded(db: OpaquePointer) {
        guard embeddingTableNeedsIdentityMigration(db: db) else { return }
        _ = sqlite3_exec(db, "ALTER TABLE ts_embedding RENAME TO ts_embedding_legacy;", nil, nil, nil)
        let create = """
        CREATE TABLE ts_embedding (
            snapshot_id INTEGER NOT NULL,
            dim INTEGER NOT NULL,
            vec BLOB NOT NULL,
            updated_at_ms INTEGER NOT NULL,
            provider TEXT NOT NULL DEFAULT 'apple-nl',
            model TEXT NOT NULL DEFAULT ''
        );
        """
        _ = sqlite3_exec(db, create, nil, nil, nil)
        _ = sqlite3_exec(db, "INSERT INTO ts_embedding(snapshot_id, dim, vec, updated_at_ms, provider, model) SELECT snapshot_id, dim, vec, updated_at_ms, provider, model FROM ts_embedding_legacy;", nil, nil, nil)
        _ = sqlite3_exec(db, "DROP TABLE ts_embedding_legacy;", nil, nil, nil)
    }

    private func embeddingTableNeedsIdentityMigration(db: OpaquePointer) -> Bool {
        var stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(ts_embedding);", -1, &stmt, nil) == SQLITE_OK else { return false }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let name = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let isPrimaryKey = sqlite3_column_int(stmt, 5) > 0
            if name == "snapshot_id" && isPrimaryKey {
                return true
            }
        }
        return false
    }
}
