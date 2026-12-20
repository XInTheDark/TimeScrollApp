import Foundation

/// Decides when the ingest queue drains: only while ingest is on (vault unlocked), one drain at a
/// time, and once more when a record arrives during a drain. Nothing runs while the queue is empty.
final class IngestDrainGate: @unchecked Sendable {
  private let lock = NSLock()
  private var enabled = false
  private var draining = false
  private var requestedDuringDrain = false

  var isEnabled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return enabled
  }

  /// Turns ingest on. True when the caller should start a drain.
  func enable() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    enabled = true
    return claimDrainLocked()
  }

  /// Turns ingest off. A running drain stops before its next record.
  func disable() {
    lock.lock()
    enabled = false
    lock.unlock()
  }

  /// Records may be waiting. True when the caller should start a drain.
  func request() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard enabled else { return false }
    return claimDrainLocked()
  }

  /// The drain found nothing more to do. True when it should look once more, because a request
  /// arrived meanwhile; otherwise the drain is over.
  func finishPass() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if requestedDuringDrain && enabled {
      requestedDuringDrain = false
      return true
    }
    draining = false
    requestedDuringDrain = false
    return false
  }

  private func claimDrainLocked() -> Bool {
    if draining {
      requestedDuringDrain = true
      return false
    }
    draining = true
    return true
  }
}
