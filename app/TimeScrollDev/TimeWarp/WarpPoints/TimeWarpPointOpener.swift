import Foundation

/// Opens items chosen from a Warp point, leaving out what is already open if the Time Warp
/// window is set to.
enum TimeWarpPointOpener {
  static func open(_ items: [TimeWarpPlanItem]) async -> TimeWarpLauncher.Result {
    var toOpen = items
    var skipped = 0
    if TimeWarpChoicesStore().load().skipsOpenItems {
      let openNow = await Task.detached(priority: .userInitiated) { TimeWarpAlreadyOpen.read(for: items) }.value
      let already = TimeWarpAlreadyOpen.ids(of: items, openNow: openNow)
      toOpen = items.filter { !already.contains($0.id) }
      skipped = items.count - toOpen.count
    }
    var result = await TimeWarpLauncher.open(toOpen, inNewWindow: false)
    result.alreadyOpen = skipped
    return result
  }
}
