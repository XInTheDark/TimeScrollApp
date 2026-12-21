import Foundation
import Testing
@testable import TimeScroll

struct MCPScreenAtHandlerTests {
  private static let minute: Int64 = 60_000
  private static let t: Int64 = 1_797_406_800_000

  private func capture(_ id: Int64, at timeMs: Int64, app: String? = "Safari", bundle: String? = "com.apple.Safari") -> ScreenCaptureRef {
    ScreenCaptureRef(id: id, startedAtMs: timeMs, appBundleId: bundle, appName: app, path: "/media/\(id).heic")
  }

  /// Captures in time order, and the stretches capture ran for.
  private func handler(_ captures: [ScreenCaptureRef], ran: [ClosedRange<Int64>] = [], place: MCPBridge.Place? = nil,
                       text: String = "screen text") -> MCPScreenAtHandler {
    MCPScreenAtHandler(sources: .init(
      captureAtOrBefore: { time in captures.last { $0.startedAtMs <= time } },
      captureAfter: { time in captures.first { $0.startedAtMs > time } },
      captureRan: { from, to in ran.contains { $0.lowerBound <= from && $0.upperBound >= to } },
      text: { _ in text },
      place: { _ in place },
      imageJPEG: { capture, maxPixel in Data([UInt8(capture.id), UInt8((maxPixel ?? 0) / 256)]) }))
  }

  private func request(at timeMs: Int64 = t, tolerance: Int = 300, image: Bool = false, maxPixel: Int? = nil) -> MCPBridge.ScreenAtRequest {
    .init(timeMs: timeMs, toleranceSeconds: tolerance, includeImage: image, imageMaxPixel: maxPixel)
  }

  /// A time that hasn't come yet: capture still running vouches for now, not for then.
  @Test func aFutureTimeIsNotAnsweredAsAnUnchangedScreen() {
    let now = Self.t
    let last = capture(1, at: now - 40 * Self.minute)
    func handler(ranUntil end: Int64) -> MCPScreenAtHandler {
      MCPScreenAtHandler(sources: .init(
        captureAtOrBefore: { time in last.startedAtMs <= time ? last : nil },
        captureAfter: { _ in nil },
        // An open session has no end, so it covers any time asked about.
        captureRan: { from, to in from >= last.startedAtMs && to <= end },
        text: { _ in "" }, place: { _ in nil }, imageJPEG: { _, _ in nil },
        nowMs: { now }))
    }
    let aYearAhead = handler(ranUntil: .max).reply(to: request(at: now + 365 * 24 * 60 * Self.minute))
    #expect(aYearAhead.screen == nil)
    #expect(aYearAhead.nearestBefore == MCPTime.iso(last.startedAtMs))

    // Within the tolerance of now it is the present, checked up to now.
    let justAhead = handler(ranUntil: now).reply(to: request(at: now + 2 * Self.minute))
    #expect(justAhead.screen?.screenUnchanged == true)
  }

  /// A helper that asks for more than the tool allows is held to the limit, not trusted with it.
  @Test func anOversizedToleranceIsHeldToTheLimit() {
    let captures = [capture(1, at: Self.t - 2 * 60 * Self.minute)]
    #expect(handler(captures).reply(to: request(tolerance: .max)).screen == nil)
    #expect(handler(captures).reply(to: request(tolerance: -5)).screen == nil)
    #expect(handler([capture(1, at: Self.t - 59 * Self.minute)]).reply(to: request(tolerance: .max)).screen != nil)
  }

  @Test func theLastCaptureBeforeTheTimeIsReturned() {
    let reply = handler([capture(1, at: Self.t - 10 * Self.minute), capture(2, at: Self.t - 2 * Self.minute), capture(3, at: Self.t + 1_000)])
      .reply(to: request())
    #expect(reply.kind == MCPBridge.Kind.screenAt && reply.error == nil)
    #expect(reply.requestedTime == MCPTime.iso(Self.t))
    #expect(reply.screen?.time == MCPTime.iso(Self.t - 2 * Self.minute))
    #expect(reply.screen?.link == TimeScrollLink.moment(Self.t - 2 * Self.minute))
    #expect(reply.screen?.secondsFromRequest == 120)
    #expect(reply.screen?.screenUnchanged == false)
    #expect(reply.screen?.app == "Safari")
    #expect(reply.screen?.ocrText == "screen text")
    #expect(reply.screen?.imageJPEG == nil)
  }

  @Test func aCaptureJustAfterTheTimeIsNeverReturned() {
    let reply = handler([capture(1, at: Self.t - 20 * Self.minute), capture(2, at: Self.t + 1_000)]).reply(to: request())
    #expect(reply.screen == nil)
    #expect(reply.nearestBefore == MCPTime.iso(Self.t - 20 * Self.minute))
    #expect(reply.nearestAfter == MCPTime.iso(Self.t + 1_000))
  }

