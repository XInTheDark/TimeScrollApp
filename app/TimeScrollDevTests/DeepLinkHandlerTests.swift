import Foundation
import Testing
@testable import TimeScroll

@MainActor
struct DeepLinkHandlerTests {
  private static let now: Int64 = 1_797_000_000_000

  /// What the handler was asked to do, and the state it sees.
  @MainActor
  final class World {
    var databaseAvailable = true
    var snapshotsExist = true
    var shown: [Int64] = []
    var windowShows = 0
    let lookups = Lookups()

    func handler() -> DeepLinkHandler {
      let lookups = lookups
      return DeepLinkHandler(
        isDatabaseAvailable: { [unowned self] in databaseAvailable },
        find: { [unowned self] timeMs in
          await lookups.record(timeMs)
          return await MainActor.run { self.snapshotsExist ? Self.snapshot(at: timeMs) : nil }
        },
        show: { [unowned self] in shown.append($0.startedAtMs) },
        showWindow: { [unowned self] in windowShows += 1 },
        nowMs: { DeepLinkHandlerTests.now })
    }

    static func snapshot(at timeMs: Int64) -> SnapshotMeta {
      SnapshotMeta(id: timeMs, startedAtMs: timeMs, endedAtMs: nil, path: "/media/\(timeMs).heic", appBundleId: nil, appName: nil,
                   thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil)
    }
  }

  actor Lookups {
    private(set) var times: [Int64] = []
    func record(_ timeMs: Int64) { times.append(timeMs) }
  }

  private func link(_ timeMs: Int64) -> URL { URL(string: TimeScrollLink.moment(timeMs))! }

  @Test func aLinkShowsItsMoment() async {
    let world = World()
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.open(link(Self.now - 60_000))
    #expect(world.shown == [Self.now - 60_000])
    #expect(world.windowShows == 1)
    #expect(handler.pendingTimeMs == nil)
  }

  @Test func anInvalidLinkDoesNothing() async {
    let world = World()
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.open(URL(string: "timescroll://search?q=x")!)
    await handler.open(URL(string: "timescroll://moment?t=12")!)
    #expect(world.shown.isEmpty)
    #expect(world.windowShows == 0)
    #expect(await world.lookups.times.isEmpty)
  }

  @Test func aLinkThatLaunchedTheAppWaitsForLaunchToFinish() async {
    let world = World()
    let handler = world.handler()
    await handler.open(link(Self.now - 1_000))
    #expect(world.shown.isEmpty)
    #expect(world.windowShows == 0)
    await handler.appBecameReady()
    #expect(world.shown == [Self.now - 1_000])
    #expect(world.windowShows == 1)
  }

  @Test func aLockedVaultKeepsTheMomentUntilItIsUnlocked() async {
    let world = World()
    world.databaseAvailable = false
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.open(link(Self.now - 5_000))
    // The window (the locked view) shows; nothing is read and nothing unlocks.
    #expect(world.windowShows == 1)
    #expect(world.shown.isEmpty)
    #expect(await world.lookups.times.isEmpty)
    #expect(handler.pendingTimeMs == Self.now - 5_000)

    world.databaseAvailable = true
    await handler.databaseBecameAvailable()
    #expect(world.shown == [Self.now - 5_000])
    #expect(handler.pendingTimeMs == nil)
  }

  @Test func aNewerLinkReplacesAWaitingOne() async {
    let world = World()
    world.databaseAvailable = false
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.open(link(Self.now - 9_000))
    await handler.open(link(Self.now - 3_000))
    world.databaseAvailable = true
    await handler.databaseBecameAvailable()
    #expect(world.shown == [Self.now - 3_000])
  }

  @Test func anUnlockWithNoLinkWaitingDoesNothing() async {
    let world = World()
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.databaseBecameAvailable()
    #expect(world.shown.isEmpty)
    #expect(world.windowShows == 0)
  }

  @Test func withNoSnapshotsOnlyTheWindowShows() async {
    let world = World()
    world.snapshotsExist = false
    let handler = world.handler()
    await handler.appBecameReady()
    await handler.open(link(Self.now - 1_000))
    #expect(world.windowShows == 1)
    #expect(world.shown.isEmpty)
    #expect(handler.pendingTimeMs == nil)
  }
}
