import CoreGraphics

/// Pure window-frame arithmetic for saving and restoring workspaces.
enum TimeWarpWindowGeometry {
  /// Two reports of one window can differ by a few points.
  static func isSame(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 4) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
      && abs(a.maxX - b.maxX) <= tolerance && abs(a.maxY - b.maxY) <= tolerance
  }

  /// Where to put a window saved at `saved` on `savedDisplay`, given the displays now (main first).
  /// The same display keeps the same spot on it; otherwise the spot is scaled onto the main one.
  /// Either way it is kept inside the part of the display windows can occupy (`usable`, by display
  /// UUID), so a window scaled from another display does not land under the menu bar or the Dock.
  static func placement(saved: CGRect, savedDisplay: TimeWarpDisplay?, displays: [TimeWarpDisplay],
                        usable: [String: CGRect] = [:]) -> CGRect {
    guard let main = displays.first else { return saved }
    func room(on display: TimeWarpDisplay) -> CGRect {
      guard let area = usable[display.uuid], area.width > 0, area.height > 0 else { return display.frame }
      return area
    }
    if let savedDisplay, let now = displays.first(where: { $0.uuid == savedDisplay.uuid }) {
      return clamp(saved.offsetBy(dx: now.frame.minX - savedDisplay.frame.minX, dy: now.frame.minY - savedDisplay.frame.minY),
                   to: room(on: now))
    }
    let from = savedDisplay?.frame ?? main.frame
    guard from.width > 0, from.height > 0 else { return clamp(saved, to: room(on: main)) }
    let origin = CGPoint(x: main.frame.minX + (saved.minX - from.minX) * main.frame.width / from.width,
                         y: main.frame.minY + (saved.minY - from.minY) * main.frame.height / from.height)
    return clamp(CGRect(origin: origin, size: saved.size), to: room(on: main))
  }

  /// Shrinks and moves `rect` as little as needed to lie inside `bounds`.
  static func clamp(_ rect: CGRect, to bounds: CGRect) -> CGRect {
    let width = min(rect.width, bounds.width), height = min(rect.height, bounds.height)
    return CGRect(x: min(max(rect.minX, bounds.minX), bounds.maxX - width),
                  y: min(max(rect.minY, bounds.minY), bounds.maxY - height), width: width, height: height)
  }
}
