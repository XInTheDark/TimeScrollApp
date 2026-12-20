import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

/// Cost of the embedding stats check that runs before every fresh AI search, on 100k and 500k
/// synthetic embeddings of real size (512 floats, one per snapshot). "Before" uses the embedding
/// indexes the app created until now; "after" applies `DB.createEmbeddingIndexesIfNeeded` to the
/// same data. Both run the production query (`DB.embeddingStats(…, db:)`) on a read connection set
/// up like `DBReadConnection`. Also times the one-time index migration, the matrix load query and
/// one embedding upsert under each index set, and measures index size. Opt-in with
/// `TEST_RUNNER_TIMESCROLL_BENCHMARKS=1`; timings are reported, not gated. With
/// `TIMESCROLL_BENCHMARK_OUTPUT` set, results are also written there as JSON.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARKS"] == "1"))
final class EmbeddingStatsBenchmarks {
  private static let dim = 512
  private static let provider = "mobileclip"
  private static let model = "mobileclip-s2"
  private static let stepMs: Int64 = 5_000
  private static let start: Int64 = 1_735_689_600_000
  private static let querySamples = 7
  private static let loadSamples = 3
  private static let upserts = 1_000
  private static let commitEvery = 20_000
  private static let vectorPool: [[Float]] = makeVectorPool(count: 256)
  private static let databaseKind = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_CIPHER"] == "1" ? "sqlcipher" : "plain"

  private let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("embedding-stats-\(UUID().uuidString).sqlite")
  private let db: OpaquePointer
  private var reader: OpaquePointer?
  private var rows = 0

  init() throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw NSError(domain: "bench", code: 1) }
    db = handle
    BenchmarkEncryption.applyIfRequested(to: db)
    exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-\(DB.writerCacheSizeKiB);")
    // The real tables' columns; the embedding indexes are the ones the app created before this change.
    exec("""
    CREATE TABLE ts_snapshot (id INTEGER PRIMARY KEY AUTOINCREMENT, started_at_ms INTEGER NOT NULL, ended_at_ms INTEGER,
                              path TEXT NOT NULL, app_bundle_id TEXT, app_name TEXT, text_ref_id INTEGER, text_store_id INTEGER,
                              capture_kind TEXT NOT NULL DEFAULT 'screen', source_kind TEXT, audio_asset_id INTEGER,
                              compaction_profile TEXT, bytes INTEGER, width INTEGER, height INTEGER, format TEXT,
                              hash64 INTEGER, thumb_path TEXT);
    CREATE INDEX idx_started ON ts_snapshot(started_at_ms DESC);
    CREATE INDEX idx_app ON ts_snapshot(app_bundle_id, started_at_ms DESC);
    CREATE INDEX idx_capture ON ts_snapshot(capture_kind, started_at_ms DESC);
    CREATE INDEX idx_source ON ts_snapshot(source_kind, started_at_ms DESC);
    CREATE INDEX idx_audio ON ts_snapshot(audio_asset_id);
    CREATE INDEX idx_store ON ts_snapshot(text_store_id);
    CREATE TABLE ts_embedding (snapshot_id INTEGER NOT NULL, dim INTEGER NOT NULL, vec BLOB NOT NULL, updated_at_ms INTEGER NOT NULL,
                               provider TEXT NOT NULL DEFAULT 'apple-nl', model TEXT NOT NULL DEFAULT '');
    """)
    exec(Self.previousEmbeddingIndexesSQL)
  }

  /// The embedding indexes the app created before `DB.createEmbeddingIndexesIfNeeded`.
  private static let previousEmbeddingIndexesSQL = """
  CREATE UNIQUE INDEX IF NOT EXISTS idx_ts_embedding_identity ON ts_embedding(snapshot_id, provider, model);
  CREATE INDEX IF NOT EXISTS idx_ts_embedding_dim ON ts_embedding(dim);
  CREATE INDEX IF NOT EXISTS idx_ts_embedding_model ON ts_embedding(model);
  CREATE INDEX IF NOT EXISTS idx_ts_embedding_provider_model ON ts_embedding(provider, model);
  DROP INDEX IF EXISTS idx_ts_embedding_stats;
  """

  deinit {
    sqlite3_close(reader)
    sqlite3_close(db)
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
  }

  @Test(arguments: [100_000, 500_000]) func statsCheck(rows: Int) throws {
    self.rows = rows
    seed()
    openReader()
    report("seeded_rows", Double(rows), "rows")
    let expected = stats()
    #expect(expected.count == rows)

    measureIndexSet("before")
    let beforeUsed = usedBytes()
    let migrate = time { DB.createEmbeddingIndexesIfNeeded(db: db) }
    report("index_migration_once", migrate, "ms")
    checkpoint()
    report("index_bytes_per_embedding_change", Double(usedBytes() - beforeUsed) / Double(rows), "bytes")
    #expect(stats() == expected)
    #expect(plan(of: statsSQL).contains("COVERING INDEX idx_ts_embedding_stats"))
    measureIndexSet("after")

    // Remaining cost without the snapshot join; the app keeps the join, so this is for reference.
    report("stats_without_join", median(Self.querySamples) { _ in _ = scalar(statsWithoutJoinSQL) }, "ms")

    // Write cost: the two index sets alternate on the same data, so drift between runs shows.
    for round in 1...2 {
      exec(Self.previousEmbeddingIndexesSQL)
      report("upsert_before_round\(round)", upsertMedian(), "ms")
      DB.createEmbeddingIndexesIfNeeded(db: db)
      report("upsert_after_round\(round)", upsertMedian(), "ms")
    }

    // Alternative column order: newest update before snapshot id.
    let withStats = usedBytes()
    exec("DROP INDEX idx_ts_embedding_stats;")
    checkpoint()
    report("stats_index_bytes_per_embedding", Double(withStats - usedBytes()) / Double(rows), "bytes")
    exec("CREATE INDEX idx_alt ON ts_embedding(provider, model, dim, updated_at_ms, snapshot_id);")
    checkpoint()
    #expect(stats() == expected)
    #expect(plan(of: statsSQL).contains("COVERING INDEX idx_alt"))
    report("stats_alt_updated_first", median(Self.querySamples) { _ in _ = stats() }, "ms")
  }
}

