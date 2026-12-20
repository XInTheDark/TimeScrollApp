import ApplicationServices
import Foundation

/// Reads and moves a window through Accessibility.
enum TimeWarpAXWindow {
  static func frame(_ window: AXUIElement) -> CGRect? {
    guard let position = TimeWarpWindowReader.attribute(window, kAXPositionAttribute),
          let size = TimeWarpWindowReader.attribute(window, kAXSizeAttribute) else { return nil }
    var origin = CGPoint.zero, extent = CGSize.zero
    // An app can answer with anything; only an AXValue may be read as one.
    guard CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID(),
          AXValueGetValue(position as! AXValue, .cgPoint, &origin),
          AXValueGetValue(size as! AXValue, .cgSize, &extent), extent.width > 0, extent.height > 0 else { return nil }
    return CGRect(origin: origin, size: extent)
  }

  static func move(_ window: AXUIElement, to frame: CGRect) {
    var origin = frame.origin, size = frame.size
    func set(_ name: String, _ value: AXValue?) {
      if let value { AXUIElementSetAttributeValue(window, name as CFString, value) }
    }
    // Position, size, position: apps clamp a size to the screen the window is still on.
    set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
    set(kAXSizeAttribute, AXValueCreate(.cgSize, &size))
    set(kAXPositionAttribute, AXValueCreate(.cgPoint, &origin))
  }

  static func raise(_ window: AXUIElement) {
    if flag(window, kAXMinimizedAttribute) {
      AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
    }
    AXUIElementPerformAction(window, kAXRaiseAction as CFString)
  }

  static func isMinimized(_ window: AXUIElement) -> Bool { flag(window, kAXMinimizedAttribute) }
  static func isFullScreen(_ window: AXUIElement) -> Bool { flag(window, "AXFullScreen") }

  /// An ordinary window, not a dialog, panel or sheet.
  static func isStandard(_ window: AXUIElement) -> Bool {
    TimeWarpWindowReader.attribute(window, kAXSubroleAttribute) as? String == kAXStandardWindowSubrole
  }

  private static func flag(_ window: AXUIElement, _ name: String) -> Bool {
    TimeWarpWindowReader.attribute(window, name) as? Bool ?? false
  }
}
