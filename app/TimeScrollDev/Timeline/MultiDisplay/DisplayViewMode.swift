import Foundation

/// How the snapshot stage presents multi-display recordings.
enum DisplayViewMode: Equatable, Hashable, Sendable {
  case single(String)
  case all
}

/// One display's resolved snapshot at a given moment on the timeline.
struct ResolvedDisplayFrame: Identifiable, Equatable, Sendable {
  let display: DisplayInfo
  let label: String
  let shortcutNumber: Int
  let meta: SnapshotMeta
  /// Index into `TimelineModel.metas`, or `nil` when resolved from a carry-in snapshot older than the loaded page.
  let metaIndex: Int?
  let isSelected: Bool

  var id: String { display.key }
}