// MARK: - Measurements

private extension EmbeddingStatsBenchmarks {
  var statsSQL: String {
    """
    SELECT COUNT(*), COALESCE(MAX(e.updated_at_ms), 0)
    FROM ts_embedding e
    JOIN ts_snapshot s ON s.id = e.snapshot_id
    WHERE e.dim = \(Self.dim) AND e.provider = '\(Self.provider)' AND e.model = '\(Self.model)';
    """
  }

  var statsWithoutJoinSQL: String {
    "SELECT COUNT(*), MAX(updated_at_ms) FROM ts_embedding WHERE dim = \(Self.dim) AND provider = '\(Self.provider)' AND model = '\(Self.model)';"
  }

  /// Verbatim from `DB.embeddingMatrixRows`, which this change leaves as is; only its plan can change.
  var matrixRowsSQL: String {
    """
    SELECT e.rowid, s.id, s.started_at_ms, s.app_bundle_id, s.capture_kind, s.source_kind, e.vec, e.updated_at_ms
    FROM ts_embedding e
    JOIN ts_snapshot s ON s.id = e.snapshot_id
    WHERE e.dim = ? AND e.provider = ? AND e.model = ? AND e.rowid > ?
    ORDER BY e.rowid
    LIMIT ?;
    """
  }

  func measureIndexSet(_ label: String) {
    print("PLAN \(label) stats: \(plan(of: statsSQL))")
    print("PLAN \(label) matrix: \(plan(of: matrixRowsSQL))")
    report("stats_\(label)", median(Self.querySamples) { _ in _ = stats() }, "ms")
    report("matrix_load_query_\(label)", median(Self.loadSamples) { _ in
      #expect(loadMatrixRows() == rows)
    }, "ms")
    report("db_used_mb_\(label)", Double(usedBytes()) / 1_048_576, "MB")
  }

  func stats() -> EmbeddingStats {
    DB.embeddingStats(requireDim: Self.dim, requireProvider: Self.provider, requireModel: Self.model, db: reader!)
  }

