import Foundation
import Testing
@testable import TimeScroll

/// A database that can be "locked" like the vault, over a throwaway Time Warp database.
private final class LockableDatabase: TimeWarpDatabase {
  let backing: TimeWarpTestDatabase
  var isLocked = false

  init() throws { backing = try TimeWarpTestDatabase() }

  var timeWarpIsWritable: Bool { !isLocked }

  func timeWarpApply(_ writes: [TimeWarpWrite], resolving ids: inout [Int64: Int64]) throws -> [Int64?] {
    guard !isLocked else { throw CancellationError() }
    return try DB.timeWarpApply(writes, resolving: &ids, db: backing.db, cache: backing.cache)
  }

  func timeWarpCloseAbandonedSpans(excluding live: Set<Int64>) throws {
    guard !isLocked else { throw CancellationError() }
    DB.timeWarpCloseAbandonedSpans(excluding: live, db: backing.db)
  }
}

struct TimeWarpDeferredStoreTests {
  private let database: LockableDatabase
  private let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("tw-spool-\(UUID().uuidString).twq")

  init() throws { database = try LockableDatabase() }

  /// Reversing bytes stands in for the vault's encryption.
  private func spool(canRead: Bool = true, isAwaitingKey: @escaping () -> Bool = { false }) -> TimeWarpSpool {
    TimeWarpSpool(location: { url }, seal: { Data($0.reversed()) },
                  unseal: { if canRead { return Data($0.reversed()) }; throw CancellationError() },
                  isAwaitingKey: isAwaitingKey)
  }

  private func store() -> TimeWarpDeferredStore {
    TimeWarpDeferredStore(database: database, spool: spool())
  }

  private func start(_ value: String, at ms: Int64, kind: TimeWarpItemKind = .page,
                     source: TimeWarpSource = .front) -> TimeWarpSpanStart {
    TimeWarpSpanStart(item: TimeWarpItem(kind: kind, value: value), source: source, appBundleId: "com.a", startMs: ms)
  }

  private var spans: [TimeWarpSpanRecord] { database.backing.spans() }

