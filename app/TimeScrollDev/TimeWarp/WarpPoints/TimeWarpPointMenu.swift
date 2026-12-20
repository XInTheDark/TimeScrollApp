import AppKit

/// "Warp Points" in the menu bar: the latest few, and the window with all of them.
@MainActor
final class TimeWarpPointMenu: NSObject {
  static let shared = TimeWarpPointMenu()
  static let recentCount = 5

  /// Read in the background, so opening the menu never waits for the database.
  private var recent: [TimeWarpSavedPoint] = []
  private var isRefreshing = false

  func menuItem() -> NSMenuItem {
    refresh()
    let item = NSMenuItem(title: "Warp Points", action: nil, keyEquivalent: "")
    let menu = NSMenu()
    for point in recent {
      let entry = NSMenuItem(title: Self.title(point), action: #selector(openPoint(_:)), keyEquivalent: "")
      entry.target = self
      entry.representedObject = NSNumber(value: point.timeMs)
      menu.addItem(entry)
    }
    if !recent.isEmpty { menu.addItem(.separator()) }
    let all = NSMenuItem(title: "Show All…", action: #selector(showAll), keyEquivalent: "")
    all.target = self
    menu.addItem(all)
    item.submenu = menu
    return item
  }

  /// A long name would stretch the menu across the screen.
  static func title(_ point: TimeWarpSavedPoint) -> String {
    let title = point.title
    return title.count > 48 ? String(title.prefix(47)) + "…" : title
  }

  /// The vault locked: names are not to be shown.
  func clear() {
    recent = []
  }

  func refresh() {
    guard !isRefreshing, TimeWarpSheetModel.vaultIsOpen() else {
      if !TimeWarpSheetModel.vaultIsOpen() { clear() }
      return
    }
    isRefreshing = true
    let count = Self.recentCount
    Task {
      let points = await Task.detached(priority: .utility) { (try? DB.shared.timeWarpSavedPoints(limit: count)) ?? [] }.value
      recent = TimeWarpSheetModel.vaultIsOpen() ? points : []
      isRefreshing = false
    }
  }

  @objc private func openPoint(_ sender: NSMenuItem) {
    TimeWarpPointsWindowController.shared.present(timeMs: (sender.representedObject as? NSNumber)?.int64Value)
  }

  @objc private func showAll() {
    TimeWarpPointsWindowController.shared.present()
  }
}
