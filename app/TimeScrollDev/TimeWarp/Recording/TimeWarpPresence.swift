import Foundation

/// Whether there is a user in front of an unlocked screen. Notifications say when that ends, and
/// the live system state is checked as well: waking to the lock screen records nothing, and a
/// missed "ended" notification is healed by the next input, so nothing can stay stuck.
struct TimeWarpPresence {
  /// Without input for this long, the user is away (unless something holds the display awake).
  static let idleThreshold: TimeInterval = 5 * 60

  var system: TimeWarpSystemState
  private var suspendedAt: TimeInterval?

  init(system: TimeWarpSystemState = .live) {
    self.system = system
  }

  /// Sleep, display sleep, lock, screensaver or user switch.
  mutating func suspend() {
    suspendedAt = system.uptime()
  }

  mutating func resume() {
    suspendedAt = nil
  }

  mutating func canRecord() -> Bool {
    guard !system.isSessionLocked(), !system.isDisplayAsleep() else { return false }
    if let suspendedAt {
      // Input since then (not counting the keys that triggered it) means it is over.
      guard system.idleSeconds() < system.uptime() - suspendedAt - 2 else { return false }
      self.suspendedAt = nil
    }
    return true
  }

  /// How long ago the user left, or nil while they count as present.
  func awaySeconds() -> TimeInterval? {
    let idle = system.idleSeconds()
    guard idle > Self.idleThreshold, !system.isDisplayHeldAwake() else { return nil }
    return idle
  }

  /// When it is next worth looking whether the user has left.
  func secondsUntilAwayCheck() -> TimeInterval {
    max(60, Self.idleThreshold - system.idleSeconds() + 1)
  }
}
