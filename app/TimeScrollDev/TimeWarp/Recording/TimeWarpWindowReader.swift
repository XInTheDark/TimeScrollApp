import ApplicationServices
import Foundation

/// What Accessibility reports about one window, read with short timeouts so a hung app costs at
/// most a fraction of a second.
struct TimeWarpWindowFacts {
  let element: AXUIElement
  let title: String?
  let subrole: String?
  let hasCloseButton: Bool
  let document: String?
}

enum TimeWarpWindowReader {
  static let messagingTimeout: Float = 0.1
  static let maxWindows = 64

  static func appElement(pid: pid_t) -> AXUIElement {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, messagingTimeout)
    return app
  }

  static func focusedWindow(pid: pid_t) -> AXUIElement? {
    guard let value = attribute(appElement(pid: pid), kAXFocusedWindowAttribute),
          CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
    return (value as! AXUIElement)
  }

  static func windows(pid: pid_t) -> [AXUIElement] {
    (attribute(appElement(pid: pid), kAXWindowsAttribute) as? [AXUIElement] ?? []).prefix(maxWindows).map { $0 }
  }

  static func facts(of window: AXUIElement) -> TimeWarpWindowFacts {
    AXUIElementSetMessagingTimeout(window, messagingTimeout)
    return TimeWarpWindowFacts(element: window,
                               title: attribute(window, kAXTitleAttribute) as? String,
                               subrole: attribute(window, kAXSubroleAttribute) as? String,
                               hasCloseButton: attribute(window, kAXCloseButtonAttribute) != nil,
                               document: stringValue(attribute(window, kAXDocumentAttribute)))
  }

  static func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
    var value: CFTypeRef?
    return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
  }

  static func stringValue(_ value: CFTypeRef?) -> String? {
    guard let value else { return nil }
    if let string = value as? String { return string }
    if CFGetTypeID(value) == CFURLGetTypeID() { return (value as! URL).absoluteString }
    return nil
  }
}
