import AppKit
import ApplicationServices
import Foundation

/// Records Time Warp context while it is on and screen capture runs. Everything happens on one
/// utility queue, separate from capture: a failure here only loses context. Reads are driven by
/// events (see `TimeWarpFocusObserver`), with two cheap backstops: a re-read when capture saves a
/// snapshot and the last read is over 30 s old (navigation that fired no notification), and a look
/// every few minutes whether the user has left. Spans are written when they start and get their end
/// when they close; after a crash, the one in progress keeps no time.
///
/// This file is the lifecycle; the `+Events`, `+Reading` and `+WarpPoints` files do the work.
final class TimeWarpRecorder: @unchecked Sendable {
  static let shared = TimeWarpRecorder()

  static let reconcileAfter: TimeInterval = 30
  /// Open items of an app are read on activation and deactivation, and at most this often otherwise.
  static let openItemsInterval: TimeInterval = 5 * 60
  static let openItemsMinimumGap: TimeInterval = 10
  static let loadRetryDelay: TimeInterval = 1

  let queue = DispatchQueue(label: "TimeScroll.TimeWarp.Recorder", qos: .utility)
  let store: TimeWarpSpanStore
  private let isAccessibilityTrusted: () -> Bool

  // State below is touched only on `queue`.
  var tracker = TimeWarpSpanTracker()
  let frontReader = TimeWarpFrontReader()
  let openReader = TimeWarpOpenItemsReader()
  var presence: TimeWarpPresence
  var scheduler: TimeWarpReadScheduler?
  var awayTimer: DispatchSourceTimer?
  /// The front spans were ended because the user left; the next sign of them reads again.
  var isAway = false
  var running = false
  var lastReadAt: TimeInterval = 0
  var lastReadMs: Int64 = 0
  var lastOpenReadAt: [String: TimeInterval] = [:]
  /// One retry per burst of events: a page that never gets an address must not be read forever.
  var loadRetryUsed = false
  var recordsOpenItems = false
  var appleEventsAllowed: [String: Bool] = [:]

  // Main thread only.
  private var observer: TimeWarpFocusObserver?
  private var captureRunning = false
  private var settingsToken: NSObjectProtocol?
  private var accessibilityToken: NSObjectProtocol?

  init(store: TimeWarpSpanStore = TimeWarpDeferredStore(),
       isAccessibilityTrusted: @escaping () -> Bool = { AXIsProcessTrusted() },
       system: TimeWarpSystemState = .live) {
    self.store = store
    self.isAccessibilityTrusted = isAccessibilityTrusted
    presence = TimeWarpPresence(system: system)
  }

  // MARK: Lifecycle (main thread)

  /// Screen capture started or stopped.
  func setCaptureRunning(_ isRunning: Bool) {
    dispatchPrecondition(condition: .onQueue(.main))
    captureRunning = isRunning
    if settingsToken == nil {
      settingsToken = NotificationCenter.default.addObserver(forName: TimeWarpSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
        self?.refresh()
      }
      // Posted when any app's Accessibility permission changes; the new state is readable shortly after.
      accessibilityToken = DistributedNotificationCenter.default().addObserver(
        forName: Notification.Name("com.apple.accessibility.api"), object: nil, queue: .main) { [weak self] _ in
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self?.refresh() }
      }
    }
    refresh()
  }

  /// Starts or stops recording to match the settings, capture and the Accessibility grant.
  func refresh() {
    dispatchPrecondition(condition: .onQueue(.main))
    let shouldRun = captureRunning && TimeWarpSettings.isEnabled() && isAccessibilityTrusted()
    if shouldRun {
      if observer == nil {
        let generation = advanceGeneration()
        let made = TimeWarpFocusObserver { [weak self] event in self?.handle(event) }
        observer = made
        queue.async { self.begin(generation: generation) }
        made.start()
      } else {
        queue.async { self.applySettings() }
      }
    } else if let observer {
      observer.stop()
      self.observer = nil
      _ = advanceGeneration()
      queue.async { self.end() }
    }
  }

  /// Ends every span before the app quits without blocking the main thread. If an Apple Event
  /// read is stalled on an unresponsive app, this stops scanning further apps and gives up after
  /// `timeout` so quit never hangs; abandoned spans are closed on the next launch.
  @MainActor
  @discardableResult
  func stopForShutdown(timeout: TimeInterval = 1.5) async -> Bool {
    observer?.stop()
    observer = nil
    _ = advanceGeneration()
    return await AsyncQueueWaiter.run(on: queue, timeout: timeout) {
      self.end()
    }
  }

  /// The vault was unlocked: write what was kept while it was locked.
  func databaseBecameAvailable() {
    queue.async { self.store.timeWarpFlush() }
  }

  /// Whether Warp points can be added now. Readable from any thread without waiting for a read.
  var isRecording: Bool {
    runningLock.lock()
    defer { runningLock.unlock() }
    return runningFlag
  }

  private let runningLock = NSLock()
  private var runningFlag = false
  private var lifecycleGeneration: UInt64 = 0
  private var activeGeneration: UInt64 = 0

  private func setRunningFlag(_ value: Bool) {
    runningLock.lock()
    runningFlag = value
    runningLock.unlock()
  }

  private func advanceGeneration() -> UInt64 {
    runningLock.lock()
    defer { runningLock.unlock() }
    lifecycleGeneration &+= 1
    return lifecycleGeneration
  }

  private func isGenerationCurrent(_ generation: UInt64) -> Bool {
    runningLock.lock()
    defer { runningLock.unlock() }
    return lifecycleGeneration == generation
  }

  /// False once a stop or restart has been asked for, so long reads give up early.
  var isCurrent: Bool { isGenerationCurrent(activeGeneration) }

  // MARK: Start and stop (queue)

  private func begin(generation: UInt64) {
    guard !running, isGenerationCurrent(generation) else { return }
    activeGeneration = generation
    running = true
    setRunningFlag(true)
    presence.resume()
    isAway = false
    scheduler = TimeWarpReadScheduler(queue: queue) { [weak self] changedAt in
      self?.readFront(changedAtMs: Self.wallMs(uptime: changedAt))
    }
    store.timeWarpCloseAbandonedSpans()
    guard isCurrent else { return }
    applySettings()
    guard isCurrent else { return }
    readFront()
  }

  private func end() {
    guard running else { return }
    apply(tracker.stopAll(endMs: presentEndMs()))
    running = false
    setRunningFlag(false)
    recordsOpenItems = false
    scheduler = nil
    cancelAwayCheck()
    lastOpenReadAt.removeAll()
    frontReader.iTermFolder = nil
    frontReader.forgetWindows()
    openReader.forgetWindows()
  }

  private func applySettings() {
    guard running, isCurrent else { return }
    let recordsOpen = TimeWarpSettings.recordsOpenItems()
    appleEventsAllowed.removeAll()
    if recordsOpen != recordsOpenItems {
      recordsOpenItems = recordsOpen
      if recordsOpen {
        readAllOpenItems()
      } else {
        for slot in tracker.openItemSlots {
          if case let .open(app, _) = slot { apply(tracker.closeOpenItems(appBundleId: app, endMs: Self.nowMs())) }
        }
      }
    }
    frontReader.iTermFolder = recordsOpen ? { [weak self] pid in
      guard let self, self.isAppleEventsAllowed(TimeWarpBrowserCatalog.iTermBundleId) else { return nil }
      return self.openReader.iTermFolder(pid: pid)
    } : nil
  }
}
