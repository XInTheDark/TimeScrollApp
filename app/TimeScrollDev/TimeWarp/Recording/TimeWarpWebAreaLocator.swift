import ApplicationServices
import Foundation

/// Reads the address of the page a window shows from its web area (Safari, Firefox). The first
/// search is breadth-first; the way to the web area is remembered per window and walked next
/// time, which takes a handful of calls instead of dozens. Walking the live tree each time means
/// a switched tab is never read from a stale element.
final class TimeWarpWebAreaLocator {
  /// Budget for the search: about 40–60 nodes in practice.
  static let deadline: TimeInterval = 0.25
  static let maxNodes = 600
  static let maxRemembered = 32

  private var remembered: [(window: AXUIElement, path: [Int])] = []

  /// Nil if no web area is found in budget (a page still loading).
  func url(in window: AXUIElement) -> String? {
    if let index = remembered.firstIndex(where: { CFEqual($0.window, window) }) {
      if let url = follow(remembered[index].path, from: window) { return url }
      remembered.remove(at: index)
    }
    guard let found = search(window) else { return nil }
    if remembered.count >= Self.maxRemembered { remembered.removeFirst() }
    remembered.append((window, found.path))
    return found.url
  }

  func forgetAll() {
    remembered.removeAll()
  }

  private func follow(_ path: [Int], from window: AXUIElement) -> String? {
    var element = window
    for index in path {
      let children = Self.children(of: element)
      guard index < children.count else { return nil }
      element = children[index]
    }
    return Self.webURL(of: element)
  }

  private func search(_ window: AXUIElement) -> (url: String, path: [Int])? {
    let end = ProcessInfo.processInfo.systemUptime + Self.deadline
    var queue: [(element: AXUIElement, path: [Int])] = [(window, [])]
    var next = 0
    while next < queue.count, next < Self.maxNodes, ProcessInfo.processInfo.systemUptime < end {
      let (element, path) = queue[next]
      next += 1
      AXUIElementSetMessagingTimeout(element, TimeWarpWindowReader.messagingTimeout)
      if TimeWarpWindowReader.attribute(element, kAXRoleAttribute) as? String == "AXWebArea" {
        return Self.webURL(of: element).map { ($0, path) }
      }
      queue += Self.children(of: element).enumerated().map { ($0.element, path + [$0.offset]) }
    }
    return nil
  }

  private static func children(of element: AXUIElement) -> [AXUIElement] {
    AXUIElementSetMessagingTimeout(element, TimeWarpWindowReader.messagingTimeout)
    return TimeWarpWindowReader.attribute(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
  }

  private static func webURL(of element: AXUIElement) -> String? {
    AXUIElementSetMessagingTimeout(element, TimeWarpWindowReader.messagingTimeout)
    guard TimeWarpWindowReader.attribute(element, kAXRoleAttribute) as? String == "AXWebArea" else { return nil }
    return TimeWarpWindowReader.stringValue(TimeWarpWindowReader.attribute(element, "AXURL"))
  }
}
