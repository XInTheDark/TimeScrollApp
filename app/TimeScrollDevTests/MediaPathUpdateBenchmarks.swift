import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

/// Per-file cost of the path-keyed writes behind vault file migration and compaction, on 1M
/// synthetic snapshots: a whole-table `WHERE path = ?` (before) against the lookup scoped to the
/// rows near the capture (after). Opt-in with `TEST_RUNNER_TIMESCROLL_BENCHMARKS=1`; timings are
/// reported, not gated. With `TIMESCROLL_BENCHMARK_OUTPUT` set, results are also written there as JSON.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARKS"] == "1"))
final class MediaPathUpdateBenchmarks {
  private static let rows = 1_000_000
  private static let rowsPerSegment = 12
  private static let stepMs: Int64 = 5_000
  private static let start: Int64 = 1_735_689_600_000
  private static let samples = 25
  private let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("media-paths-\(UUID().uuidString).sqlite")
  private let db: OpaquePointer

  init() throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else { throw NSError(domain: "bench", code: 1) }
    db = handle
    BenchmarkEncryption.applyIfRequested(to: db)
    exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-\(DB.writerCacheSizeKiB);")
    // The columns and indexes of the real tables that these writes touch.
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
    CREATE TABLE ts_audio_asset (id INTEGER PRIMARY KEY AUTOINCREMENT, started_at_ms INTEGER NOT NULL, path TEXT NOT NULL);
    CREATE INDEX idx_audio_started ON ts_audio_asset(started_at_ms DESC);
    """)
  }

  deinit {
    sqlite3_close(db)
    for suffix in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: url.path + suffix) }
  }

  private func exec(_ sql: String) {
    let result = sqlite3_exec(db, sql, nil, nil, nil)
    precondition(result == SQLITE_OK, String(cString: sqlite3_errmsg(db)))
  }

  private func report(_ name: String, _ value: Double, _ unit: String) {
    print(String(format: "BENCH %@ %.3f %@", name, value, unit))
    guard let path = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_OUTPUT"] else { return }
    let line = "{\"name\":\"\(name)\",\"value\":\(value),\"unit\":\"\(unit)\"}\n"
    if let handle = FileHandle(forWritingAtPath: path) {
      handle.seekToEndOfFile()
      handle.write(Data(line.utf8))
      try? handle.close()
    } else {
      FileManager.default.createFile(atPath: path, contents: Data(line.utf8))
    }
  }

  private func median(_ body: (Int) -> Void) -> Double {
    var runs: [Double] = []
    for sample in 0..<Self.samples {
      let begin = DispatchTime.now().uptimeNanoseconds
      body(sample)
      runs.append(Double(DispatchTime.now().uptimeNanoseconds - begin) / 1e6)
    }
    return runs.sorted()[runs.count / 2]
  }

  /// Still images for the first half (one file per row), HEVC segments of 12 rows for the rest.
  private func seed() {
    exec("BEGIN;")
    var stmt: OpaquePointer?
    sqlite3_prepare_v2(db, "INSERT INTO ts_snapshot(id, started_at_ms, path, app_bundle_id, format, bytes) VALUES(?, ?, ?, ?, ?, 1);", -1, &stmt, nil)
    for index in 0..<Self.rows {
      let id = Int64(index + 1)
      let still = index < Self.rows / 2
      sqlite3_reset(stmt)
      sqlite3_bind_int64(stmt, 1, id)
      sqlite3_bind_int64(stmt, 2, time(ofRow: id))
      sqlite3_bind_text(stmt, 3, still ? stillPath(id) : segmentPath(id), -1, SQLITE_TRANSIENT)
      sqlite3_bind_text(stmt, 4, "com.app\(index % 12)", -1, SQLITE_TRANSIENT)
      sqlite3_bind_text(stmt, 5, still ? "heic" : "hevc", -1, SQLITE_TRANSIENT)
      precondition(sqlite3_step(stmt) == SQLITE_DONE)
    }
    sqlite3_finalize(stmt)
    exec("COMMIT;")
    exec("PRAGMA wal_checkpoint(TRUNCATE);")
  }

  private func time(ofRow id: Int64) -> Int64 { Self.start + (id - 1) * Self.stepMs }
  private func stillPath(_ id: Int64) -> String { "/Users/someone/Library/Application Support/TimeScroll/Snapshots/2025-01-01/snap-\(id).heic" }
  private func segmentPath(_ id: Int64) -> String {
    "/Users/someone/Library/Application Support/TimeScroll/Videos/seg-\((id - 1) / Int64(Self.rowsPerSegment)).mov"
  }
  /// A row spread across the table, different for each sample.
  private func row(_ sample: Int, segment: Bool) -> Int64 {
    let half = Int64(Self.rows / 2)
    return (segment ? half : 0) + 1 + Int64(sample) * (half / Int64(Self.samples))
  }

  /// A row in the next file: the next still image, or the first row of the next segment.
  private func next(_ segment: Bool) -> Int64 { segment ? Int64(Self.rowsPerSegment) : 1 }

  private func step(_ sql: String, _ binds: [Any]) {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    precondition(sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK)
    for (index, value) in binds.enumerated() {
      if let text = value as? String { sqlite3_bind_text(stmt, Int32(index + 1), text, -1, SQLITE_TRANSIENT) }
      if let number = value as? Int64 { sqlite3_bind_int64(stmt, Int32(index + 1), number) }
    }
    precondition(sqlite3_step(stmt) == SQLITE_DONE)
  }

  @Test func pathKeyedWrites() throws {
    seed()
    report("seeded_rows", Double(Self.rows), "rows")

    for (kind, segment) in [("still", false), ("segment", true)] {
      // Before: every statement scans the whole table for the path.
      let before = median { sample in
        let id = row(sample, segment: segment)
        let old = segment ? segmentPath(id) : stillPath(id)
        step("UPDATE ts_snapshot SET path=?, bytes=? WHERE path=?;", [old + ".before", Int64(2), old])
        step("UPDATE ts_audio_asset SET path=? WHERE path=?;", [old + ".before", old])
      }
      let after = median { sample in
        let id = row(sample, segment: segment) + next(segment)
        let old = segment ? segmentPath(id) : stillPath(id)
        try? DB.updateSnapshotPath(oldPath: old, newPath: old + ".after", nearMs: time(ofRow: id), bytes: 2, format: nil, db: db)
      }
      report("vault_move_\(kind)_before", before, "ms/file")
      report("vault_move_\(kind)_after", after, "ms/file")
    }

    // Compaction: previously two whole-table updates per file (metadata, then the profile).
    let compactBefore = median { sample in
      let id = row(sample, segment: false) + 2
      let path = stillPath(id)
      step("UPDATE ts_snapshot SET bytes=?, width=?, height=?, format=? WHERE path=?;", [Int64(3), Int64(10), Int64(10), "heic", path])
      step("UPDATE ts_snapshot SET compaction_profile=? WHERE path=?;", ["p", path])
    }
    let compactAfter = median { sample in
      let id = row(sample, segment: false) + 3
      let candidate = DB.CompactionCandidate(path: stillPath(id), firstMs: time(ofRow: id), lastMs: time(ofRow: id))
      DB.recordCompaction(candidate, bytes: 3, width: 10, height: 10, format: "heic", profile: "p", db: db)
    }
    report("compaction_record_before", compactBefore, "ms/file")
    report("compaction_record_after", compactAfter, "ms/file")

    // Correctness on the benchmark data: a scoped move reached all 12 rows of its segment.
    let id = row(0, segment: true) + next(true)
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM ts_snapshot WHERE path = ?;", -1, &stmt, nil)
    sqlite3_bind_text(stmt, 1, segmentPath(id) + ".after", -1, SQLITE_TRANSIENT)
    #expect(sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int64(stmt, 0) == Int64(Self.rowsPerSegment))
  }
}