  @Test func closeWhileLockedIsReplayedWithItsTime() {
    let store = store()
    let id = store.timeWarpApply([.open(start("https://a.com/", at: 1_000))])[0]!
    database.isLocked = true
    _ = store.timeWarpApply([.close(ids: [id], endMs: 5_000)])
    database.isLocked = false
    store.timeWarpFlush()
    #expect(spans.map(\.endMs) == [5_000])
    #expect(!database.backing.isOpen(id))
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test func spansMadeEntirelyWhileLockedAreKept() {
    let store = store()
    database.isLocked = true
    let first = store.timeWarpApply([.open(start("https://a.com/", at: 1_000))])[0]!
    #expect(first < 0)
    _ = store.timeWarpApply([.close(ids: [first], endMs: 2_000), .open(start("https://b.com/", at: 2_000))])
    #expect(spans.isEmpty)
    database.isLocked = false
    store.timeWarpFlush()
    #expect(spans.map(\.value) == ["https://a.com/", "https://b.com/"])
    #expect(spans[0].endMs == 2_000)
    // The one still in progress became a real open row; its provisional id still closes it.
    let second = database.backing.count("SELECT id FROM ts_tw_span WHERE is_open = 1;")
    #expect(second > 0)
  }

  @Test func aSpanHeldAcrossUnlockClosesThroughItsProvisionalId() {
    let store = store()
    database.isLocked = true
    let id = store.timeWarpApply([.open(start("https://a.com/", at: 1_000))])[0]!
    database.isLocked = false
    _ = store.timeWarpApply([.close(ids: [id], endMs: 9_000)])
    #expect(spans.map(\.endMs) == [9_000])
    #expect(database.backing.count("SELECT COUNT(*) FROM ts_tw_span WHERE is_open = 1;") == 0)
  }

  @Test func warpPointMadeWhileLockedKeepsItsNameAndWindows() {
    let store = store()
    database.isLocked = true
    let id = store.timeWarpApply([.record(start("", at: 1_000, kind: .warpPoint, source: .event), endMs: 1_000, id: 0)])[0]!
    _ = store.timeWarpApply([.workspace(id: id, windows: 2, items: 3, data: Data("{}".utf8))])
    _ = store.timeWarpApply([.rename(id: id, note: "before lunch")])
    database.isLocked = false
    store.timeWarpFlush()
    let points = DB.timeWarpSavedPoints(limit: 10, db: database.backing.db)
    #expect(points.map(\.name) == ["before lunch"])
    #expect(points.first?.windowCount == 2)
    #expect(points.first?.itemCount == 3)
  }

  @Test func replayingTheSameSpoolTwiceAddsNothing() throws {
    let store = store()
    database.isLocked = true
    let id = store.timeWarpApply([.record(start("", at: 1_000, kind: .warpPoint, source: .event), endMs: 1_000, id: 0)])[0]!
    _ = store.timeWarpApply([.rename(id: id, note: "x"), .record(start("https://a.com/", at: 5), endMs: 10, id: 0)])
    // As if the app quit after committing the replay but before removing the file.
    let copy = try Data(contentsOf: url)
    database.isLocked = false
    store.timeWarpFlush()
    try copy.write(to: url)
    self.store().timeWarpFlush()
    #expect(database.backing.count("SELECT COUNT(*) FROM ts_tw_span;") == 2)
  }

  @Test func abandonedSpansCloseOnceUnlockedAndLiveOnesStayOpen() {
    database.backing.add("https://crashed.com/", start: 100, end: 100, isOpen: true)
    let store = store()
    database.isLocked = true
    store.timeWarpCloseAbandonedSpans()
    database.isLocked = false
    let live = store.timeWarpApply([.open(start("https://new.com/", at: 500))])[0]!
    store.timeWarpCloseAbandonedSpans()
    #expect(database.backing.isOpen(live))
    #expect(database.backing.count("SELECT COUNT(*) FROM ts_tw_span WHERE is_open = 1;") == 1)
  }

  @Test func aHalfWrittenRecordOnlyLosesItself() throws {
    let spool = spool()
    spool.append([.rename(id: 1, note: "a")])
    spool.append([.rename(id: 2, note: "b")])
    let data = try Data(contentsOf: url)
    try data.dropLast(3).write(to: url)
    #expect(spool.read() == [.rename(id: 1, note: "a")])
  }

  @Test func anUnreadableSpoolIsDroppedOnlyWhenTheDatabaseIsWritable() {
    spool().append([.delete(id: 1)])
    let store = TimeWarpDeferredStore(database: database, spool: spool(canRead: false))
    database.isLocked = true
    store.timeWarpFlush()
    #expect(FileManager.default.fileExists(atPath: url.path))
    database.isLocked = false
    store.timeWarpFlush()
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  /// An unlock opens the database a moment before the vault's key is installed.
  @Test func aSpoolIsKeptWhileTheDatabaseIsOpenButTheKeyIsNotInstalledYet() {
    var hasKey = false
    let store = TimeWarpDeferredStore(database: database, spool: spool(isAwaitingKey: { !hasKey }))
    let id = store.timeWarpApply([.open(start("https://a.com/", at: 1_000))])[0]!
    database.isLocked = true
    _ = store.timeWarpApply([.close(ids: [id], endMs: 5_000)])
    database.isLocked = false
    store.timeWarpFlush()
    #expect(FileManager.default.fileExists(atPath: url.path))
    #expect(database.backing.isOpen(id))
    hasKey = true
    store.timeWarpFlush()
    #expect(spans.map(\.endMs) == [5_000])
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test func changesMadeBeforeTheKeyArrivesStayInOrderBehindTheSpool() {
    var hasKey = false
    let store = TimeWarpDeferredStore(database: database, spool: spool(isAwaitingKey: { !hasKey }))
    database.isLocked = true
    let first = store.timeWarpApply([.open(start("https://a.com/", at: 1_000))])[0]!
    _ = store.timeWarpApply([.close(ids: [first], endMs: 2_000)])
    database.isLocked = false
    // Writable, no key: this must wait behind the kept close instead of reaching the database first.
    let second = store.timeWarpApply([.open(start("https://b.com/", at: 2_000))])[0]!
    #expect(spans.isEmpty)
    hasKey = true
    _ = store.timeWarpApply([.close(ids: [second], endMs: 3_000)])
    #expect(spans.map(\.value) == ["https://a.com/", "https://b.com/"])
    #expect(spans.map(\.endMs) == [2_000, 3_000])
    #expect(database.backing.count("SELECT COUNT(*) FROM ts_tw_span WHERE is_open = 1;") == 0)
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }
}
