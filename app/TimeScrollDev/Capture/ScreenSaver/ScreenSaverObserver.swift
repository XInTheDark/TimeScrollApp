import AppKit
import CoreGraphics
import Foundation

/// Reports when a screensaver starts and ends. Event-driven; a slow timer runs only while one is
/// showing, to notice the user's return if the "stopped" notification never arrives.
@MainActor
final class ScreenSaverObserver {
  static let inputCheckInterval: TimeInterval = 10

  static let startNotification = Notification.Name("com.apple.screensaver.didstart")
  /// Each of these means no screensaver is showing any more.
  static let endDistributedNotifications = ["com.apple.screensaver.willstop", "com.apple.screensaver.didstop",
                                            "com.apple.screenIsUnlocked"].map { Notification.Name($0) }
  static let endWorkspaceNotifications = [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                                          NSWorkspace.sessionDidBecomeActiveNotification]

  private var activity = ScreenSaverActivity()
  private let idleSeconds: () -> TimeInterval
  private let uptime: () -> TimeInterval
  private let onChange: (Bool) -> Void
  private var distributedTokens: [NSObjectProtocol] = []
  private var workspaceTokens: [NSObjectProtocol] = []
  private var inputCheckTimer: Timer?

  var isScreenSaverActive: Bool { activity.isActive }

  init(idleSeconds: @escaping () -> TimeInterval = ScreenSaverObserver.liveIdleSeconds,
       uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
       onChange: @escaping (Bool) -> Void) {
    self.idleSeconds = idleSeconds
    self.uptime = uptime
    self.onChange = onChange
  }

  func start() {
    guard distributedTokens.isEmpty else { return }
    let distributed = DistributedNotificationCenter.default()
    distributedTokens.append(distributed.addObserver(forName: Self.startNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.screenSaverBegan() }
    })
    for name in Self.endDistributedNotifications {
      distributedTokens.append(distributed.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.screenSaverEnded() }
      })
    }
    for name in Self.endWorkspaceNotifications {
      workspaceTokens.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated { self?.screenSaverEnded() }
      })
    }
  }

  func stop() {
    distributedTokens.forEach(DistributedNotificationCenter.default().removeObserver)
    distributedTokens.removeAll()
    workspaceTokens.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
    workspaceTokens.removeAll()
    screenSaverEnded()
  }

  func screenSaverBegan() {
    let wasActive = activity.isActive
    activity.began(at: uptime())
    guard !wasActive else { return }
    scheduleInputCheck()
    onChange(true)
  }

  func screenSaverEnded() {
    guard activity.isActive else { return }
    activity.ended()
    cancelInputCheck()
    onChange(false)
  }

  /// Run by the timer while a screensaver is showing.
  func checkForInput() {
    guard activity.endIfInputArrived(idleSeconds: idleSeconds(), uptime: uptime()) else { return }
    cancelInputCheck()
    onChange(false)
  }

  private func scheduleInputCheck() {
    let timer = Timer(timeInterval: Self.inputCheckInterval, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated { self?.checkForInput() }
    }
    timer.tolerance = Self.inputCheckInterval / 4
    RunLoop.main.add(timer, forMode: .common)
    inputCheckTimer = timer
  }

  private func cancelInputCheck() {
    inputCheckTimer?.invalidate()
    inputCheckTimer = nil
  }

  /// Seconds since the last keyboard, mouse or trackpad input.
  nonisolated static func liveIdleSeconds() -> TimeInterval {
    let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    return idle.isFinite ? idle : 0
  }
}
