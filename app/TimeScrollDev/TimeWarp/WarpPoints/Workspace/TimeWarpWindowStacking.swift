import CoreGraphics
import Foundation

/// Which on-screen window is above which. Owners and bounds need no Screen Recording permission.
struct TimeWarpWindowStacking {
  /// Front to back.
  let windows: [(pid: pid_t, frame: CGRect)]

  static func current() -> TimeWarpWindowStacking {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return TimeWarpWindowStacking(windows: list.compactMap { info in
      guard info[kCGWindowLayer as String] as? Int == 0, let pid = info[kCGWindowOwnerPID as String] as? pid_t,
            let bounds = info[kCGWindowBounds as String] as? NSDictionary,
            let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
      return (pid, frame)
    })
  }

  /// Smaller is closer to the front; windows not on screen go last.
  func depth(pid: pid_t, frame: CGRect) -> Int {
    windows.firstIndex { $0.pid == pid && TimeWarpWindowGeometry.isSame($0.frame, frame) } ?? Int.max
  }
}
