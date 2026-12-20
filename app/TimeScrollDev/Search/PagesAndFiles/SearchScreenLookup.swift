import Foundation

/// The screen to show for a page, file or window known from Time Warp.
enum SearchScreenLookup {
  /// The first frame once it was in front, else the one before.
  static func screen(for hit: TimeWarpSearchHit) -> SnapshotMeta? {
    let search = SearchService()
    let apps = hit.appBundleId.map { [$0] }
    let after = search.latestMetas(limit: 50, appBundleIds: apps, startMs: hit.lastSeenMs, endMs: hit.lastSeenMs + 30_000,
                                   captureKinds: [.screen])
    return after.last
      ?? search.latestMetas(limit: 1, appBundleIds: apps, endMs: hit.lastSeenMs, captureKinds: [.screen]).first
      ?? TimeWarpPointSnapshot.at(hit.lastSeenMs)
  }
}
