import Foundation

/// The one thread every AppleScript compiles and runs on: `NSAppleScript` is not safe to use from
/// several threads at once, and the recorder, restore and capture of Warp points all run scripts.
enum TimeWarpScriptThread {
  private final class Box<Value>: @unchecked Sendable {
    var value: Value?
  }

  private static let thread: TimeWarpRunLoopThread = {
    let thread = TimeWarpRunLoopThread(name: "TimeScroll.TimeWarp.AppleScript")
    thread.start()
    return thread
  }()

  /// Runs `body` there and waits. Callers are background queues; never call from the main thread.
  static func sync<Value>(_ body: @escaping () -> Value) -> Value {
    guard Thread.current !== thread else { return body() }
    let box = Box<Value>()
    let done = DispatchSemaphore(value: 0)
    thread.perform {
      box.value = body()
      done.signal()
    }
    done.wait()
    return box.value!
  }
}
