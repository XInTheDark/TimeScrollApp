import CoreGraphics
import Foundation
import IOKit.pwr_mgt

/// The system facts that decide whether the user can be seeing the screen. Injected in tests.
struct TimeWarpSystemState: Sendable {
  /// Seconds since the last keyboard, mouse or trackpad input.
  var idleSeconds: @Sendable () -> TimeInterval
  /// The screen is locked, or another user has it.
  var isSessionLocked: @Sendable () -> Bool
  var isDisplayAsleep: @Sendable () -> Bool
  /// Something keeps the display on without input, as a playing video or a call does.
  var isDisplayHeldAwake: @Sendable () -> Bool
  var uptime: @Sendable () -> TimeInterval

  static let live = TimeWarpSystemState(
    idleSeconds: {
      let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
      return idle.isFinite ? idle : 0
    },
    isSessionLocked: {
      guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return false }
      return session["CGSSessionScreenIsLocked"] as? Bool == true || session[kCGSessionOnConsoleKey] as? Bool == false
    },
    isDisplayAsleep: { CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
    isDisplayHeldAwake: {
      var status: Unmanaged<CFDictionary>?
      guard IOPMCopyAssertionsStatus(&status) == kIOReturnSuccess,
            let levels = status?.takeRetainedValue() as? [String: Int] else { return false }
      return (levels["PreventUserIdleDisplaySleep"] ?? 0) > 0
    },
    uptime: { ProcessInfo.processInfo.systemUptime })
}
