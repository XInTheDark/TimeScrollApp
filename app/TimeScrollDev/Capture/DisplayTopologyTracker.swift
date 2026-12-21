import Foundation

/// Database operations required by `DisplayTopologyTracker`.
protocol DisplayTopologyStore {
  func beginDisplayTopology(startedAtMs: Int64, displayKeys: [String]) throws -> Int64
  func insertClosedDisplayTopology(startedAtMs: Int64, endedAtMs: Int64, displayKeys: [String]) throws
  func endDisplayTopology(id: Int64, endedAtMs: Int64) throws
  @discardableResult
  func closeOrphanedDisplayTopologies(startedBeforeMs launchMs: Int64) -> Bool
}

extension DB: DisplayTopologyStore {}

/// Tracks connected-display capture intervals in SQLite (`ts_display_topology`) on a private serial
/// queue so display hot-plugs, restarts, sleep/wake, and vault-locked capture are recorded cleanly
/// without blocking capture or the main thread.
final class DisplayTopologyTracker: @unchecked Sendable {
  static let shared = DisplayTopologyTracker(store: DB.shared)

  private struct PendingClosed {
    let startedAtMs: Int64
    let endedAtMs: Int64
    let displayKeys: [String]
  }

  private static let maxPendingClosed = 64

  private let store: DisplayTopologyStore
  private let launchMs: Int64
  private let queue = DispatchQueue(label: "TimeScroll.DisplayTopologyTracker", qos: .utility)

  private var currentIntervalId: Int64?
  private var activeDisplayKeys: [String] = []
  private var pendingOpen: (startedAtMs: Int64, displayKeys: [String])?
  private var pendingClosed: [PendingClosed] = []
  private var orphanedClosed = false
  private var suspendedForSleep = false

  init(store: DisplayTopologyStore,
       launchMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    self.store = store
    self.launchMs = launchMs
  }

  func captureStarted(displayKeys: [String], atMs nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    let normalized = Array(Set(displayKeys.filter { !$0.isEmpty })).sorted()
    guard !normalized.isEmpty else { return }
    queue.async { [self] in
      suspendedForSleep = false
      beginInterval(displayKeys: normalized, atMs: nowMs)
    }
  }

  func captureStopped(atMs nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    queue.async { [self] in
      suspendedForSleep = false
      endCurrentInterval(atMs: nowMs)
      activeDisplayKeys = []
    }
  }

  func appWillTerminate(atMs nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    queue.sync {
      suspendedForSleep = false
      endCurrentInterval(atMs: nowMs)
      activeDisplayKeys = []
    }
  }

  func systemWillSleep(atMs nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    queue.async { [self] in
      guard currentIntervalId != nil || pendingOpen != nil else { return }
      endCurrentInterval(atMs: nowMs)
      suspendedForSleep = true
    }
  }

  func systemDidWake(atMs nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) {
    queue.async { [self] in
      guard suspendedForSleep else { return }
      suspendedForSleep = false
      guard !activeDisplayKeys.isEmpty else { return }
      beginInterval(displayKeys: activeDisplayKeys, atMs: nowMs)
    }
  }

  func onVaultUnlocked() {
    queue.async { [self] in
      closeOrphanedIfNeeded()
      flushPendingLockedIntervals()
    }
  }

  /// Blocks until all queued operations finish (used by deterministic unit tests).
  func waitForPendingWork() {
    queue.sync {}
  }

  // MARK: - Private (on `queue`)

  private func closeOrphanedIfNeeded() {
    guard !orphanedClosed else { return }
    orphanedClosed = store.closeOrphanedDisplayTopologies(startedBeforeMs: launchMs)
  }

  private func beginInterval(displayKeys: [String], atMs startMs: Int64) {
    closeOrphanedIfNeeded()
    if currentIntervalId != nil || pendingOpen != nil {
      endCurrentInterval(atMs: startMs)
    }
    activeDisplayKeys = displayKeys
    flushPendingLockedIntervals()
    if let id = try? store.beginDisplayTopology(startedAtMs: startMs, displayKeys: displayKeys) {
      currentIntervalId = id
      pendingOpen = nil
    } else {
      pendingOpen = (startedAtMs: startMs, displayKeys: displayKeys)
    }
  }

  private func endCurrentInterval(atMs endMs: Int64) {
    if let id = currentIntervalId {
      try? store.endDisplayTopology(id: id, endedAtMs: endMs)
      currentIntervalId = nil
      return
    }
    if let open = pendingOpen {
      pendingOpen = nil
      if pendingClosed.count >= Self.maxPendingClosed {
        pendingClosed.removeFirst()
      }
      pendingClosed.append(PendingClosed(startedAtMs: open.startedAtMs,
                                         endedAtMs: max(open.startedAtMs, endMs),
                                         displayKeys: open.displayKeys))
    }
  }

  private func flushPendingLockedIntervals() {
    if !pendingClosed.isEmpty {
      var remaining: [PendingClosed] = []
      for item in pendingClosed {
        do {
          try store.insertClosedDisplayTopology(startedAtMs: item.startedAtMs,
                                                endedAtMs: item.endedAtMs,
                                                displayKeys: item.displayKeys)
        } catch {
          remaining.append(item)
        }
      }
      pendingClosed = remaining
    }
    if currentIntervalId == nil, let open = pendingOpen {
      if let id = try? store.beginDisplayTopology(startedAtMs: open.startedAtMs, displayKeys: open.displayKeys) {
        currentIntervalId = id
        pendingOpen = nil
      }
    }
  }
}
