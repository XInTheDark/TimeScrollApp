import Foundation

/// One thing a result's page says with the searched words, and the screens that show it.
struct SearchMatch: Identifiable, Equatable, Sendable {
  /// The screen the line was read from.
  let id: Int64
  let line: SearchMatchedLine
  /// 1 exact phrase, 2 all words, 3 meaning only.
  let tier: Int
  private(set) var screenIds: Set<Int64>
  /// When it was last seen.
  private(set) var latestMs: Int64

  init(line: SearchMatchedLine, from screen: SnapshotMeta, tier: Int) {
    id = screen.id
    self.line = line
    self.tier = tier
    screenIds = [screen.id]
    latestMs = screen.startedAtMs
  }

  var screenCount: Int { screenIds.count }

  func shows(_ screenId: Int64) -> Bool { screenIds.contains(screenId) }

  mutating func add(_ screen: SnapshotMeta) {
    screenIds.insert(screen.id)
    latestMs = max(latestMs, screen.startedAtMs)
  }
}
