import Accelerate
import CoreVideo
import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

/// Before-and-after benchmarks for the hot-path optimizations:
/// - `StoragePaths` shared-state reads (plist+SecCode vs cached stat-validated reads)
/// - `LumaGridSignature` capture dedup (per-pixel division/counts vs precomputed cell spans)
/// - `DB.deleteSnapshot` on 100k rows (full-scan text & media checks vs indexed lookups)
/// - `EmbeddingMatrix` cold quantize/load and ranking (scalar quantize + vDSP_mmul + per-row dot vs
///   vDSP zero-alloc quantize + cblas_sgemv + pre-filter + batched candidates)
///
/// Opt-in with `TEST_RUNNER_TIMESCROLL_BENCHMARKS=1`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARKS"] == "1"))
struct HotPathBenchmarks {
  private static let outputPath = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_OUTPUT"]

  private func report(_ metric: String, _ value: Double, _ unit: String, extra: [String: String] = [:]) {
    let padded = metric.padding(toLength: 46, withPad: " ", startingAt: 0)
    print(String(format: "BENCH %@ %10.3f %@", padded, value, unit))
    guard let path = Self.outputPath, !path.isEmpty else { return }
    var record: [String: Any] = ["suite": "HotPathBenchmarks", "metric": metric, "value": value, "unit": unit]
    for (k, v) in extra { record[k] = v }
    guard let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
          var line = String(data: data, encoding: .utf8) else { return }
    line.append("\n")
    let url = URL(fileURLWithPath: path)
    if FileManager.default.fileExists(atPath: path), let fh = try? FileHandle(forWritingTo: url) {
      defer { try? fh.close() }
      _ = try? fh.seekToEnd()
      try? fh.write(contentsOf: Data(line.utf8))
    } else {
      try? line.write(to: url, atomically: true, encoding: .utf8)
    }
  }

  private func median(_ samples: Int, _ body: () -> Void) -> Double {
    var times: [Double] = []
    times.reserveCapacity(samples)
    for _ in 0..<samples {
      let t0 = CFAbsoluteTimeGetCurrent()
      body()
      times.append((CFAbsoluteTimeGetCurrent() - t0) * 1000)
    }
    times.sort()
    return times[times.count / 2]
  }

  // MARK: - 1. StoragePaths shared-state reads

  @Test func storagePathsSharedStateRead() throws {
    let key = "bench.storagePaths.key"
    StoragePaths.setShared("value", forKey: key)
    defer { StoragePaths.removeSharedObject(forKey: key) }

    let plistURL = StoragePaths.sharedSupportRoot()
      .appendingPathComponent(StoragePaths.sharedSubdirectoryName, isDirectory: true)
      .appendingPathComponent(StoragePaths.sharedStateFilename)
    let iterations = 2_000

    let beforeMs = median(5) {
      var hits = 0
      for _ in 0..<iterations {
        _ = StoragePaths.hasValidTeamIdentifier() && StoragePaths.hasManagedAppGroupEntitlement()
        if let data = try? Data(contentsOf: plistURL),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let dict = plist as? [String: Any],
           dict[key] != nil {
          hits += 1
        }
      }
      #expect(hits == iterations)
    }

    let afterMs = median(5) {
      var hits = 0
      for _ in 0..<iterations {
        if StoragePaths.sharedString(forKey: key) != nil { hits += 1 }
      }
      #expect(hits == iterations)
    }

    report("storage_paths_2000_reads_before", beforeMs, "ms")
    report("storage_paths_2000_reads_after", afterMs, "ms")
  }

  // MARK: - 2. LumaGridSignature (2419x1571 = 0.8x Retina 3024x1964)

