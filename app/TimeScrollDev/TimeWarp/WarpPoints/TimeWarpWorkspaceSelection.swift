import Foundation

/// Which parts of a saved workspace to bring back. Everything starts checked. Pure.
struct TimeWarpWorkspaceSelection: Equatable {
  struct Key: Hashable {
    let window: Int
    /// The item's index, or -1 for a window without items.
    let item: Int
  }

  private var unchecked: Set<Key> = []

  static func keys(_ window: TimeWarpWorkspace.Window) -> [Key] {
    guard !window.items.isEmpty else { return [Key(window: window.id, item: -1)] }
    return window.items.indices.map { Key(window: window.id, item: $0) }
  }

  func isChecked(_ key: Key) -> Bool { !unchecked.contains(key) }

  mutating func set(_ key: Key, checked: Bool) {
    if checked { unchecked.remove(key) } else { unchecked.insert(key) }
  }

  /// Windows with anything checked, each holding only its checked items.
  func windows(_ workspace: TimeWarpWorkspace) -> [TimeWarpWorkspace.Window] {
    workspace.windows.compactMap { window in
      guard Self.keys(window).contains(where: isChecked) else { return nil }
      let kept = window.items.indices.filter { isChecked(Key(window: window.id, item: $0)) }
      var result = window
      result.items = kept.map { window.items[$0] }
      result.activeIndex = kept.firstIndex(of: window.activeIndex) ?? 0
      return result
    }
  }

  /// What "Open" opens: each checked item, and for a window without any, its app or titled window.
  func openItems(_ workspace: TimeWarpWorkspace) -> [TimeWarpPlanItem] {
    var seen = Set<String>()
    return windows(workspace).flatMap { window -> [TimeWarpPlanItem] in
      guard window.items.isEmpty else { return window.items.map { TimeWarpPlanItem($0, appBundleId: window.appBundleId) } }
      let title = window.title
      return [TimeWarpPlanItem(kind: title == nil ? .app : .window, value: title ?? window.appBundleId, title: nil,
                               appBundleId: window.appBundleId, frontMs: 0, visits: 1, lastSeenMs: 0, wasOpenAtEnd: false)]
    }.filter { seen.insert($0.id).inserted }
  }
}