  @Test func toleranceIsInclusiveAndZeroNeedsAnExactCapture() {
    let captures = [capture(1, at: Self.t - 5 * Self.minute)]
    #expect(handler(captures).reply(to: request(tolerance: 300)).screen != nil)
    #expect(handler(captures).reply(to: request(tolerance: 299)).screen == nil)
    #expect(handler(captures).reply(to: request(tolerance: 0)).screen == nil)
    #expect(handler([capture(1, at: Self.t)]).reply(to: request(tolerance: 0)).screen?.secondsFromRequest == 0)
  }

  @Test func anOlderCaptureCountsWhileCaptureKeptRunning() {
    let captures = [capture(1, at: Self.t - 40 * Self.minute)]
    let running = handler(captures, ran: [(Self.t - 60 * Self.minute)...(Self.t + Self.minute)]).reply(to: request())
    #expect(running.screen?.screenUnchanged == true)
    #expect(running.screen?.secondsFromRequest == 2_400)

    // Capture stopped ten minutes before the time: the screen then is unknown.
    let stopped = handler(captures, ran: [(Self.t - 60 * Self.minute)...(Self.t - 10 * Self.minute)]).reply(to: request())
    #expect(stopped.screen == nil)
    #expect(stopped.nearestBefore == MCPTime.iso(Self.t - 40 * Self.minute))
    #expect(stopped.nearestAfter == nil)
  }

  @Test func withNoCapturesNothingIsFound() {
    let reply = handler([]).reply(to: request())
    #expect(reply.screen == nil && reply.nearestBefore == nil && reply.nearestAfter == nil && reply.error == nil)
  }

  @Test func thePlaceIsPassedThroughOnlyWhenTheSourceGivesOne() {
    let captures = [capture(1, at: Self.t)]
    #expect(handler(captures).reply(to: request()).screen?.place == nil)
    let place = handler(captures, place: MCPBridge.Place(url: "https://example.com")).reply(to: request()).screen?.place
    #expect(place?.url == "https://example.com")
  }

  @Test func theImageIsEncodedOnlyWhenAsked() {
    let captures = [capture(7, at: Self.t)]
    #expect(handler(captures).reply(to: request(image: false)).screen?.imageJPEG == nil)
    #expect(handler(captures).reply(to: request(image: true, maxPixel: 512)).screen?.imageJPEG == Data([7, 2]))
  }

  @Test func longTextIsCutAndAMissingAppNameFallsBack() {
    let long = String(repeating: "x", count: MCPScreenAtHandler.ocrCharacterLimit + 500)
    let reply = handler([capture(1, at: Self.t, app: nil, bundle: nil)], text: long).reply(to: request())
    #expect(reply.screen?.ocrText.count == MCPScreenAtHandler.ocrCharacterLimit)
    #expect(reply.screen?.app == "Unknown")
    #expect(handler([capture(1, at: Self.t, app: nil, bundle: "com.x")]).reply(to: request()).screen?.app == "com.x")
  }
}

struct CaptureCoverageTests {
  private func database(sessions: [(start: Double, end: Double?)]) throws -> SnapshotRangeTestDatabase {
    let database = try SnapshotRangeTestDatabase()
    database.exec("CREATE TABLE ts_usage_session (id INTEGER PRIMARY KEY AUTOINCREMENT, start_s REAL NOT NULL, end_s REAL);")
    for session in sessions {
      database.exec("INSERT INTO ts_usage_session(start_s, end_s) VALUES(\(session.start), \(session.end.map { "\($0)" } ?? "NULL"));")
    }
    return database
  }

  @Test func oneSessionMustCoverTheWholeStretch() throws {
    let database = try database(sessions: [(100, 200), (300, 400)])
    let db = database.db
    #expect(DB.captureRan(fromMs: 100_000, toMs: 200_000, db: db))
    #expect(DB.captureRan(fromMs: 150_000, toMs: 160_000, db: db))
    #expect(!DB.captureRan(fromMs: 99_999, toMs: 150_000, db: db))
    #expect(!DB.captureRan(fromMs: 150_000, toMs: 200_001, db: db))
    // Two sessions with a gap between them do not cover it.
    #expect(!DB.captureRan(fromMs: 150_000, toMs: 350_000, db: db))
  }

  @Test func aSessionStillRunningCoversEverythingAfterItsStart() throws {
    let database = try database(sessions: [(100, nil)])
    let db = database.db
    #expect(DB.captureRan(fromMs: 100_000, toMs: 9_000_000_000, db: db))
    #expect(!DB.captureRan(fromMs: 50_000, toMs: 150_000, db: db))
  }

  @Test func withNoSessionsCaptureNeverRan() throws {
    let database = try database(sessions: [])
    #expect(!DB.captureRan(fromMs: 0, toMs: 1, db: database.db))
  }
}
