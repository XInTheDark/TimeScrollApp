import Foundation

/// The screen as it was when a Warp point was made: capture already has the picture, so none is
/// stored with the point.
enum TimeWarpPointSnapshot {
  /// Capture keeps only changes, so the last frame can be a while older and still current.
  static let lookBackMs: Int64 = 10 * 60_000

  static func at(_ timeMs: Int64) -> SnapshotMeta? {
    SearchService().latestMetas(limit: 1, startMs: timeMs - lookBackMs, endMs: timeMs, captureKinds: [.screen]).first
  }
}