  /// Every row of the identity in batches of 4,096, as `EmbeddingMatrixStore.load` reads them.
  func loadMatrixRows() -> Int {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    precondition(sqlite3_prepare_v2(reader, matrixRowsSQL, -1, &stmt, nil) == SQLITE_OK)
    var afterRowId: Int64 = 0
    var loaded = 0
    while true {
      sqlite3_reset(stmt)
      sqlite3_bind_int(stmt, 1, Int32(Self.dim))
      sqlite3_bind_text(stmt, 2, Self.provider, -1, SQLITE_TRANSIENT)
      sqlite3_bind_text(stmt, 3, Self.model, -1, SQLITE_TRANSIENT)
      sqlite3_bind_int64(stmt, 4, afterRowId)
      sqlite3_bind_int(stmt, 5, 4096)
      var batch = 0
      while sqlite3_step(stmt) == SQLITE_ROW {
        afterRowId = sqlite3_column_int64(stmt, 0)
        guard let blob = sqlite3_column_blob(stmt, 6) else { continue }
        let vector = Array(UnsafeBufferPointer(start: blob.assumingMemoryBound(to: Float.self), count: Self.dim))
        if vector.count == Self.dim { batch += 1 }
      }
      loaded += batch
      if batch < 4096 { return loaded }
    }
  }

  /// One capture-time upsert of a new snapshot's vector, timed alone in autocommit mode. Untimed
  /// upserts first use up pages that dropped indexes and earlier rounds freed, so every timed write
  /// appends, as in steady use. The added rows are removed again, so every round sees the same data.
  func upsertMedian() -> Double {
    var next = Int64(rows + 1)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    // Verbatim from `DB.upsertEmbedding`.
    let sql = "INSERT INTO ts_embedding(snapshot_id, dim, vec, updated_at_ms, provider, model) VALUES(?, ?, ?, ?, ?, ?)\n                       ON CONFLICT(snapshot_id, provider, model) DO UPDATE SET dim=excluded.dim, vec=excluded.vec, updated_at_ms=excluded.updated_at_ms;"
    precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
    func upsertNewSnapshot() {
      insertSnapshot(id: next)
      sqlite3_reset(stmt)
      bindEmbedding(stmt, snapshotId: next)
      precondition(sqlite3_step(stmt) == SQLITE_DONE)
      next += 1
    }
    while scalar("PRAGMA freelist_count;", on: db) > 0 {
      exec("BEGIN;")
      for _ in 0..<100 { upsertNewSnapshot() }
      exec("COMMIT;")
    }
    let first = next
    exec("BEGIN;")
    for id in first..<(first + Int64(Self.upserts)) { insertSnapshot(id: id) }
    exec("COMMIT;")
    var runs: [Double] = []
    for id in first..<(first + Int64(Self.upserts)) {
      runs.append(time {
        sqlite3_reset(stmt)
        bindEmbedding(stmt, snapshotId: id)
        precondition(sqlite3_step(stmt) == SQLITE_DONE)
      })
    }
    exec("DELETE FROM ts_embedding WHERE snapshot_id > \(rows); DELETE FROM ts_snapshot WHERE id > \(rows);")
    checkpoint()
    return runs.sorted()[runs.count / 2]
  }
}

// MARK: - Data

private extension EmbeddingStatsBenchmarks {
  /// Snapshots and their embeddings, interleaved as capture writes them.
  func seed() {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    precondition(sqlite3_prepare_v2(db, "INSERT INTO ts_embedding(snapshot_id, dim, vec, updated_at_ms, provider, model) VALUES(?, ?, ?, ?, ?, ?);", -1, &stmt, nil) == SQLITE_OK)
    exec("BEGIN;")
    for index in 0..<rows {
      let id = Int64(index + 1)
      insertSnapshot(id: id)
      sqlite3_reset(stmt)
      bindEmbedding(stmt, snapshotId: id)
      precondition(sqlite3_step(stmt) == SQLITE_DONE)
      if (index + 1) % Self.commitEvery == 0 { exec("COMMIT; BEGIN;") }
    }
    exec("COMMIT;")
    checkpoint()
  }

  func insertSnapshot(id: Int64) {
    let startedAt = Self.start + (id - 1) * Self.stepMs
    let segment = (id - 1) / 12
    exec("""
    INSERT INTO ts_snapshot(id, started_at_ms, ended_at_ms, path, app_bundle_id, app_name, text_store_id, format, bytes, width, height, hash64)
    VALUES(\(id), \(startedAt), \(startedAt + Self.stepMs), '/Users/someone/Library/Application Support/TimeScroll/Videos/seg-\(segment).mov',
           'com.app\(id % 12)', 'App \(id % 12)', \(id), 'hevc', 48213, 3024, 1964, \(id &* 2_654_435_761));
    """)
  }

