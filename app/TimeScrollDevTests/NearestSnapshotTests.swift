import Foundation
import Testing
@testable import TimeScroll

struct NearestSnapshotTests {
  @Test func anEmptyDatabaseHasNoCapture() throws {
    let database = try SnapshotRangeTestDatabase()
    #expect(DB.screenCaptureNearest(toMs: 1_000, db: database.db) == nil)
    #expect(DB.screenCapture(atOrBeforeMs: 1_000, db: database.db) == nil)
    #expect(DB.screenCapture(afterMs: 1_000, db: database.db) == nil)
  }

  @Test func oneCaptureIsNearestToEveryTime() throws {
    let database = try SnapshotRangeTestDatabase()
    let id = database.addSnapshot(at: 5_000)
    #expect(DB.screenCaptureNearest(toMs: 0, db: database.db)?.id == id)
    #expect(DB.screenCaptureNearest(toMs: 5_000, db: database.db)?.id == id)
    #expect(DB.screenCaptureNearest(toMs: 9_000_000, db: database.db)?.id == id)
  }

  @Test func atOrBeforeIncludesTheExactTimeAndAfterDoesNot() throws {
    let database = try SnapshotRangeTestDatabase()
    let first = database.addSnapshot(at: 1_000)
    let second = database.addSnapshot(at: 2_000)
    #expect(DB.screenCapture(atOrBeforeMs: 2_000, db: database.db)?.id == second)
    #expect(DB.screenCapture(atOrBeforeMs: 1_999, db: database.db)?.id == first)
    #expect(DB.screenCapture(atOrBeforeMs: 999, db: database.db) == nil)
    #expect(DB.screenCapture(afterMs: 1_000, db: database.db)?.id == second)
    #expect(DB.screenCapture(afterMs: 2_000, db: database.db) == nil)
  }

  @Test func theCloserCaptureWinsAndTheEarlierOneWinsATie() throws {
    let database = try SnapshotRangeTestDatabase()
    let first = database.addSnapshot(at: 1_000)
    let second = database.addSnapshot(at: 2_000)
    #expect(DB.screenCaptureNearest(toMs: 1_400, db: database.db)?.id == first)
    #expect(DB.screenCaptureNearest(toMs: 1_600, db: database.db)?.id == second)
    #expect(DB.screenCaptureNearest(toMs: 1_500, db: database.db)?.id == first)
  }

  @Test func audioIsNeverTheScreenAtAMoment() throws {
    let database = try SnapshotRangeTestDatabase()
    let screen = database.addSnapshot(at: 1_000)
    database.addSnapshot(at: 5_000, kind: "audio", source: "microphone")
    let found = DB.screenCaptureNearest(toMs: 5_000, db: database.db)
    #expect(found?.id == screen)
    #expect(found?.startedAtMs == Int64(1_000))
    #expect(found?.appBundleId == "com.a")
  }
}
