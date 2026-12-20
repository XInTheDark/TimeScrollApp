import Foundation

/// Whether a screensaver is showing. Notifications say when one starts and stops; input after the
/// start also ends it, because any input dismisses a screensaver. A missed "stopped" notification
/// therefore cannot leave it marked as showing once the user is back.
struct ScreenSaverActivity {
  /// Input this soon after the start may be what started it (a hot corner or a shortcut).
  static let startInputGrace: TimeInterval = 2

  /// System uptime when the screensaver last started, or nil while none is showing.
  private(set) var startedAt: TimeInterval?

  var isActive: Bool { startedAt != nil }

  /// A repeated start moves the reference time, so input from before it is not counted.
  mutating func began(at uptime: TimeInterval) {
    startedAt = uptime
  }

  mutating func ended() {
    startedAt = nil
  }

  /// Ends it if the user gave input after it started. Returns whether that happened.
  mutating func endIfInputArrived(idleSeconds: TimeInterval, uptime: TimeInterval) -> Bool {
    guard let startedAt, idleSeconds < uptime - startedAt - Self.startInputGrace else { return false }
    self.startedAt = nil
    return true
  }
}
