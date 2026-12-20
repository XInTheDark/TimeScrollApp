import Foundation

/// Turns bursts of focus events into single reads on one reused timer, so an app firing thousands
/// of notifications costs no more than a few. Used from the recorder's queue.
final class TimeWarpReadScheduler {
  private var debounce = TimeWarpDebounce()
  private let timer: DispatchSourceTimer
  private var isArmed = false

  /// `read` gets the uptime at which what it will find came to the front.
  init(queue: DispatchQueue, read: @escaping (TimeInterval) -> Void) {
    timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .distantFuture)
    timer.setEventHandler { [weak self] in
      guard let self else { return }
      self.isArmed = false
      let changedAt = self.debounce.changeTime
      if self.debounce.fire(at: ProcessInfo.processInfo.systemUptime), let changedAt {
        read(changedAt)
      } else {
        self.arm()
      }
    }
    timer.resume()
  }

  deinit {
    timer.cancel()
  }

  func note(marksChange: Bool = true) {
    debounce.note(at: ProcessInfo.processInfo.systemUptime, marksChange: marksChange)
    // Later events only push the due time back; the timer re-arms for it when it fires.
    if !isArmed { arm() }
  }

  private func arm() {
    guard let due = debounce.dueTime else { return }
    isArmed = true
    timer.schedule(deadline: .now() + max(0, due - ProcessInfo.processInfo.systemUptime), leeway: .milliseconds(50))
  }
}
