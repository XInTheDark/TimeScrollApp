import AppKit
import Foundation

/// A moment another window asks the timeline to show. The timeline takes it when it appears or
/// at once if it is already open.
@MainActor
final class TimelineJumpRequest: ObservableObject {
  static let shared = TimelineJumpRequest()

  @Published var pending: SnapshotMeta?

  func show(_ snapshot: SnapshotMeta) {
    pending = snapshot
    (NSApp.delegate as? AppDelegate)?.showMainWindow()
  }
}
