import SQLCipher
import XCTest
@testable import TimeScroll

/// Writes keyed by a media file's path (vault file migration, compaction) reach every row that
/// uses the file, through the time index, and nothing else.
final class MediaPathUpdateTests: XCTestCase {
  private let t: Int64 = 1_800_000_000_000
  private var root: URL!
  private var storageRoot: StorageRootSnapshot!

  override func setUp() async throws {
    root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
      .appendingPathComponent("ts_media_paths_\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    storageRoot = StorageRootSnapshot()
    DB.shared.close()
    let root = root!
    await MainActor.run { StoragePaths.setStorageFolder(root) }
    try DB.shared.openIfNeeded()
  }

  override func tearDown() async throws {
    storageRoot.restore()
    try? FileManager.default.removeItem(at: root)
  }

  @discardableResult
  private func insert(at time: Int64, path: String, format: String? = nil,
                      kind: CaptureKind = .screen, audioAssetId: Int64? = nil) throws -> Int64 {
    try DB.shared.insertSnapshot(startedAtMs: time, path: path, text: "", appBundleId: nil, appName: nil,
                                 bytes: 1, format: format, captureKind: kind,
                                 sourceKind: kind == .audio ? .microphone : nil, audioAssetId: audioAssetId)
  }

  private func path(of id: Int64) throws -> String? {
    try DB.shared.snapshotMetaById(id)?.path
  }

  private func integer(_ sql: String) -> Int64? {
    DB.shared.onQueueSync {
      guard let db = DB.shared.db else { return nil }
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW else { return nil }
      return sqlite3_column_int64(stmt, 0)
    }
  }

  private func text(_ sql: String) -> String? {
    DB.shared.onQueueSync {
      guard let db = DB.shared.db else { return nil }
      var stmt: OpaquePointer?
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, sqlite3_step(stmt) == SQLITE_ROW else { return nil }
      return sqlite3_column_text(stmt, 0).map { String(cString: $0) }
    }
  }

  // MARK: - Path moves (vault file migration)

  func test_pathMoveReachesEveryRowOfTheSegment() throws {
    // A minute's segment shared by six captures; the migration knows the time of the last one.
    let rows = try (0..<6).map { try insert(at: t + Int64($0) * 10_000, path: "/v/seg-a.mov", format: "hevc") }
    let neighbour = try insert(at: t + 15_000, path: "/v/seg-b.mov", format: "hevc")

    try DB.shared.updateSnapshotPath(oldPath: "/v/seg-a.mov", newPath: "/v/seg-a.tse", nearMs: t + 50_000, bytes: 42, format: nil)

    for row in rows { XCTAssertEqual(try path(of: row), "/v/seg-a.tse") }
    XCTAssertEqual(integer("SELECT COUNT(*) FROM ts_snapshot WHERE bytes = 42;"), 6, "size is stored on every moved row")
    XCTAssertEqual(try path(of: neighbour), "/v/seg-b.mov", "rows using another file stay")
  }

  func test_pathMoveReachesRowsAcrossTheWholeShareWindow() throws {
    let edge = DB.mediaShareWindowMs
    let early = try insert(at: t - edge, path: "/v/x.mov")
    let late = try insert(at: t + edge, path: "/v/x.mov")

    try DB.shared.updateSnapshotPath(oldPath: "/v/x.mov", newPath: "/v/x.tse", nearMs: t, bytes: nil, format: nil)

    XCTAssertEqual(try path(of: early), "/v/x.tse")
    XCTAssertEqual(try path(of: late), "/v/x.tse")
  }

  func test_pathMoveUpdatesTheAudioAssetStoredThere() throws {
    let asset = try DB.shared.insertAudioAsset(startedAtMs: t, endedAtMs: t + 15_000, path: "/a/m.m4a", sourceKind: .microphone,
                                               bytes: 1, durationMs: 15_000, mime: "audio/mp4", sampleRate: nil, channels: nil,
                                               transcriptSegments: [])
    let row = try insert(at: t, path: "/a/m.m4a", kind: .audio, audioAssetId: asset)
    let otherAsset = try DB.shared.insertAudioAsset(startedAtMs: t + 15_000, endedAtMs: t + 30_000, path: "/a/n.m4a",
                                                    sourceKind: .microphone, bytes: 1, durationMs: 15_000, mime: "audio/mp4",
                                                    sampleRate: nil, channels: nil, transcriptSegments: [])

    try DB.shared.updateSnapshotPath(oldPath: "/a/m.m4a", newPath: "/a/m.tse", nearMs: t, bytes: nil, format: nil)

    XCTAssertEqual(try path(of: row), "/a/m.tse")
    XCTAssertEqual(try DB.shared.audioAsset(id: asset)?.path, "/a/m.tse")
    XCTAssertEqual(try DB.shared.audioAsset(id: otherAsset)?.path, "/a/n.m4a")
  }

  func test_pathMoveThrowsAndChangesNothingWhenNoRowNearbyUsesTheFile() throws {
    let row = try insert(at: t, path: "/s/a.heic")

    XCTAssertThrowsError(try DB.shared.updateSnapshotPath(oldPath: "/s/a.heic", newPath: "/s/a.tse",
                                                          nearMs: t + 2 * DB.mediaShareWindowMs, bytes: nil, format: nil))
    XCTAssertThrowsError(try DB.shared.updateSnapshotPath(oldPath: "/s/missing.heic", newPath: "/s/a.tse",
                                                          nearMs: t, bytes: nil, format: nil))
    XCTAssertEqual(try path(of: row), "/s/a.heic")
  }

  // MARK: - Compaction

  func test_compactionCandidatesAreOldPlaintextStillImagesOnePerFile() throws {
    let cutoff = t + 60_000
    try insert(at: t, path: "/s/b.png", format: "png")
    try insert(at: t + 1, path: "/s/a.heic", format: "heic")
    try insert(at: t + 2, path: "/s/a.heic", format: "heic")
    try insert(at: t + 3, path: "/s/c.tse", format: "heic")
    try insert(at: t + 4, path: "/v/seg.mov", format: "hevc")
    try insert(at: t + 5, path: "/a/m.m4a", format: "jpg", kind: .audio)
    try insert(at: cutoff, path: "/s/new.jpg", format: "jpg")

    let candidates = try DB.shared.compactionCandidates(cutoffMs: cutoff, profile: "p1")

    XCTAssertEqual(candidates, [
      DB.CompactionCandidate(path: "/s/a.heic", firstMs: t + 1, lastMs: t + 2),
      DB.CompactionCandidate(path: "/s/b.png", firstMs: t, lastMs: t),
    ])
  }

  func test_recordedCompactionUpdatesEveryRowOfTheFileAndIsNotRepeated() throws {
    let cutoff = t + 60_000
    let first = try insert(at: t, path: "/s/a.heic", format: "heic")
    let second = try insert(at: t + 1, path: "/s/a.heic", format: "heic")
    let other = try insert(at: t + 2, path: "/s/b.heic", format: "heic")
    let candidate = try XCTUnwrap(try DB.shared.compactionCandidates(cutoffMs: cutoff, profile: "p1").first)

    DB.shared.recordCompaction(candidate, bytes: 7, width: 10, height: 20, format: "jpg", profile: "p1")

    for row in [first, second] {
      XCTAssertEqual(integer("SELECT bytes FROM ts_snapshot WHERE id = \(row);"), 7)
      XCTAssertEqual(integer("SELECT width FROM ts_snapshot WHERE id = \(row);"), 10)
      XCTAssertEqual(integer("SELECT height FROM ts_snapshot WHERE id = \(row);"), 20)
      XCTAssertEqual(text("SELECT format FROM ts_snapshot WHERE id = \(row);"), "jpg")
    }
    XCTAssertEqual(integer("SELECT bytes FROM ts_snapshot WHERE id = \(other);"), 1)
    XCTAssertEqual(try DB.shared.compactionCandidates(cutoffMs: cutoff, profile: "p1").map(\.path), ["/s/b.heic"])
    XCTAssertEqual(try DB.shared.compactionCandidates(cutoffMs: cutoff, profile: "p2").count, 2,
                   "a changed profile compacts the file again")
  }
}
