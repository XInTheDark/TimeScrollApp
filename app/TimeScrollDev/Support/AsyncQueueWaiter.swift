import Foundation

/// Runs `work` asynchronously on a serial `DispatchQueue` and suspends until it finishes or
/// `timeout` elapses, without blocking the caller's thread (such as `@MainActor` during quit).
enum AsyncQueueWaiter {
  private final class OnceState: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    func claim() -> Bool {
      lock.lock()
      defer { lock.unlock() }
      guard !resumed else { return false }
      resumed = true
      return true
    }
  }

  static func run(on queue: DispatchQueue, timeout: TimeInterval, work: @escaping @Sendable () -> Void) async -> Bool {
    await withCheckedContinuation { continuation in
      let once = OnceState()
      queue.async {
        work()
        if once.claim() { continuation.resume(returning: true) }
      }
      DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + max(0, timeout)) {
        if once.claim() { continuation.resume(returning: false) }
      }
    }
  }
}
