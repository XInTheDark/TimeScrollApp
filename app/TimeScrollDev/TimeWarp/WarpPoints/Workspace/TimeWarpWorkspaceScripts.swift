import CoreGraphics
import Foundation

/// One window as Apple Events report it: what Accessibility can't see, such as every tab.
struct TimeWarpScriptedWindow: Equatable, Sendable {
  let frame: CGRect
  let name: String
  let activeIndex: Int
  let urls: [String?]
  let titles: [String?]
}

/// The scripts that list windows for a Warp point. Each returns, per window, its four bounds, the
/// active tab (from 1), its name, the addresses and the titles.
enum TimeWarpWorkspaceScripts {
  static let chromium = """
  set out to {}
  repeat with w in windows
    try
      if mode of w is "normal" then
        set b to bounds of w
        set end of out to {item 1 of b, item 2 of b, item 3 of b, item 4 of b, active tab index of w, name of w, URL of tabs of w, title of tabs of w}
      end if
    end try
  end repeat
  return out
  """

  /// Safari doesn't say which windows are private; the caller keeps only those it knows are normal.
  static let safari = """
  set out to {}
  repeat with w in windows
    try
      set b to bounds of w
      set end of out to {item 1 of b, item 2 of b, item 3 of b, item 4 of b, index of current tab of w, name of w, URL of tabs of w, name of tabs of w}
    end try
  end repeat
  return out
  """

  static let finder = """
  set out to {}
  repeat with w in Finder windows
    try
      set b to bounds of w
      set end of out to {item 1 of b, item 2 of b, item 3 of b, item 4 of b, 1, name of w, {URL of (target of w)}, {name of w}}
    end try
  end repeat
  return out
  """

  static func parse(_ result: NSAppleEventDescriptor) -> [TimeWarpScriptedWindow] {
    TimeWarpAppleEvents.list(result).compactMap { window in
      let fields = TimeWarpAppleEvents.list(window)
      guard fields.count == 8 else { return nil }
      let edges = fields.prefix(4).map { CGFloat($0.int32Value) }
      return TimeWarpScriptedWindow(
        frame: CGRect(x: edges[0], y: edges[1], width: edges[2] - edges[0], height: edges[3] - edges[1]),
        name: fields[5].stringValue ?? "", activeIndex: max(0, Int(fields[4].int32Value) - 1),
        urls: TimeWarpAppleEvents.strings(fields[6]), titles: TimeWarpAppleEvents.strings(fields[7]))
    }
  }

  /// The scripted windows that can't be a private one. A scripted window at the place of a private
  /// window may be that window, so it is left out, and a normal window sharing the place keeps only
  /// the page it shows. A private window whose place is unknown (nil) rules out them all.
  static func excluding(windowsAt privateFrames: [CGRect?], from windows: [TimeWarpScriptedWindow]) -> [TimeWarpScriptedWindow] {
    guard !privateFrames.isEmpty else { return windows }
    guard !privateFrames.contains(where: { $0 == nil }) else { return [] }
    return windows.filter { window in
      !privateFrames.contains { $0.map { TimeWarpWindowGeometry.isSame($0, window.frame) } ?? true }
    }
  }

  /// Which scripted window is the one at `frame` titled `title`. Windows stacked at the same
  /// place are told apart by name; `taken` ones are skipped.
  static func match(frame: CGRect, title: String?, in windows: [TimeWarpScriptedWindow], taken: Set<Int>) -> Int? {
    let near = windows.indices.filter { !taken.contains($0) && TimeWarpWindowGeometry.isSame(windows[$0].frame, frame) }
    guard let title, !title.isEmpty else { return near.first }
    return near.first { !windows[$0].name.isEmpty && title.hasPrefix(windows[$0].name) } ?? (near.count == 1 ? near[0] : nil)
  }
}
