import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

/// History filed under `legacy:<display id>` joins its display's real key, so a monitor recorded
/// before and after the upgrade is one display, not two.
struct DisplayKeyAdoptionTests {
  private func makeDatabase() throws -> OpaquePointer {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    #expect(sqlite3_exec(handle, """
      CREATE TABLE ts_snapshot(
        id INTEGER PRIMARY KEY,
        started_at_ms INTEGER NOT NULL,
        path TEXT NOT NULL,
        capture_kind TEXT NOT NULL DEFAULT 'screen',
        display_key TEXT
      );
      CREATE INDEX idx_ts_snapshot_display_key_started_at_ms ON ts_snapshot(display_key, started_at_ms DESC);
    """, nil, nil, nil) == SQLITE_OK)
    DB.createMetaTableIfNeeded(db: handle)
    DB.createDisplayTableIfNeeded(db: handle)
    return handle
  }

  private func insert(_ db: OpaquePointer, id: Int, path: String, key: String?, kind: String = "screen") {
    let keySQL = key.map { "'\($0)'" } ?? "NULL"
    let sql = "INSERT INTO ts_snapshot VALUES(\(id), \(id * 1000), '\(path)', '\(kind)', \(keySQL));"
    #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
  }

  private func counts(_ db: OpaquePointer) -> [String: Int] {
    var stmt: OpaquePointer?
    defer { sqlite3_finalize(stmt) }
    var result: [String: Int] = [:]
    guard sqlite3_prepare_v2(db, "SELECT COALESCE(display_key, 'none'), COUNT(*) FROM ts_snapshot GROUP BY display_key;",
                             -1, &stmt, nil) == SQLITE_OK else { return result }
    while sqlite3_step(stmt) == SQLITE_ROW {
      result[String(cString: sqlite3_column_text(stmt, 0))] = Int(sqlite3_column_int64(stmt, 1))
    }
    return result
  }

  @Test func historyMovesInBoundedBatchesAndTheStandInDisplayGoesLast() throws {
    let db = try makeDatabase()
    defer { sqlite3_close(db) }
    for id in 1...7 { insert(db, id: id, path: "/v/seg-\(id)-d1-aaaa.mov", key: "legacy:1") }
    insert(db, id: 8, path: "/v/seg-8-d2-bbbb.mov", key: "legacy:2")
    insert(db, id: 9, path: "/s/snap-9.heic", key: nil)
    insert(db, id: 10, path: "/v/seg-10-d1-cccc.mov", key: "UUID-A")
    DB.backfillLegacyDisplayKeysIfNeeded(db: db)
    try DB.upsertDisplay(DisplayInfo(key: "legacy:1", displayID: 1, name: "Display 1", bounds: .zero, isMain: false, updatedAtMs: 0), db: db)
    try DB.upsertDisplay(DisplayInfo(key: "legacy:2", displayID: 2, name: "Display 2", bounds: .zero, isMain: false, updatedAtMs: 0), db: db)

    // Full batches leave the stand-in display in place: there may be more rows to move.
    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:1", to: "UUID-A", limit: 3, db: db) == 3)
    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:1", to: "UUID-A", limit: 3, db: db) == 3)
    #expect(DB.allDisplays(db: db).map(\.key).contains("legacy:1"))
    #expect(counts(db) == ["legacy:1": 1, "legacy:2": 1, "none": 1, "UUID-A": 7])

    // The short batch is the last one, and takes the stand-in display with it.
    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:1", to: "UUID-A", limit: 3, db: db) == 1)
    #expect(counts(db) == ["legacy:2": 1, "none": 1, "UUID-A": 8])
    #expect(DB.allDisplays(db: db).map(\.key) == ["legacy:2"])

    // Nothing left: running again changes nothing, and another display's history is not touched.
    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:1", to: "UUID-A", limit: 3, db: db) == 0)
    #expect(counts(db) == ["legacy:2": 1, "none": 1, "UUID-A": 8])
  }

  @Test func aBatchThatExactlyEmptiesTheHistoryNeedsOneMoreToFinish() throws {
    let db = try makeDatabase()
    defer { sqlite3_close(db) }
    for id in 1...4 { insert(db, id: id, path: "/v/seg-\(id)-d5-aaaa.mov", key: "legacy:5") }
    try DB.upsertDisplay(DisplayInfo(key: "legacy:5", displayID: 5, name: "Display 1", bounds: .zero, isMain: false, updatedAtMs: 0), db: db)

    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:5", to: "UUID-B", limit: 4, db: db) == 4)
    #expect(DB.allDisplays(db: db).map(\.key) == ["legacy:5"])
    #expect(try DB.adoptLegacyDisplayKeyBatch(from: "legacy:5", to: "UUID-B", limit: 4, db: db) == 0)
    #expect(DB.allDisplays(db: db).isEmpty)
    #expect(counts(db) == ["UUID-B": 4])
  }

  @Test func theSecondBackfillPassKeysRowsAnOlderVersionRecordedSince() throws {
    let db = try makeDatabase()
    defer { sqlite3_close(db) }
    insert(db, id: 1, path: "/v/seg-1-d1-aaaa.mov", key: "legacy:1")
    insert(db, id: 2, path: "/v/seg-2-d1-bbbb.mov", key: "UUID-A")
    // Recorded after the first pass by a version that writes no display key.
    insert(db, id: 3, path: "/v/seg-3-d1-cccc.mov", key: nil)
    insert(db, id: 4, path: "/v/seg-4-d7-dddd.tse", key: nil)
    insert(db, id: 5, path: "/s/snap-5.heic", key: nil)
    insert(db, id: 6, path: "/a/audio-d1-6.m4a", key: nil, kind: "audio")
    try DB.setMetaInt("display_backfill_v1", 1, db: db)

    DB.backfillLegacyDisplayKeysIfNeeded(db: db)
    #expect(counts(db) == ["legacy:1": 2, "legacy:7": 1, "UUID-A": 1, "none": 2])
    #expect(DB.metaInt("display_backfill_v2", db: db) == Int64(1))

    // Once only: a row added later is left for the capture that wrote it.
    insert(db, id: 7, path: "/v/seg-7-d9-eeee.mov", key: nil)
    DB.backfillLegacyDisplayKeysIfNeeded(db: db)
    #expect(counts(db)["legacy:9"] == nil)
  }

  @Test func aFreshDatabaseRunsTheBackfillOnce() throws {
    let db = try makeDatabase()
    defer { sqlite3_close(db) }
    insert(db, id: 1, path: "/v/seg-1-d1-aaaa.mov", key: nil)
    DB.backfillLegacyDisplayKeysIfNeeded(db: db)
    #expect(counts(db) == ["legacy:1": 1])
    #expect(DB.metaInt("display_backfill_v1", db: db) == Int64(1))
    #expect(DB.metaInt("display_backfill_v2", db: db) == Int64(1))
  }

  /// The log of connected displays is trimmed with the history it describes.
  @Test func retentionDropsTopologyThatEndedBeforeTheCutoff() throws {
    let db = try makeDatabase()
    defer { sqlite3_close(db) }
    DB.createDisplayTopologyTableIfNeeded(db: db)
    try DB.insertClosedDisplayTopology(startedAtMs: 1_000, endedAtMs: 2_000, displayKeys: ["A"], db: db)
    try DB.insertClosedDisplayTopology(startedAtMs: 3_000, endedAtMs: 9_000, displayKeys: ["A", "B"], db: db)
    _ = try DB.beginDisplayTopology(startedAtMs: 10_000, displayKeys: ["A"], db: db)

    DB.pruneDisplayTopology(endedBefore: 5_000, db: db)
    let left = DB.displayTopologyIntervals(fromMs: 0, toMs: 100_000, db: db)
    // One that straddles the cutoff still describes kept history; the open one has not ended.
    #expect(left.map(\.startedAtMs) == [3_000, 10_000])

    DB.pruneDisplayTopology(endedBefore: 1_000_000, db: db)
    #expect(DB.displayTopologyIntervals(fromMs: 0, toMs: 100_000, db: db).map(\.startedAtMs) == [10_000])
  }

  @Test func legacyKeysAreBuiltFromTheDisplayIdAsTheBackfillReadsThem() {
    #expect(DisplayInfo.legacyKey(displayID: 69_733_382)
      == DisplayInfo.legacyDisplayKey(fromHEVCPath: "/v/seg-2026-11-15-10-04-00-d69733382-a1b2c3d4.mov"))
    #expect(DisplayInfo.legacyKey(displayID: 1) == "legacy:1")
  }

  @MainActor
  @Test func theDisplayFilterFollowsItsDisplayToTheNewKey() {
    let model = TimelineModel()
    model.selectedDisplayKeys = ["legacy:1", "UUID-B"]
    model.reloadForChangedDisplayKeys(["legacy:1": "UUID-A"])
    #expect(model.selectedDisplayKeys == ["UUID-A", "UUID-B"])
    // Nothing was loaded, so nothing is read: the first load will see the new keys.
    #expect(!model.isLoading)
  }
}
