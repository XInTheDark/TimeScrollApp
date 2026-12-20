import CoreGraphics
import Foundation

/// Every window as it was when a Warp point was made, front to back.
struct TimeWarpWorkspace: Codable, Equatable, Sendable {
  /// A page, document or folder shown in a window.
  struct Item: Codable, Equatable, Hashable, Sendable {
    let kind: TimeWarpItemKind
    let value: String
    let title: String?
  }

  struct Window: Codable, Equatable, Identifiable, Sendable {
    /// Position front to back, 0 first.
    var id: Int
    let appBundleId: String
    let appName: String?
    /// The window's title; nil where titles aren't kept (terminals) or there is none.
    let title: String?
    /// A browser's tabs in order; otherwise the window's document or folder, if any.
    var items: [Item]
    var activeIndex: Int = 0
    /// Global coordinates with a top-left origin, as Accessibility uses.
    let frame: CGRect
    var display: TimeWarpDisplay?
    var isFullScreen = false

    var activeItem: Item? { items.indices.contains(activeIndex) ? items[activeIndex] : items.first }
  }

  var windows: [Window]
  /// The displays at the time, for drawing the layout.
  var displays: [TimeWarpDisplay] = []

  var itemCount: Int { windows.reduce(0) { $0 + $1.items.count } }

  static let empty = TimeWarpWorkspace(windows: [])
}
