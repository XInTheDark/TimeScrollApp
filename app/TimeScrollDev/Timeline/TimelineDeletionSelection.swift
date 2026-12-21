import Foundation

/// Which row is selected once a snapshot has been deleted. Pure, so it can be tested.
enum TimelineDeletionSelection {
  /// - Parameters:
  ///   - deleted: the row that was removed, which sat at `removedAt`.
  ///   - selectedId: what was selected before the delete.
  ///   - remaining: the rows left, newest first.
  ///   - keepsToDisplay: whether the timeline is showing one of several displays.
  /// - Returns: an index into `remaining`, or -1 when nothing is left.
  static func index(afterDeleting deleted: SnapshotMeta, at removedAt: Int, selectedId: Int64?,
                    remaining: [SnapshotMeta], keepsToDisplay: Bool) -> Int {
    guard !remaining.isEmpty else { return -1 }
    // Deleted from another display's tile: what was selected stays selected.
    if let selectedId, selectedId != deleted.id, let kept = remaining.firstIndex(where: { $0.id == selectedId }) {
      return kept
    }
    let next = min(max(0, removedAt), remaining.count - 1)
    guard keepsToDisplay, deleted.captureKind == .screen, let key = deleted.displayKey else { return next }
    // The nearest frame of the same display, so the stage doesn't jump to another monitor.
    let sameDisplay = remaining.indices.filter { remaining[$0].captureKind == .screen && remaining[$0].displayKey == key }
    return sameDisplay.min { lhs, rhs in
      abs(remaining[lhs].startedAtMs - deleted.startedAtMs) < abs(remaining[rhs].startedAtMs - deleted.startedAtMs)
    } ?? next
  }
}
