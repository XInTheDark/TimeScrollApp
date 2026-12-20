import Foundation
import Testing
@testable import TimeScroll

private final class BlockingTimeWarpStore: TimeWarpSpanStore, @unchecked Sendable {
  let entered = DispatchSemaphore(value: 0)
  let release = DispatchSemaphore(value: 0)

  func timeWarpApply(_ writes: [TimeWarpWrite]) -> [Int64?] { writes.map { _ in nil } }
  func timeWarpFlush() {}
  func timeWarpCloseAbandonedSpans() {
    entered.signal()
    _ = release.wait(timeout: .now() + 60)
  }
}

private final class IdleTimeWarpStore: TimeWarpSpanStore {
  func timeWarpApply(_ writes: [TimeWarpWrite]) -> [Int64?] { writes.map { _ in nil } }
  func timeWarpFlush() {}
  func timeWarpCloseAbandonedSpans() {}
}

struct TimeWarpRecorderShutdownTests {
  @Test @MainActor func idleShutdownCompletesImmediately() async {
    let recorder = TimeWarpRecorder(store: IdleTimeWarpStore(), isAccessibilityTrusted: { false })
    let completed = await recorder.stopForShutdown(timeout: 1.0)
    #expect(completed)
    #expect(!recorder.isRecording)
  }

  @Test @MainActor func shutdownTimesOutWithoutBlockingMainThreadWhenQueueIsStalled() async {
    let saved = PreferenceSnapshot(keys: [TimeWarpSettings.enabledKey])
    defer { saved.restore() }
    UserDefaults.standard.set(true, forKey: TimeWarpSettings.enabledKey)

    let store = BlockingTimeWarpStore()
    defer { store.release.signal() }
    let recorder = TimeWarpRecorder(store: store, isAccessibilityTrusted: { true })
    recorder.setCaptureRunning(true)

    let reachedQueue = await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: store.entered.wait(timeout: .now() + 30) == .success)
      }
    }
    #expect(reachedQueue)

    // The queue stays stalled until released below, so returning at all shows shutdown did not
    // wait for it, and `false` that it was the timeout that returned.
    let completed = await recorder.stopForShutdown(timeout: 0.15)
    #expect(!completed)

    store.release.signal()
    let settled = await recorder.stopForShutdown(timeout: 30)
    #expect(settled)
    #expect(!recorder.isRecording)
  }
}
