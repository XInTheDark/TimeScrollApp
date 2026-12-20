import Foundation

/// A stored Warp point, without its saved windows.
struct TimeWarpSavedPoint: Identifiable, Hashable, Sendable {
  let id: Int64
  let timeMs: Int64
  var name: String
  let appBundleId: String?
  let windowCount: Int
  /// Tabs, documents and folders across the windows.
  let itemCount: Int

  var title: String { TimeWarpPointText.title(name: name, timeMs: timeMs) }
}
