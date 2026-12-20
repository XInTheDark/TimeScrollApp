import AppKit
import Foundation

/// Reads what is in front or open and hands it to the tracker.
extension TimeWarpRecorder {
  /// `changedAtMs` is when what this read finds came to the front; reads happen a moment later.
  func readFront(changedAtMs: Int64? = nil) {
    guard running, isCurrent else { return }
    let now = Self.nowMs()
    guard presence.canRecord() else { return apply(tracker.pauseFront(endMs: presentEndMs())) }
    if let away = presence.awaySeconds() {
      isAway = true
      return apply(tracker.pauseFront(endMs: now - Int64(away * 1000)))
    }
    isAway = false
    lastReadAt = ProcessInfo.processInfo.systemUptime
    lastReadMs = now
    let changed = min(changedAtMs ?? now, now)
    // After this read's changes, so a span that just changed is not continued as well.
    defer {
      apply(tracker.rollOver(nowMs: now, frontEndMs: now))
      scheduleAwayCheck()
    }
    guard let app = frontApp() else { return apply(tracker.pauseFront(endMs: changed)) }
    let observation = frontReader.read(app, excluded: TimeWarpSettings.excludedBundleIds())
    if observation.isBlocked { return apply(tracker.pauseFront(endMs: changed)) }
    apply(tracker.observeFront(appBundleId: app.bundleId, item: observation.item, nowMs: changed, endMs: changed))
    retryIfLoading(app, item: observation.item, changedAtMs: changed)
    if recordsOpenItems { readOpenItems(bundleId: app.bundleId, force: false) }
  }

  private func frontApp() -> TimeWarpFrontApp? {
    let pid = AppActivityTracker.shared.currentProcessIdentifier
    guard pid > 0, pid != ProcessInfo.processInfo.processIdentifier,
          let running = NSRunningApplication(processIdentifier: pid), let bundleId = running.bundleIdentifier else { return nil }
    return TimeWarpFrontApp(pid: pid, bundleId: bundleId, name: running.localizedName,
                            isRegular: running.activationPolicy == .regular)
  }

  /// A page still loading has no address yet; look once more shortly.
  private func retryIfLoading(_ app: TimeWarpFrontApp, item: TimeWarpItem?, changedAtMs: Int64) {
    guard item == nil, TimeWarpBrowserCatalog.browser(forBundleId: app.bundleId) != nil, !loadRetryUsed else { return }
    loadRetryUsed = true
    queue.asyncAfter(deadline: .now() + Self.loadRetryDelay) { [weak self] in self?.readFront(changedAtMs: changedAtMs) }
  }

  func readOpenItems(bundleId: String, force: Bool) {
    guard running, isCurrent, presence.canRecord(),
          let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleId).first,
          app.activationPolicy == .regular, bundleId != Bundle.main.bundleIdentifier else { return }
    let now = ProcessInfo.processInfo.systemUptime
    let gap = force ? Self.openItemsMinimumGap : Self.openItemsInterval
    if let last = lastOpenReadAt[bundleId], now - last < gap { return }
    lastOpenReadAt[bundleId] = now
    let front = TimeWarpFrontApp(pid: app.processIdentifier, bundleId: bundleId, name: app.localizedName)
    guard let items = openReader.read(front, excluded: TimeWarpSettings.excludedBundleIds(),
                                      appleEventsAllowed: isAppleEventsAllowed(bundleId)),
          isCurrent else { return }
    apply(tracker.replaceOpenItems(appBundleId: bundleId, items: items, nowMs: Self.nowMs()))
  }

  func readAllOpenItems() {
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
      guard isCurrent else { return }
      if let bundleId = app.bundleIdentifier { readOpenItems(bundleId: bundleId, force: true) }
    }
  }

  func isAppleEventsAllowed(_ bundleId: String) -> Bool {
    guard TimeWarpAppleEvents.supportedBundleIds.contains(bundleId) else { return false }
    if let known = appleEventsAllowed[bundleId] { return known }
    let allowed = TimeWarpAppleEvents.permission(bundleId: bundleId, askUser: false) == .allowed
    appleEventsAllowed[bundleId] = allowed
    return allowed
  }

  // MARK: Leaving

  /// One pending look while something is in front; it re-arms itself for as long as the user stays.
  func scheduleAwayCheck() {
    guard awayTimer == nil, tracker.start(of: .frontApp) != nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now() + presence.secondsUntilAwayCheck(), leeway: .seconds(30))
    timer.setEventHandler { [weak self] in self?.checkAway() }
    timer.resume()
    awayTimer = timer
  }

  func cancelAwayCheck() {
    awayTimer?.cancel()
    awayTimer = nil
  }

  private func checkAway() {
    awayTimer = nil
    guard running, tracker.start(of: .frontApp) != nil else { return }
    guard let away = presence.awaySeconds() else { return scheduleAwayCheck() }
    isAway = true
    apply(tracker.pauseFront(endMs: Self.nowMs() - Int64(away * 1000)))
  }

  // MARK: Writing and time

  func apply(_ actions: [TimeWarpSpanTracker.Action]) {
    TimeWarpSpanWriter.apply(actions, to: &tracker, store: store)
  }

  static func nowMs() -> Int64 {
    Int64(Date().timeIntervalSince1970 * 1000)
  }

  static func wallMs(uptime: TimeInterval) -> Int64 {
    nowMs() - Int64(max(0, ProcessInfo.processInfo.systemUptime - uptime) * 1000)
  }

  /// Now, or the last input if the user has left.
  func presentEndMs() -> Int64 {
    Self.nowMs() - Int64((presence.awaySeconds() ?? 0) * 1000)
  }
}
