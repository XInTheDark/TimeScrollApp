import Foundation
import Testing
@testable import TimeScroll

struct TimeWarpPresenceTests {
  private final class System: @unchecked Sendable {
    var idle: TimeInterval = 0
    var locked = false
    var asleep = false
    var heldAwake = false
    var uptime: TimeInterval = 1_000

    var state: TimeWarpSystemState {
      TimeWarpSystemState(idleSeconds: { self.idle }, isSessionLocked: { self.locked }, isDisplayAsleep: { self.asleep },
                          isDisplayHeldAwake: { self.heldAwake }, uptime: { self.uptime })
    }
  }

  @Test func nothingIsRecordedBehindTheLockScreenWhateverWokeIt() {
    let system = System()
    var presence = TimeWarpPresence(system: system.state)
    system.locked = true
    presence.suspend()
    presence.resume() // the display woke; the screen is still locked
    let can1 = presence.canRecord()
    #expect(!can1)
    system.locked = false
    let can2 = presence.canRecord()
    #expect(can2)
  }

  @Test func aMissedEndNotificationIsHealedByTheNextInput() {
    let system = System()
    var presence = TimeWarpPresence(system: system.state)
    presence.suspend()
    system.uptime += 60
    system.idle = 60
    let can3 = presence.canRecord()
    #expect(!can3)
    system.idle = 0.5
    let can4 = presence.canRecord()
    #expect(can4)
    system.idle = 90
    let can5 = presence.canRecord()
    #expect(can5, "the suspension is over for good")
  }

  @Test func awayMeansIdleWithNothingHoldingTheDisplayOn() {
    let system = System()
    let presence = TimeWarpPresence(system: system.state)
    system.idle = TimeWarpPresence.idleThreshold + 1
    #expect(presence.awaySeconds() == system.idle)
    system.heldAwake = true // a video or a call
    #expect(presence.awaySeconds() == nil)
    system.heldAwake = false
    system.idle = 10
    #expect(presence.awaySeconds() == nil)
    #expect(presence.secondsUntilAwayCheck() == TimeWarpPresence.idleThreshold - 10 + 1)
    system.idle = 10_000
    #expect(presence.secondsUntilAwayCheck() == 60)
  }
}
