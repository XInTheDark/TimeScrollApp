import AppKit

/// The part of each display a window may occupy: below the menu bar and clear of the Dock. Keyed
/// by display UUID, in global coordinates with a top-left origin, like `TimeWarpDisplay`.
enum TimeWarpUsableFrames {
  @MainActor
  static func current() -> [String: CGRect] {
    // AppKit measures up from the bottom of the display holding the menu bar.
    guard let primaryHeight = NSScreen.screens.first?.frame.height else { return [:] }
    var frames: [String: CGRect] = [:]
    for screen in NSScreen.screens {
      guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { continue }
      let id = CGDirectDisplayID(number.uint32Value)
      let uuid = CGDisplayCreateUUIDFromDisplayID(id).map { CFUUIDCreateString(nil, $0.takeRetainedValue()) as String }
      frames[uuid ?? String(id)] = topLeft(screen.visibleFrame, primaryHeight: primaryHeight)
    }
    return frames
  }

  /// A bottom-left-origin rectangle in top-left-origin coordinates.
  static func topLeft(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
  }
}
