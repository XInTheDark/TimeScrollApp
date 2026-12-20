import Foundation

/// What each focus event does. Everything here only schedules or ends; reading is in `+Reading`.
extension TimeWarpRecorder {
  func handle(_ event: TimeWarpFocusEvent) {
    queue.async {
      guard self.running else { return }
      switch event {
      case let .appActivated(_, bundleId), let .appDeactivated(_, bundleId):
        self.scheduleRead()
        if self.recordsOpenItems { self.readOpenItems(bundleId: bundleId, force: true) }
      case let .appTerminated(bundleId):
        self.apply(self.tracker.closeOpenItems(appBundleId: bundleId, endMs: Self.nowMs()))
        self.lastOpenReadAt[bundleId] = nil
        self.scheduleRead()
      case .windowChanged:
        self.scheduleRead()
      case .contentChanged:
        self.scheduleRead(marksChange: false)
      case .screenUnavailable:
        self.suspend()
      case .screenAvailable:
        self.resume()
      }
    }
  }

  /// The excluded apps changed: their spans end now.
  func exclusionsChanged() {
    queue.async {
      guard self.running else { return }
      self.apply(self.tracker.closeApps(TimeWarpSettings.excludedBundleIds(), endMs: Self.nowMs()))
    }
  }

  /// Capture saved a snapshot taken at `atMs`; a cheap moment to catch up on missed changes.
  func snapshotCaptured(atMs: Int64) {
    queue.async {
      guard self.running else { return }
      guard self.isAway || ProcessInfo.processInfo.systemUptime - self.lastReadAt > Self.reconcileAfter else { return }
      // The snapshot shows what changed, but never date it before what was already read.
      self.readFront(changedAtMs: max(atMs, self.lastReadMs))
    }
  }

  private func scheduleRead(marksChange: Bool = true) {
    loadRetryUsed = false
    scheduler?.note(marksChange: marksChange)
  }

  private func suspend() {
    // Open items end too: a span must not stretch across a sleep longer than the span limit.
    apply(tracker.stopAll(endMs: presentEndMs()))
    presence.suspend()
    cancelAwayCheck()
    lastOpenReadAt.removeAll()
  }

  private func resume() {
    presence.resume()
    // The read checks again, a moment later: at the lock screen it records nothing, and right
    // after unlocking the session may not report itself unlocked yet.
    scheduleRead()
    if recordsOpenItems, presence.canRecord() { readAllOpenItems() }
  }
}
