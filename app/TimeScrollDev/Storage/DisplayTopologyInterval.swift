import Foundation

/// A contiguous capture interval recording which displays were connected and captured together.
/// Used by timeline and MCP moment resolution so unplugged monitors disappear immediately at
/// disconnect time rather than lingering until the next recording break.
struct DisplayTopologyInterval: Equatable, Sendable {
  let id: Int64
  let startedAtMs: Int64
  /// Nil while this capture interval is still open (currently recording).
  let endedAtMs: Int64?
  let displayKeys: Set<String>

  func contains(_ timeMs: Int64, toleranceMs: Int64 = 0) -> Bool {
    guard timeMs >= startedAtMs - toleranceMs else { return false }
    if let endedAtMs {
      return timeMs <= endedAtMs + toleranceMs
    }
    return true
  }
}
