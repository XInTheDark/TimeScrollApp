import CoreGraphics
import CoreVideo
import Foundation
import SQLCipher
import Testing
@testable import TimeScroll

@Suite(.serialized)
struct MultiDisplayTests {
  // MARK: - DisplayInfo parsing, ordering, and labeling

  @Test func legacyDisplayKeyParsesHEVCSegmentPathsOnly() {
    #expect(DisplayInfo.legacyDisplayKey(fromHEVCPath: "/Users/test/Videos/seg-2026-11-15-10-04-00-d69733382-a1b2c3d4.mov") == "legacy:69733382")
    #expect(DisplayInfo.legacyDisplayKey(fromHEVCPath: "/Users/test/Videos/seg-2026-11-15-10-04-00-d1.tse") == "legacy:1")
    #expect(DisplayInfo.legacyDisplayKey(fromHEVCPath: "/Users/test/Videos/seg-2026-11-15-10-04-00-a1b2c3d4.mov") == nil)
    #expect(DisplayInfo.legacyDisplayKey(fromHEVCPath: "/Users/test/d99/snap-2026-11-15-d1.heic") == nil)
    #expect(DisplayInfo.legacyDisplayKey(fromHEVCPath: "/Users/test/Videos/seg-2026-11-15-10-04-00-ddefault-a1b2c3d4.mov") == nil)
  }

  @Test func displaysOrderPhysicallyAndDisambiguateDuplicateNames() {
    let right = DisplayInfo(key: "r", displayID: 2, name: "DELL U2723QE",
                            bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 100)
    let left = DisplayInfo(key: "l", displayID: 1, name: "DELL U2723QE",
                           bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 100)
    let legacy = DisplayInfo(key: "legacy:9", displayID: 9, name: "Display 1",
                             bounds: .zero, isMain: false, updatedAtMs: 0)

    let ordered = DisplayInfo.orderedPhysically([legacy, right, left])
    #expect(ordered.map(\.key) == ["l", "r", "legacy:9"])

    let labels = DisplayInfo.labels(for: ordered)
    #expect(labels["l"] == "DELL U2723QE (1)")
    #expect(labels["r"] == "DELL U2723QE (2)")
    #expect(labels["legacy:9"] == "Display 1")
  }

  // MARK: - SQLite display catalog, HEVC backfill, and timelapse filtering

  @Test func backfillLegacyDisplayKeysPopulatesHEVCRowsOnceAndCreatesDisplays() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    defer { sqlite3_close(handle) }

