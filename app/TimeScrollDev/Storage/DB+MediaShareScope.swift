import Foundation

/// Rows share a media file only within one HEVC segment, about a minute. `path` has no index, so a
/// lookup by path is scoped to rows near a capture known to use the file: it then stays on the
/// time index instead of scanning the whole table once per file.
extension DB {
  /// How far from a capture that uses a file another row using the same file can be.
  static let mediaShareWindowMs: Int64 = 5 * 60_000

  /// `started_at_ms` bounds of the rows that can share media with captures in `[fromMs, throughMs]`.
  static func mediaShareBounds(fromMs: Int64, throughMs: Int64) -> ClosedRange<Int64> {
    (fromMs - mediaShareWindowMs)...(throughMs + mediaShareWindowMs)
  }
}