  /// Vector and fields of the embedding written shortly after the capture.
  func bindEmbedding(_ stmt: OpaquePointer?, snapshotId: Int64) {
    let vector = Self.vectorPool[Int(snapshotId) % Self.vectorPool.count]
    sqlite3_bind_int64(stmt, 1, snapshotId)
    sqlite3_bind_int(stmt, 2, Int32(Self.dim))
    vector.withUnsafeBytes { _ = sqlite3_bind_blob(stmt, 3, $0.baseAddress, Int32($0.count), SQLITE_TRANSIENT) }
    sqlite3_bind_int64(stmt, 4, Self.start + (snapshotId - 1) * Self.stepMs + 1_500)
    sqlite3_bind_text(stmt, 5, Self.provider, -1, SQLITE_TRANSIENT)
    sqlite3_bind_text(stmt, 6, Self.model, -1, SQLITE_TRANSIENT)
  }

  /// Unit vectors from a fixed generator, so every run stores the same bytes.
  static func makeVectorPool(count: Int) -> [[Float]] {
    var state: UInt64 = 0x9E37_79B9_7F4A_7C15
    return (0..<count).map { _ in
      var vector = (0..<dim).map { _ -> Float in
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return Float(Int64(bitPattern: state >> 11) % 2_000_001 - 1_000_000) / 1_000_000
      }
      let norm = max(sqrt(vector.reduce(0) { $0 + $1 * $1 }), .leastNormalMagnitude)
      for index in vector.indices { vector[index] /= norm }
      return vector
    }
  }
}

// MARK: - Helpers

private extension EmbeddingStatsBenchmarks {
  /// A second connection configured like `DBReadConnection`, where the app runs these reads.
  func openReader() {
    var handle: OpaquePointer?
    precondition(sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK)
    reader = handle
    BenchmarkEncryption.applyIfRequested(to: handle!)
    precondition(sqlite3_exec(handle, "PRAGMA query_only = 1; PRAGMA temp_store = MEMORY; PRAGMA cache_size = -\(DBReadConnection.cacheSizeKiB);", nil, nil, nil) == SQLITE_OK)
  }

  func exec(_ sql: String) {
    let result = sqlite3_exec(db, sql, nil, nil, nil)
    precondition(result == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
  }

  func checkpoint() { exec("PRAGMA wal_checkpoint(TRUNCATE);") }

  func scalar(_ sql: String, on handle: OpaquePointer? = nil) -> Int64 {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    precondition(sqlite3_prepare_v2(handle ?? reader, sql, -1, &stmt, nil) == SQLITE_OK)
    precondition(sqlite3_step(stmt) == SQLITE_ROW)
    return sqlite3_column_int64(stmt, 0)
  }

  /// Bytes in use by tables and indexes; pages of dropped indexes are free until reused.
  func usedBytes() -> Int64 {
    (scalar("PRAGMA page_count;", on: db) - scalar("PRAGMA freelist_count;", on: db)) * scalar("PRAGMA page_size;", on: db)
  }

  /// EXPLAIN doesn't check the schema cookie, so read the schema first to see the writer's changes.
  func plan(of sql: String) -> String {
    _ = scalar("SELECT COUNT(*) FROM sqlite_master;")
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    precondition(sqlite3_prepare_v2(reader, "EXPLAIN QUERY PLAN " + sql, -1, &stmt, nil) == SQLITE_OK)
    var steps: [String] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      steps.append(sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? "")
    }
    return steps.joined(separator: " | ")
  }

  func time(_ body: () -> Void) -> Double {
    let begin = DispatchTime.now().uptimeNanoseconds
    body()
    return Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6
  }

  func median(_ samples: Int, _ body: (Int) -> Void) -> Double {
    var runs: [Double] = []
    for sample in 0..<samples { runs.append(time { body(sample) }) }
    return runs.sorted()[runs.count / 2]
  }

  func report(_ name: String, _ value: Double, _ unit: String) {
    print(String(format: "BENCH %@ %d %@ %.3f %@", Self.databaseKind, rows, name, value, unit))
    guard let path = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_OUTPUT"] else { return }
    let line = "{\"db\":\"\(Self.databaseKind)\",\"embeddings\":\(rows),\"name\":\"\(name)\",\"value\":\(value),\"unit\":\"\(unit)\"}\n"
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
      try? handle.close()
    } else {
      FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
    }
  }
}