  @Test func lumaGridSignatureCaptureFrame() throws {
    let width = 2419
    let height = 1571
    var pixelBuffer: CVPixelBuffer?
    #expect(CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, nil, &pixelBuffer) == kCVReturnSuccess)
    let pb = try #require(pixelBuffer)
    CVPixelBufferLockBaseAddress(pb, [])
    let base = try #require(CVPixelBufferGetBaseAddressOfPlane(pb, 0)).assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
    for y in 0..<height {
      let row = base + y * stride
      for x in 0..<width { row[x] = UInt8((x &+ y &* 3) & 0xFF) }
    }
    CVPixelBufferUnlockBaseAddress(pb, [])

    func baseline(_ pb: CVPixelBuffer) -> [UInt8] {
      CVPixelBufferLockBaseAddress(pb, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
      let w = CVPixelBufferGetWidthOfPlane(pb, 0)
      let h = CVPixelBufferGetHeightOfPlane(pb, 0)
      let s = CVPixelBufferGetBytesPerRowOfPlane(pb, 0)
      let pixels = CVPixelBufferGetBaseAddressOfPlane(pb, 0)!.assumingMemoryBound(to: UInt8.self)
      let columns = LumaGridSignature.columns
      let rows = LumaGridSignature.rows
      var sums = [UInt32](repeating: 0, count: columns * rows)
      var counts = [UInt32](repeating: 0, count: columns * rows)
      var y = 0
      while y < h {
        let cellRow = (y * rows / h) * columns
        let row = pixels + y * s
        var x = 0
        while x < w {
          let cell = cellRow + x * columns / w
          sums[cell] &+= UInt32(row[x])
          counts[cell] &+= 1
          x += 2
        }
        y += 2
      }
      return zip(sums, counts).map { sum, count in count > 0 ? UInt8(sum / count) : 0 }
    }

    let expected = baseline(pb)
    let actual = try #require(LumaGridSignature(pixelBuffer: pb)).cells
    #expect(actual == expected)

    let frames = 50
    let beforeMs = median(5) {
      for _ in 0..<frames { _ = baseline(pb) }
    } / Double(frames)
    let afterMs = median(5) {
      for _ in 0..<frames { _ = LumaGridSignature(pixelBuffer: pb) }
    } / Double(frames)

    report("luma_grid_2419x1571_per_frame_before", beforeMs, "ms")
    report("luma_grid_2419x1571_per_frame_after", afterMs, "ms")
  }

  // MARK: - 3. Single snapshot delete on 100k rows

  @Test func singleSnapshotDeleteOn100kRows() throws {
    let database = try SnapshotRangeTestDatabase()
    let db = database.db
    database.exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-\(DB.writerCacheSizeKiB);")
    DB.createTimeWarpTablesIfNeeded(db: db)

    let rows = 100_000
    let start: Int64 = 1_735_689_600_000
    database.exec("BEGIN;")
    var textStmt: OpaquePointer?
    var snapStmt: OpaquePointer?
    #expect(sqlite3_prepare_v2(db, "INSERT INTO ts_text_store(id, content) VALUES (?, 'sample');", -1, &textStmt, nil) == SQLITE_OK)
    #expect(sqlite3_prepare_v2(db, "INSERT INTO ts_snapshot(id, started_at_ms, path, text_store_id, capture_kind) VALUES (?, ?, ?, ?, 'screen');", -1, &snapStmt, nil) == SQLITE_OK)
    for i in 1...rows {
      let tid = Int64((i - 1) / 2 + 1)
      if i % 2 == 1 {
        sqlite3_reset(textStmt)
        sqlite3_bind_int64(textStmt, 1, tid)
        _ = sqlite3_step(textStmt)
      }
      sqlite3_reset(snapStmt)
      sqlite3_bind_int64(snapStmt, 1, Int64(i))
      sqlite3_bind_int64(snapStmt, 2, start + Int64(i) * 5_000)
      sqlite3_bind_text(snapStmt, 3, "/v/seg-\(i / 12).mov", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      sqlite3_bind_int64(snapStmt, 4, tid)
      _ = sqlite3_step(snapStmt)
    }
    sqlite3_finalize(textStmt)
    sqlite3_finalize(snapStmt)
    database.exec("COMMIT;")

    let nowMs = start + Int64(rows + 1000) * 5_000

    // Measure legacy full-scan delete (NOT IN over all ts_text_store + unindexed path IN) on 5 rows.
    var legacyId = 10_000
    let beforeMs = median(5) {
      let id = legacyId; legacyId += 2
      database.exec("""
      BEGIN IMMEDIATE;
      DELETE FROM ts_embedding WHERE snapshot_id=\(id);
      DELETE FROM ts_snapshot WHERE id=\(id);
      DELETE FROM ts_text_store WHERE id NOT IN (SELECT DISTINCT text_store_id FROM ts_snapshot WHERE text_store_id IS NOT NULL);
      DELETE FROM ts_session_sketch WHERE text_store_id NOT IN (SELECT id FROM ts_text_store);
      COMMIT;
      """)
      var refStmt: OpaquePointer?
      _ = sqlite3_prepare_v2(db, "SELECT 1 FROM ts_snapshot WHERE path IN (?) OR thumb_path IN (?) LIMIT 1;", -1, &refStmt, nil)
      sqlite3_bind_text(refStmt, 1, "/v/seg-missing.mov", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      sqlite3_bind_text(refStmt, 2, "/v/seg-missing.mov", -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
      _ = sqlite3_step(refStmt)
      sqlite3_finalize(refStmt)
    }

    var newId: Int64 = 20_000
    let afterMs = median(5) {
      let id = newId; newId += 2
      _ = try! DB.deleteSnapshot(id: id, nowMs: nowMs, db: db)
    }

    let kind = ProcessInfo.processInfo.environment["TIMESCROLL_BENCHMARK_CIPHER"] == "1" ? "sqlcipher" : "plain"
    report("delete_snapshot_100k_\(kind)_before", beforeMs, "ms")
    report("delete_snapshot_100k_\(kind)_after", afterMs, "ms")
  }

  // MARK: - 4. EmbeddingMatrix quantize/load + ranking (100k x 512)

  @Test func embeddingMatrixLoadAndRank100k() {
    let rows = 100_000
    let dim = 512
    var pool: [[Float]] = []
    pool.reserveCapacity(64)
    var rng: UInt64 = 0x5EED_CAFE
    for _ in 0..<64 {
      var v = [Float](repeating: 0, count: dim)
      var sq: Float = 0
      for j in 0..<dim {
        rng = rng &* 6364136223846793005 &+ 1442695040888963407
        let x = Float(Int32(bitPattern: UInt32(truncatingIfNeeded: rng >> 32)) % 1000) / 1000.0
        v[j] = x
        sq += x * x
      }
      let inv = 1.0 / sqrt(max(sq, 1e-12))
      for j in 0..<dim { v[j] *= inv }
      pool.append(v)
    }
    let query = pool[0]

    // Baseline quantize (scalar Swift map allocating [Int8] per row).
    let quantizeBeforeMs = median(3) {
      var values: [Int8] = []
      var scales: [Float] = []
      for i in 0..<rows {
        let vec = pool[i & 63]
        var maxAbs: Float = 0
        vDSP_maxmgv(vec, 1, &maxAbs, vDSP_Length(dim))
        let scale = maxAbs / 127
        let q = vec.prefix(dim).map { Int8(max(-127, min(127, ($0 / scale).rounded()))) }
        scales.append(scale)
        values.append(contentsOf: q)
      }
      #expect(scales.count == rows)
      #expect(values.count == rows * dim)
    }

    var builtMatrix: EmbeddingMatrix?
    let quantizeAfterMs = median(3) {
      let matrix = EmbeddingMatrix(dim: dim)
      matrix.reserveCapacity(rows)
      for i in 0..<rows {
        pool[i & 63].withUnsafeBufferPointer { buf in
          matrix.upsert(snapshotId: Int64(i + 1),
                        startedAtMs: Int64(i) * 5_000,
                        appBundleId: (i % 20 == 0) ? "com.apple.Safari" : "com.apple.Xcode",
                        captureKind: .screen,
                        audioSourceKind: nil,
                        updatedAtMs: Int64(i) * 5_000,
                        vector: buf)
        }
      }
      #expect(matrix.rowCount == rows)
      builtMatrix = matrix
    }

    let matrix = builtMatrix!

    // Baseline scanAll using vDSP_mmul + fresh 4MB allocation per query.
    let baselineValues = [Int8](repeating: 1, count: rows * dim)
    let baselineScales = [Float](repeating: 0.01, count: rows)
    let scanBeforeMs = median(5) {
      let blockRows = 2048
      var floats = [Float](repeating: 0, count: blockRows * dim)
      var scores = [Float](repeating: 0, count: blockRows)
      var hits = 0
      var start = 0
      while start < rows {
        let nRows = min(blockRows, rows - start)
        baselineValues.withUnsafeBufferPointer { src in
          floats.withUnsafeMutableBufferPointer { dst in
            vDSP_vflt8(src.baseAddress! + start * dim, 1, dst.baseAddress!, 1, vDSP_Length(nRows * dim))
          }
        }
        vDSP_mmul(floats, 1, query, 1, &scores, 1, vDSP_Length(nRows), 1, vDSP_Length(dim))
        for o in 0..<nRows where scores[o] * baselineScales[start + o] >= 0.8 { hits += 1 }
        start += nRows
      }
      _ = hits
    }

    let noFilter = EmbeddingMatrixFilter(startMs: nil, endMs: nil, appBundleIds: nil, captureKinds: nil, audioSourceKinds: nil)
    let scanAfterMs = median(5) {
      _ = matrix.rank(query: query, threshold: 0.8, filter: noFilter)
    }

    // Filtered exact search (5% of rows match appBundleId).
    let appFilter = EmbeddingMatrixFilter(startMs: nil, endMs: nil, appBundleIds: ["com.apple.Safari"], captureKinds: nil, audioSourceKinds: nil)
    let filteredAfterMs = median(5) {
      _ = matrix.rank(query: query, threshold: 0.8, filter: appFilter)
    }

    // ANN 10k-candidate scoring.
    let candidateIds = (1...10_000).map { Int64($0 * 9) }
    let candidatesBeforeMs = median(5) {
      var scratch = [Float](repeating: 0, count: dim)
      var hits = 0
      for row in 0..<10_000 {
        baselineValues.withUnsafeBufferPointer { src in
          scratch.withUnsafeMutableBufferPointer { dst in
            vDSP_vflt8(src.baseAddress! + (row * 9) * dim, 1, dst.baseAddress!, 1, vDSP_Length(dim))
          }
        }
        var dot: Float = 0
        vDSP_dotpr(scratch, 1, query, 1, &dot, vDSP_Length(dim))
        if dot * baselineScales[row * 9] >= 0.8 { hits += 1 }
      }
      _ = hits
    }
    let candidatesAfterMs = median(5) {
      _ = matrix.rank(query: query, threshold: 0.8, filter: noFilter, candidateIds: candidateIds)
    }

    report("embedding_matrix_load_100k_before", quantizeBeforeMs, "ms")
    report("embedding_matrix_load_100k_after", quantizeAfterMs, "ms")
    report("embedding_matrix_rank_exact_100k_before", scanBeforeMs, "ms")
    report("embedding_matrix_rank_exact_100k_after", scanAfterMs, "ms")
    report("embedding_matrix_rank_filtered5pct_100k_after", filteredAfterMs, "ms")
    report("embedding_matrix_rank_10k_candidates_before", candidatesBeforeMs, "ms")
    report("embedding_matrix_rank_10k_candidates_after", candidatesAfterMs, "ms")
  }
}
