import Foundation

/// A page, file, folder or window that matched a search.
struct TimeWarpSearchHit: Identifiable, Hashable, Sendable {
  let kind: TimeWarpItemKind
  let value: String
  let title: String?
  let appBundleId: String?
  /// When it was last in front, or last seen open if it never was.
  let lastSeenMs: Int64
  /// False for a tab or window only ever open in the background, which no screen shows.
  var wasInFront = true

  var id: String { "\(kind.rawValue):\(kind == .window ? appBundleId ?? "" : ""):\(value)" }

  var planItem: TimeWarpPlanItem {
    TimeWarpPlanItem(kind: kind, value: value, title: title, appBundleId: appBundleId,
                     frontMs: 0, visits: 1, lastSeenMs: lastSeenMs, wasOpenAtEnd: false)
  }
}