    #expect(sqlite3_exec(handle, """
      CREATE TABLE ts_snapshot(
        id INTEGER PRIMARY KEY,
        started_at_ms INTEGER NOT NULL,
        path TEXT NOT NULL,
        format TEXT,
        capture_kind TEXT NOT NULL DEFAULT 'screen',
        width INTEGER,
        height INTEGER,
        thumb_path TEXT,
        display_key TEXT
      );
      INSERT INTO ts_snapshot VALUES
        (1, 1000, '/v/seg-2026-12-01-10-00-00-d1-aaaa1111.mov', 'hevc', 'screen', 1920, 1080, '/t/1.heic', NULL),
        (2, 1050, '/v/seg-2026-12-01-10-00-00-d2-bbbb2222.tse', 'hevc', 'screen', 2560, 1440, '/t/2.heic', NULL),
        (3, 2000, '/s/snap-2000.heic', 'heic', 'screen', 1920, 1080, NULL, NULL),
        (4, 3000, '/a/audio.m4a', 'm4a', 'audio', NULL, NULL, NULL, NULL);
    """, nil, nil, nil) == SQLITE_OK)

    DB.createMetaTableIfNeeded(db: handle)
    DB.createDisplayTableIfNeeded(db: handle)
    DB.backfillLegacyDisplayKeysIfNeeded(db: handle)

    let displays = DB.allDisplays(db: handle)
    #expect(displays.map(\.key) == ["legacy:1", "legacy:2"])
    #expect(DB.metaInt("display_backfill_v1", db: handle) == Int64(1))

    let inRange = DB.displaysInRange(fromMs: 0, toMs: 5000, db: handle)
    #expect(inRange.count == 2)
    #expect(inRange[0].display.key == "legacy:1")
    #expect(inRange[0].count == 1)
    #expect(inRange[1].display.key == "legacy:2")
    #expect(inRange[1].count == 1)

    // Filtered timelapse queries return only the chosen display.
    let d1Summary = try DB.timelapseSummary(fromMs: 0, toMs: 5000, displayKey: "legacy:1", db: handle)
    #expect(d1Summary.count == 1)
    #expect(d1Summary.width == 1920 && d1Summary.height == 1080)

    let d2Frames = try DB.timelapseFrames(fromMs: 0, toMs: 5000, throughID: 10, after: nil, displayKey: "legacy:2", limit: 10, db: handle)
    #expect(d2Frames.map(\.id) == [2])
    #expect(d2Frames.first?.displayKey == "legacy:2")

    // Running backfill again does not alter rows added afterwards.
    #expect(sqlite3_exec(handle, "INSERT INTO ts_snapshot VALUES(5, 4000, '/v/seg-2026-12-01-10-01-00-d9-cccc3333.mov', 'hevc', 'screen', 1920, 1080, NULL, NULL);", nil, nil, nil) == SQLITE_OK)
    DB.backfillLegacyDisplayKeysIfNeeded(db: handle)
    #expect(DB.allDisplays(db: handle).map(\.key) == ["legacy:1", "legacy:2"])
  }

  @Test func upsertDisplayPreservesBoundsAndUpdatesMetadata() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    defer { sqlite3_close(handle) }

    DB.createDisplayTableIfNeeded(db: handle)
    let first = DisplayInfo(key: "uuid-1", displayID: 10, name: "Studio Display",
                            bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 100)
    try DB.upsertDisplay(first, db: handle)

    let second = DisplayInfo(key: "uuid-1", displayID: 11, name: "Studio Display",
                             bounds: .zero, isMain: true, updatedAtMs: 200)
    try DB.upsertDisplay(second, db: handle)

    let stored = DB.allDisplays(db: handle)
    #expect(stored.count == 1)
    #expect(stored[0].displayID == 11)
    #expect(stored[0].isMain == true)
    #expect(stored[0].bounds == CGRect(x: 1512, y: 0, width: 2560, height: 1440))
    #expect(stored[0].updatedAtMs == 200)
  }

  /// A capture queued while the vault was locked is brought in later, carrying the display as
  /// it was then.
  @Test func anOlderRecordOfADisplayFillsInButDoesNotReplaceNewerDetails() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    defer { sqlite3_close(handle) }
    DB.createDisplayTableIfNeeded(db: handle)

    let now = DisplayInfo(key: "uuid-1", displayID: 11, name: "Office", bounds: CGRect(x: 0, y: 0, width: 3008, height: 1692),
                          isMain: true, updatedAtMs: 200)
    try DB.upsertDisplay(now, db: handle)
    let queuedEarlier = DisplayInfo(key: "uuid-1", displayID: 10, name: "Studio Display",
                                    bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 100)
    try DB.upsertDisplay(queuedEarlier, db: handle)
    #expect(DB.allDisplays(db: handle) == [now])

    // What the newer record lacked is still filled in.
    let bare = DisplayInfo(key: "uuid-2", displayID: nil, name: "", bounds: .zero, isMain: false, updatedAtMs: 200)
    try DB.upsertDisplay(bare, db: handle)
    let earlier = DisplayInfo(key: "uuid-2", displayID: 7, name: "Projector", bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080),
                              isMain: true, updatedAtMs: 100)
    try DB.upsertDisplay(earlier, db: handle)
    let stored = try #require(DB.allDisplays(db: handle).first { $0.key == "uuid-2" })
    #expect(stored.displayID == 7 && stored.name == "Projector" && stored.bounds.width == 1920)
    #expect(stored.isMain == false && stored.updatedAtMs == 200)
  }

  // MARK: - DisplayAppResolver

  @Test func displayAppResolverPicksTopmostNonBlacklistedWindowOnSecondaryDisplay() {
    let d1Bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let d2Bounds = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
    let windows: [DisplayAppResolver.WindowSample] = [
      // TimeScroll itself on D2 should be ignored
      .init(pid: 1, frame: CGRect(x: 1600, y: 100, width: 900, height: 600), bundleId: "com.muzhen.TimeScroll", appName: "TimeScroll"),
      // Blacklisted password manager on D2 should be ignored
      .init(pid: 2, frame: CGRect(x: 1600, y: 100, width: 800, height: 500), bundleId: "com.1password.mac", appName: "1Password"),
      // Tiny 20x20 badge on D2 should be ignored
      .init(pid: 3, frame: CGRect(x: 1600, y: 100, width: 20, height: 20), bundleId: "com.tiny.badge", appName: "Badge"),
      // Xcode on D1 (frontmost globally)
      .init(pid: 10, frame: CGRect(x: 20, y: 40, width: 1400, height: 900), bundleId: "com.apple.dt.Xcode", appName: "Xcode"),
      // Slack on D2
      .init(pid: 20, frame: CGRect(x: 1560, y: 60, width: 1200, height: 900), bundleId: "com.tinyspeck.slackmacgap", appName: "Slack")
    ]

    let resolver = DisplayAppResolver(ownBundleId: "com.muzhen.TimeScroll", windowProvider: { windows })
    let d1App = resolver.resolveApp(for: d1Bounds,
                                    frontmost: ("com.apple.dt.Xcode", "Xcode"),
                                    frontmostPID: 10,
                                    blacklistedBundleIds: ["com.1password.mac"])
    #expect(d1App.bundleId == "com.apple.dt.Xcode")
    #expect(d1App.name == "Xcode")

    let d2App = resolver.resolveApp(for: d2Bounds,
                                    frontmost: ("com.apple.dt.Xcode", "Xcode"),
                                    frontmostPID: 10,
                                    blacklistedBundleIds: ["com.1password.mac"])
    #expect(d2App.bundleId == "com.tinyspeck.slackmacgap")
    #expect(d2App.name == "Slack")
  }

  // MARK: - DisplayTimelineIndex (synchronised moment resolution, stepping, scrubbing)

  private func makeMeta(id: Int64, ms: Int64, displayKey: String?, app: String = "App", kind: CaptureKind = .screen) -> SnapshotMeta {
    SnapshotMeta(id: id,
                 startedAtMs: ms,
                 endedAtMs: nil,
                 path: "/tmp/s-\(id).heic",
                 appBundleId: "com.test.\(app.lowercased())",
                 appName: app,
                 thumbPath: nil,
                 captureKind: kind,
                 audioSourceKind: nil,
                 audioAssetId: nil,
                 audioDurationMs: nil,
                 displayKey: displayKey)
  }

  @Test func momentResolverKeepsIdleSecondaryMonitorVisibleAndSeparatesCaptureRuns() {
    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Studio", bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 0)

    // Run 1 (yesterday, dual monitor): t=1000..120_000 (D2 wrote at 1000 and stayed static while D1 updated at 60_000 and 120_000)
    // Run 2 (today, laptop-only, 1 hour later): t=3_720_000 (only D1)
    let metasDesc: [SnapshotMeta] = [
      makeMeta(id: 5, ms: 3_720_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 4, ms: 120_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 3, ms: 60_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 2, ms: 1_200, displayKey: "d2", app: "Docs"),
      makeMeta(id: 1, ms: 1_000, displayKey: "d1", app: "Xcode")
    ]
    let index = DisplayTimelineIndex(metas: metasDesc, knownDisplays: [d2, d1])

    // At t=120_000 (index 1, id=4): D1 is id=4 and D2 is still live with id=2 from 2 minutes earlier!
    let atRun1End = index.activeFrames(at: 120_000, selectedIndex: 1, metas: metasDesc)
    #expect(atRun1End.count == 2)
    #expect(atRun1End[0].display.key == "d1")
    #expect(atRun1End[0].meta.id == Int64(4))
    #expect(atRun1End[0].shortcutNumber == 1)
    #expect(atRun1End[1].display.key == "d2")
    #expect(atRun1End[1].meta.id == Int64(2))
    #expect(atRun1End[1].shortcutNumber == 2)

    // Startup jitter: at t=1_000 (D1's first frame), D2 arrived 200ms later at t=1_200 -> still paired!
    let atRun1Start = index.activeFrames(at: 1_000, selectedIndex: 4, metas: metasDesc)
    #expect(atRun1Start.map(\.meta.id) == [1, 2])

    // Run 2 (t=3_720_000, after 1-hour break): only D1 is active, yesterday's D2 does NOT leak!
    let atRun2 = index.activeFrames(at: 3_720_000, selectedIndex: 0, metas: metasDesc)
    #expect(atRun2.count == 1)
    #expect(atRun2[0].display.key == "d1")
    #expect(atRun2[0].meta.id == Int64(5))
  }

  @Test func singleDisplaySteppingLocksToMonitorAndAllModeMergesSimultaneousTicks() {
    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Left", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Right", bounds: CGRect(x: 1440, y: 0, width: 1920, height: 1080), isMain: false, updatedAtMs: 0)

    // Interleaved dual-monitor stream (DESC):
    // idx 0: id 6, t=10_100, d2
    // idx 1: id 5, t=10_000, d1  (simultaneous tick with id 6!)
    // idx 2: id 4, t=5_200,  d2
    // idx 3: id 3, t=5_000,  d1  (simultaneous tick with id 4!)
    // idx 4: id 2, t=1_050,  d2
    // idx 5: id 1, t=1_000,  d1
    let metasDesc: [SnapshotMeta] = [
      makeMeta(id: 6, ms: 10_100, displayKey: "d2"),
      makeMeta(id: 5, ms: 10_000, displayKey: "d1"),
      makeMeta(id: 4, ms: 5_200, displayKey: "d2"),
      makeMeta(id: 3, ms: 5_000, displayKey: "d1"),
      makeMeta(id: 2, ms: 1_050, displayKey: "d2"),
      makeMeta(id: 1, ms: 1_000, displayKey: "d1")
    ]
    let index = DisplayTimelineIndex(metas: metasDesc, knownDisplays: [d1, d2])

    // Single-display focus on d1: stepping older walks 5 -> 3 -> 1 -> nil (zero ping-ponging to d2!)
    let s1 = index.stepIndex(from: 1, older: true, mode: .single("d1"), metas: metasDesc)
    #expect(s1 == 3)
    let s2 = index.stepIndex(from: 3, older: true, mode: .single("d1"), metas: metasDesc)
    #expect(s2 == 5)
    let s3 = index.stepIndex(from: 5, older: true, mode: .single("d1"), metas: metasDesc)
    #expect(s3 == nil)

    // Flipping from d1 at t=5_000 to d2 lands on d2's frame at or before 5_000 (id 2 at t=1_050)
    // and flipping from d1 at t=10_000 to d2 lands on d2's latest frame at or before 10_000 (id 4 at t=5_200).
    #expect(index.indexForDisplay("d2", at: 5_000, metas: metasDesc) == 4)
    #expect(index.indexForDisplay("d2", at: 10_000, metas: metasDesc) == 2)

    // Scrubbing while locked to d1 at t=5_180 (closer to d2's 5_200!) still snaps to d1's 5_000!
    #expect(index.nearestIndexForDisplay("d1", to: 5_180, metas: metasDesc) == 3)

    // In `All` mode, stepping older from idx 0 (t=10_100, d2) skips idx 1 (t=10_000, d1 within 450ms) and lands on idx 2 (t=5_200)!
    #expect(index.stepIndex(from: 0, older: true, mode: .all, metas: metasDesc) == 2)
  }

  // MARK: - DisplayLayoutPlanner

  @Test func spatialLayoutPreservesDeskOrderAndAvoidsOverlap() {
    let portrait = DisplayInfo(key: "p", displayID: 1, name: "Portrait", bounds: CGRect(x: -1080, y: -200, width: 1080, height: 1920), isMain: false, updatedAtMs: 0)
    let main = DisplayInfo(key: "m", displayID: 2, name: "Main", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 0)
    let ultra = DisplayInfo(key: "u", displayID: 3, name: "Ultrawide", bounds: CGRect(x: 1512, y: 0, width: 3440, height: 1440), isMain: false, updatedAtMs: 0)

    let ordered = DisplayInfo.orderedPhysically([ultra, main, portrait])
    let container = CGSize(width: 1200, height: 700)
    let tiles = DisplayLayoutPlanner.layout(displays: ordered, in: container)

    #expect(tiles.map(\.id) == ["p", "m", "u"])
    let boundsRect = CGRect(origin: .zero, size: container)
    for tile in tiles {
      #expect(boundsRect.contains(tile.rect))
      #expect(tile.rect.width > 50 && tile.rect.height > 50)
    }
    // Physical left-to-right order preserved
    #expect(tiles[0].rect.maxX <= tiles[1].rect.minX)
    #expect(tiles[1].rect.maxX <= tiles[2].rect.minX)
    // Portrait tile stays taller than wide; ultrawide stays wider than tall
    #expect(tiles[0].rect.height > tiles[0].rect.width)
    #expect(tiles[2].rect.width > tiles[2].rect.height * 2.0)
  }

  @Test func fallbackLayoutHandlesLegacyDisplaysWithoutBounds() {
    let a = DisplayInfo(key: "legacy:1", displayID: 1, name: "Display 1", bounds: .zero, isMain: false, updatedAtMs: 0)
    let b = DisplayInfo(key: "legacy:2", displayID: 2, name: "Display 2", bounds: .zero, isMain: false, updatedAtMs: 0)
    let tiles = DisplayLayoutPlanner.layout(displays: [a, b], in: CGSize(width: 1000, height: 600))
    #expect(tiles.count == 2)
    #expect(tiles[0].rect.maxX < tiles[1].rect.minX)
    #expect(abs(tiles[0].rect.height - tiles[1].rect.height) < 1)
  }

  // MARK: - TimelapseCompositeRenderer

  @Test func compositeRendererDrawsBothMonitorsSideBySide() throws {
    func solidImage(r: CGFloat, g: CGFloat, b: CGFloat) throws -> CGImage {
      let ctx = try #require(CGContext(data: nil, width: 320, height: 180, bitsPerComponent: 8, bytesPerRow: 0,
                                       space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      ctx.setFillColor(CGColor(red: r, green: g, blue: b, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
      return try #require(ctx.makeImage())
    }

    let leftImg = try solidImage(r: 0.9, g: 0.1, b: 0.1)   // red on left monitor
    let rightImg = try solidImage(r: 0.1, g: 0.2, b: 0.95) // blue on right monitor
    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Left", bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Right", bounds: CGRect(x: 1920, y: 0, width: 1920, height: 1080), isMain: false, updatedAtMs: 0)

    var optional: CVPixelBuffer?
    #expect(CVPixelBufferCreate(nil, 960, 360, kCVPixelFormatType_32BGRA,
                               [kCVPixelBufferCGImageCompatibilityKey: true,
                                kCVPixelBufferCGBitmapContextCompatibilityKey: true] as CFDictionary,
                               &optional) == kCVReturnSuccess)
    let buffer = try #require(optional)

    try TimelapseCompositeRenderer.draw(imagesByDisplayKey: ["d1": leftImg, "d2": rightImg],
                                        displays: [d1, d2],
                                        timeMs: 1_798_761_600_000,
                                        timestamp: .hidden,
                                        renderer: TimelapseRenderer(),
                                        into: buffer)

    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    let pixels = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
    let stride = CVPixelBufferGetBytesPerRow(buffer)

    // Sample center of left half (x=240, y=180) -> BGRA red channel high
    let leftOff = 180 * stride + 240 * 4
    #expect(pixels[leftOff + 2] > 180) // R
    #expect(pixels[leftOff + 0] < 60)  // B

    // Sample center of right half (x=720, y=180) -> BGRA blue channel high
    let rightOff = 180 * stride + 720 * 4
    #expect(pixels[rightOff + 0] > 180) // B
    #expect(pixels[rightOff + 2] < 60)  // R
  }

  // MARK: - App-time & Session frontmost attribution

  @Test func appTimeAndSessionsUseFrontmostAppWhenSecondaryDisplayDiffers() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    defer { sqlite3_close(handle) }

    #expect(sqlite3_exec(handle, """
      CREATE TABLE ts_snapshot(
        id INTEGER PRIMARY KEY,
        started_at_ms INTEGER NOT NULL,
        path TEXT NOT NULL,
        app_bundle_id TEXT,
        app_name TEXT,
        front_app_bundle_id TEXT,
        front_app_name TEXT,
        text_ref_id INTEGER,
        text_store_id INTEGER,
        capture_kind TEXT NOT NULL DEFAULT 'screen',
        display_key TEXT
      );
      INSERT INTO ts_snapshot VALUES
        (1, 0,      '/s/1.heic', 'com.apple.dt.Xcode',      'Xcode', NULL,                 NULL,    NULL, NULL, 'screen', 'd1'),
        (2, 10_000, '/s/2.heic', 'com.tinyspeck.slackmacgap','Slack', 'com.apple.dt.Xcode', 'Xcode', NULL, NULL, 'screen', 'd2'),
        (3, 50_000, '/s/3.heic', 'com.apple.dt.Xcode',      'Xcode', NULL,                 NULL,    NULL, NULL, 'screen', 'd1'),
        (4, 60_000, '/s/4.heic', 'com.tinyspeck.slackmacgap','Slack', '',                   NULL,    NULL, NULL, 'screen', 'd2'),
        (5, 70_000, '/s/5.heic', 'com.apple.Safari',        'Safari', NULL,                NULL,    NULL, NULL, 'screen', 'd1');
    """, nil, nil, nil) == SQLITE_OK)
    DB.createSessionSketchTableIfNeeded(db: handle)

    // AppTime captures must credit Xcode (not passive Slack) for row 2, and unknown ('') for row 4.
    let result = try DB.appTimeCaptures(fromMs: 0, toMs: 100_000, db: handle)
    #expect(result.captures.map(\.app) == [
      "com.apple.dt.Xcode",
      "com.apple.dt.Xcode",
      "com.apple.dt.Xcode",
      AppTimeRow.unknownApp,
      "com.apple.Safari"
    ])
    let rolled = AppTimeRollup.rows(captures: result.captures, nextCaptureMs: nil, bucketMs: AppTimeRollup.quarterHourMs)
    let xcodeDwell = rolled.first(where: { $0.app == "com.apple.dt.Xcode" })?.dwellMs ?? 0
    let slackDwell = rolled.first(where: { $0.app == "com.tinyspeck.slackmacgap" })?.dwellMs ?? 0
    #expect(xcodeDwell == Int64(60_000))
    #expect(slackDwell == Int64(0))

    // Session samples must also resolve the frontmost app so secondary screens don't split sessions.
    let sessionRows = try DB.sessionSampleRows(fromMs: 0, toMs: 100_000, db: handle)
    #expect(sessionRows.map(\.appBundleId) == [
      "com.apple.dt.Xcode",
      "com.apple.dt.Xcode",
      "com.apple.dt.Xcode",
      nil,
      "com.apple.Safari"
    ])
  }

  // MARK: - Per-display dedup context isolation

  @Test func secondaryDisplayContextKeyIgnoresFrontmostAppSwitchesOnOtherDisplay() {
    let d1Bounds = CGRect(x: 0, y: 0, width: 1512, height: 982)
    let d2Bounds = CGRect(x: 1512, y: 0, width: 2560, height: 1440)
    let windows: [DisplayAppResolver.WindowSample] = [
      .init(pid: 10, frame: CGRect(x: 20, y: 40, width: 1400, height: 900), bundleId: "com.apple.dt.Xcode", appName: "Xcode", windowID: 100),
      .init(pid: 20, frame: CGRect(x: 1560, y: 60, width: 1200, height: 900), bundleId: "com.tinyspeck.slackmacgap", appName: "Slack", windowID: 200)
    ]
    let resolver = DisplayAppResolver(ownBundleId: "com.muzhen.TimeScroll", windowProvider: { windows })

    let d1Before = resolver.resolve(for: d1Bounds, frontmost: ("com.apple.dt.Xcode", "Xcode"), frontmostPID: 10, blacklistedBundleIds: [])
    let d2Before = resolver.resolve(for: d2Bounds, frontmost: ("com.apple.dt.Xcode", "Xcode"), frontmostPID: 10, blacklistedBundleIds: [])
    #expect(d1Before.isFrontmost == true)
    #expect(d2Before.isFrontmost == false)
    #expect(d2Before.windowID == 200)

    let d2KeyBefore = FrameOutput.displayContextKey(resolved: d2Before, frontmostPID: 10, titleProvider: { _ in "FileA.swift" })
    // User switches window title or activates Terminal on Display 1; Display 2's context stays identical!
    let d2After = resolver.resolve(for: d2Bounds, frontmost: ("com.apple.Terminal", "Terminal"), frontmostPID: 30, blacklistedBundleIds: [])
    let d2KeyAfter = FrameOutput.displayContextKey(resolved: d2After, frontmostPID: 30, titleProvider: { _ in "zsh" })
    #expect(d2KeyBefore == "com.tinyspeck.slackmacgap\u{1F}#200")
    #expect(d2KeyBefore == d2KeyAfter)

    // Meanwhile Display 1's key includes the active window title.
    let d1KeyA = FrameOutput.displayContextKey(resolved: d1Before, frontmostPID: 10, titleProvider: { _ in "FileA.swift" })
    let d1KeyB = FrameOutput.displayContextKey(resolved: d1Before, frontmostPID: 10, titleProvider: { _ in "FileB.swift" })
    #expect(d1KeyA != d1KeyB)
  }

  // MARK: - Display topology intervals & unplugged monitor pruning

  @Test func topologyTableAndTrackerRecordDisconnectsAndRecoverOrphans() throws {
    var db: OpaquePointer?
    #expect(sqlite3_open(":memory:", &db) == SQLITE_OK)
    let handle = try #require(db)
    defer { sqlite3_close(handle) }

    #expect(sqlite3_exec(handle, """
      CREATE TABLE ts_snapshot(id INTEGER PRIMARY KEY, started_at_ms INTEGER NOT NULL, capture_kind TEXT NOT NULL DEFAULT 'screen');
      INSERT INTO ts_snapshot VALUES (1, 100_000, 'screen'), (2, 150_000, 'screen');
    """, nil, nil, nil) == SQLITE_OK)
    DB.createDisplayTopologyTableIfNeeded(db: handle)

    // Simulate an orphaned open interval from an earlier crash before launch at 200_000.
    let orphanId = try DB.beginDisplayTopology(startedAtMs: 90_000, displayKeys: ["d1", "d2"], db: handle)
    #expect(orphanId > 0)
    #expect(DB.closeOrphanedDisplayTopologies(startedBeforeMs: 200_000, db: handle))

    let closedOrphans = DB.displayTopologyIntervals(fromMs: 0, toMs: 300_000, db: handle)
    #expect(closedOrphans.count == 1)
    #expect(closedOrphans[0].endedAtMs == Int64(150_000))
    #expect(closedOrphans[0].displayKeys == Set(["d1", "d2"]))

    // Start new session with d1+d2 at 300_000, then unplug d2 at 400_000.
    let dualId = try DB.beginDisplayTopology(startedAtMs: 300_000, displayKeys: ["d1", "d2"], db: handle)
    DB.endDisplayTopology(id: dualId, endedAtMs: 400_000, db: handle)
    _ = try DB.beginDisplayTopology(startedAtMs: 401_000, displayKeys: ["d1"], db: handle)

    let at350 = DB.displayTopologyInterval(at: 350_000, db: handle)
    #expect(at350?.displayKeys == Set(["d1", "d2"]))
    let at450 = DB.displayTopologyInterval(at: 450_000, db: handle)
    #expect(at450?.displayKeys == Set(["d1"]))
  }

  @Test func unpluggedDisplayDropsOutImmediatelyAtTopologyDisconnect() {
    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Studio", bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 0)

    // Continuous capture (no 15-minute break!): d2 unplugged at t=300_000, d1 keeps capturing at 310_000 and 600_000.
    let metasDesc: [SnapshotMeta] = [
      makeMeta(id: 4, ms: 600_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 3, ms: 310_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 2, ms: 290_000, displayKey: "d2", app: "Safari"),
      makeMeta(id: 1, ms: 280_000, displayKey: "d1", app: "Xcode")
    ]
    let topologies = [
      DisplayTopologyInterval(id: 1, startedAtMs: 270_000, endedAtMs: 300_000, displayKeys: ["d1", "d2"]),
      DisplayTopologyInterval(id: 2, startedAtMs: 301_000, endedAtMs: nil, displayKeys: ["d1"])
    ]
    let index = DisplayTimelineIndex(metas: metasDesc, knownDisplays: [d1, d2], topologyIntervals: topologies)

    // Before disconnect (t=290_000): both monitors shown.
    let beforeUnplug = index.activeFrames(at: 290_000, selectedIndex: 2, metas: metasDesc)
    #expect(beforeUnplug.map(\.display.key) == ["d1", "d2"])

    // Right after disconnect (t=310_000, only 20s after d2's last frame): d2 is gone immediately!
    let afterUnplug = index.activeFrames(at: 310_000, selectedIndex: 1, metas: metasDesc)
    #expect(afterUnplug.map(\.display.key) == ["d1"])

    // Scrubbing to t=600_000 while previously locked to d2 returns nil so jump falls back to d1.
    #expect(index.nearestIndexForDisplay("d2", to: 600_000, metas: metasDesc) == nil)
  }

  // MARK: - Carry-in paging & stacked timeline lanes

  @Test func carryInFramesKeepStaticSecondaryDisplayVisibleAcrossPageBoundary() {
    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Studio", bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 0)

    // Loaded page only holds d1 frames from 2_000_000..2_500_000; d2's last frame was at 1_000_000 inside the same topology!
    let metasDesc: [SnapshotMeta] = [
      makeMeta(id: 20, ms: 2_500_000, displayKey: "d1", app: "Xcode"),
      makeMeta(id: 19, ms: 2_000_000, displayKey: "d1", app: "Xcode")
    ]
    let d2CarryIn = makeMeta(id: 5, ms: 1_000_000, displayKey: "d2", app: "Docs")
    let topologies = [
      DisplayTopologyInterval(id: 1, startedAtMs: 900_000, endedAtMs: nil, displayKeys: ["d1", "d2"])
    ]

    let index = DisplayTimelineIndex(metas: metasDesc,
                                     knownDisplays: [d1, d2],
                                     topologyIntervals: topologies,
                                     carryInFramesByDisplayKey: ["d2": d2CarryIn])
    #expect(index.hasMultipleDisplays == true)

    let active = index.activeFrames(at: 2_500_000, selectedIndex: 0, metas: metasDesc)
    #expect(active.count == 2)
    #expect(active[0].display.key == "d1" && active[0].metaIndex == 0)
    #expect(active[1].display.key == "d2" && active[1].meta.id == Int64(5) && active[1].metaIndex == nil)

    // Stacked timeline lanes include both monitors with clean non-interleaved segments.
    let lanes = TimelineDisplayLanePlanner.buildLanes(metas: metasDesc, displayIndex: index, resolvedEndMs: { $0.startedAtMs })
    #expect(lanes.map(\.display.key) == ["d1", "d2"])
    #expect(lanes[0].segments.count >= 1)
    #expect(lanes[1].segments.count == 1)
    #expect(lanes[1].segments[0].appName == "Docs")

    // Lane geometry & hit-testing split vertically without overlap.
    let rect = CGRect(x: 0, y: 40, width: 500, height: 34)
    let rects = TimelineDisplayLanePlanner.laneRects(in: rect, laneCount: 2, spacing: 2)
    #expect(rects.count == 2)
    #expect(rects[0].height == 16 && rects[1].height == 16)
    #expect(rects[0].maxY + 2 == rects[1].minY)
    #expect(TimelineDisplayLanePlanner.laneIndex(at: 45, in: rect, laneCount: 2, spacing: 2) == 0)
    #expect(TimelineDisplayLanePlanner.laneIndex(at: 65, in: rect, laneCount: 2, spacing: 2) == 1)
  }

  // MARK: - Multi-display MCP (get_screen_at & search_timescroll)

  @Test func mcpScreenAtReturnsAllActiveDisplaysAndRespectsTopology() throws {
    let database = try SnapshotRangeTestDatabase()
    DB.createDisplayTableIfNeeded(db: database.db)
    DB.createDisplayTopologyTableIfNeeded(db: database.db)

    let d1 = DisplayInfo(key: "d1", displayID: 1, name: "Built-in", bounds: CGRect(x: 0, y: 0, width: 1512, height: 982), isMain: true, updatedAtMs: 0)
    let d2 = DisplayInfo(key: "d2", displayID: 2, name: "Studio Display", bounds: CGRect(x: 1512, y: 0, width: 2560, height: 1440), isMain: false, updatedAtMs: 0)
    try DB.upsertDisplay(d1, db: database.db)
    try DB.upsertDisplay(d2, db: database.db)

    let t0: Int64 = 1_797_406_800_000
    database.exec("""
      INSERT INTO ts_snapshot(id, started_at_ms, path, app_bundle_id, app_name, capture_kind, display_key) VALUES
        (1, \(t0 - 10_000), '/m/1.heic', 'com.apple.dt.Xcode', 'Xcode', 'screen', 'd1'),
        (2, \(t0 - 5_000),  '/m/2.heic', 'com.apple.Safari',   'Safari','screen', 'd2'),
        (3, \(t0 + 60_000), '/m/3.heic', 'com.apple.dt.Xcode', 'Xcode', 'screen', 'd1');
    """)
    let topo1 = try DB.beginDisplayTopology(startedAtMs: t0 - 20_000, displayKeys: ["d1", "d2"], db: database.db)
    DB.endDisplayTopology(id: topo1, endedAtMs: t0 + 10_000, db: database.db)
    _ = try DB.beginDisplayTopology(startedAtMs: t0 + 11_000, displayKeys: ["d1"], db: database.db)

    // At t0: both displays connected.
    let atDual = DB.screenCapturesByDisplay(atOrBeforeMs: t0, db: database.db)
    #expect(atDual.map(\.id) == [1, 2])

    // At t0 + 70s (after d2 disconnected): only d1 returned.
    let atSingle = DB.screenCapturesByDisplay(atOrBeforeMs: t0 + 70_000, db: database.db)
    #expect(atSingle.map(\.id) == [3])

    // MCPScreenAtHandler + MCPScreenAtTool format both displays cleanly.
    let handler = MCPScreenAtHandler(sources: .init(
      captureAtOrBefore: { DB.screenCapture(atOrBeforeMs: $0, db: database.db) },
      captureAfter: { DB.screenCapture(afterMs: $0, db: database.db) },
      captureRan: { _, _ in true },
      text: { "text-\($0.id)" },
      place: { _ in nil },
      imageJPEG: { _, _ in nil },
      capturesByDisplayAtOrBefore: { DB.screenCapturesByDisplay(atOrBeforeMs: $0, db: database.db) },
      displayLabels: { DisplayInfo.labels(for: DB.allDisplays(db: database.db)) }
    ))
    let reply = handler.reply(to: .init(timeMs: t0, toleranceSeconds: 300, includeImage: false, imageMaxPixel: nil))
    #expect(reply.screen?.display == "Studio Display")
    #expect(reply.screen?.app == "Safari")
    #expect(reply.additionalScreens?.count == 1)
    #expect(reply.additionalScreens?.first?.display == "Built-in")
    #expect(reply.additionalScreens?.first?.app == "Xcode")

    let content = MCPScreenAtTool.content(for: reply)
    #expect(content.count == 2)
    if case let .text(firstJSON) = content[0], case let .text(secondJSON) = content[1] {
      #expect(firstJSON.contains(#""display":"Studio Display""#))
      #expect(secondJSON.contains(#""display":"Built-in""#))
    } else {
      Issue.record("Expected two text content entries for two active displays")
    }
  }
}
