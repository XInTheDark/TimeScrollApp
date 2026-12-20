import Foundation
import Testing
@testable import TimeScroll

struct ScreenSaverActivityTests {
  @Test func startsInactive() {
    var activity = ScreenSaverActivity()
    #expect(!activity.isActive)
    let ended1 = activity.endIfInputArrived(idleSeconds: 0, uptime: 100)
    #expect(!ended1)
  }

  @Test func staysActiveWithoutInputAndThroughTheInputThatStartedIt() {
    var activity = ScreenSaverActivity()
    activity.began(at: 100)
    // The hot-corner move that started it, one second before the check.
    let ended2 = activity.endIfInputArrived(idleSeconds: 0.5, uptime: 101.5)
    #expect(!ended2)
    // No input since: idle has grown as long as the screensaver has run.
    let ended3 = activity.endIfInputArrived(idleSeconds: 600, uptime: 700)
    #expect(!ended3)
    #expect(activity.isActive)
  }

  @Test func inputAfterTheStartEndsItOnce() {
    var activity = ScreenSaverActivity()
    activity.began(at: 100)
    let ended4 = activity.endIfInputArrived(idleSeconds: 3, uptime: 160)
    #expect(ended4)
    #expect(!activity.isActive)
    let ended5 = activity.endIfInputArrived(idleSeconds: 3, uptime: 170)
    #expect(!ended5)
  }

  @Test func aRepeatedStartIgnoresInputFromBeforeIt() {
    var activity = ScreenSaverActivity()
    activity.began(at: 100)
    // The stop was missed; the user worked until 495 and a new screensaver started at 500.
    activity.began(at: 500)
    let ended6 = activity.endIfInputArrived(idleSeconds: 15, uptime: 510)
    #expect(!ended6)
    #expect(activity.isActive)
  }

  @Test func endedClearsIt() {
    var activity = ScreenSaverActivity()
    activity.began(at: 100)
    activity.ended()
    #expect(!activity.isActive)
  }
}

struct ScreenSaverPausePlanTests {
  @Test func pausesOnlyARunningScreen() {
    #expect(ScreenSaverPausePlan.action(screenSaverActive: true, screenStatus: .running) == .pause)
    for status in [CaptureSourceStatus.inactive, .starting, .pausedForScreenSaver, .pausedForVault, .failed("x")] {
      #expect(ScreenSaverPausePlan.action(screenSaverActive: true, screenStatus: status) == .none)
    }
  }

  @Test func resumesOnlyAScreenItPaused() {
    #expect(ScreenSaverPausePlan.action(screenSaverActive: false, screenStatus: .pausedForScreenSaver) == .resume)
    for status in [CaptureSourceStatus.inactive, .starting, .running, .pausedForVault, .failed("x")] {
      #expect(ScreenSaverPausePlan.action(screenSaverActive: false, screenStatus: status) == .none)
    }
  }

  @Test func aPausedScreenIsNotRunning() {
    #expect(!CaptureSourceStatus.pausedForScreenSaver.isRunning)
    #expect(CaptureSourceStatus.pausedForScreenSaver.errorMessage == nil)
  }
}

@MainActor
struct ScreenSaverObserverTests {
  /// Injected clocks; the observer is never started, so no system notification reaches it.
  final class Clock {
    var idle: TimeInterval = 0
    var uptime: TimeInterval = 1_000
  }

  private func makeObserver(_ clock: Clock, _ changes: @escaping (Bool) -> Void) -> ScreenSaverObserver {
    ScreenSaverObserver(idleSeconds: { clock.idle }, uptime: { clock.uptime }, onChange: changes)
  }

  @Test func reportsStartAndStopOnce() {
    var changes: [Bool] = []
    let observer = makeObserver(Clock()) { changes.append($0) }
    observer.screenSaverEnded()
    #expect(changes.isEmpty)
    observer.screenSaverBegan()
    observer.screenSaverBegan()
    #expect(changes == [true])
    #expect(observer.isScreenSaverActive)
    // "willstop" and "didstop" both arrive.
    observer.screenSaverEnded()
    observer.screenSaverEnded()
    #expect(changes == [true, false])
    #expect(!observer.isScreenSaverActive)
  }

  @Test func inputHealsAMissedStop() {
    var changes: [Bool] = []
    let clock = Clock()
    let observer = makeObserver(clock) { changes.append($0) }
    observer.screenSaverBegan()
    clock.uptime += 300
    clock.idle = 300
    observer.checkForInput()
    #expect(changes == [true])
    clock.uptime += 10
    clock.idle = 4
    observer.checkForInput()
    #expect(changes == [true, false])
    // The late notification and later checks report nothing more.
    observer.screenSaverEnded()
    observer.checkForInput()
    #expect(changes == [true, false])
  }

  @Test func aNewStartAfterAHealedStopIsReportedAgain() {
    var changes: [Bool] = []
    let clock = Clock()
    let observer = makeObserver(clock) { changes.append($0) }
    observer.screenSaverBegan()
    clock.uptime += 60
    clock.idle = 1
    observer.checkForInput()
    clock.uptime += 600
    observer.screenSaverBegan()
    #expect(changes == [true, false, true])
    observer.stop()
    #expect(changes == [true, false, true, false])
  }
}
