import Foundation

/// One change to the Time Warp records. Ids below zero are provisional: given to records made while
/// the database couldn't be written, and mapped to real ids when they are replayed.
enum TimeWarpWrite: Codable, Equatable, Sendable {
  /// Starts a span still in progress.
  case open(TimeWarpSpanStart)
  /// A finished span or a single moment. `id` is the provisional id later changes use, or 0.
  case record(TimeWarpSpanStart, endMs: Int64, id: Int64)
  case close(ids: [Int64], endMs: Int64)
  case retitle(id: Int64, title: String)
  /// The windows saved with a Warp point.
  case workspace(id: Int64, windows: Int, items: Int, data: Data)
  case rename(id: Int64, note: String)
  /// Removes a Warp point and its saved windows.
  case delete(id: Int64)
}
