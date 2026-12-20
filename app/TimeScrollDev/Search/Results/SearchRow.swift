import Foundation

/// One search result: a page, file or window with every screen of it that matched, or, where no
/// page is known, the screens that show the same match. A tab or window known only by name has none.
struct SearchRow: Identifiable, Equatable, Sendable {
  /// A stretch of screens with no long break between them.
  struct Visit: Equatable, Sendable {
    let startMs: Int64
    let endMs: Int64
    /// Index into `screens` of the visit's newest screen.
    let firstScreen: Int
    let screenCount: Int
  }

  static let visitGapMs: Int64 = 5 * 60_000

  let id: String
  /// Newest first. Empty for a tab or window that was only ever open in the background.
  private(set) var screens: [SnapshotMeta] = []
  /// The page, file or window these screens show, when Time Warp recorded it.
  var item: TimeWarpSearchHit?
  /// What the screens say with the searched words, in the order found: one entry for each thing
  /// that reads differently. Empty when no screen has the words.
  private(set) var matches: [SearchMatch] = []
  /// Index into `matches` of the one the row is shown by: the best, and of those the first found.
  private var shownMatch = 0
  /// 0 name match, 1 exact phrase, 2 all words, 3 meaning only.
  private(set) var tier: Int
  /// Position in the source's order, which ranks AI results.
  var order: Int

  init(id: String, item: TimeWarpSearchHit? = nil, tier: Int, order: Int) {
    self.id = id
    self.item = item
    self.tier = tier
    self.order = order
  }

  /// The line the row is shown by.
  var line: SearchMatchedLine? { matches.isEmpty ? nil : matches[shownMatch].line }
  /// The screen `line` was read from.
  var matchedScreenId: Int64? { matches.isEmpty ? nil : matches[shownMatch].id }

  /// A new match, read from `screen`. Returns its index in `matches`.
  @discardableResult
  mutating func addMatch(_ line: SearchMatchedLine, from screen: SnapshotMeta, tier: Int) -> Int {
    matches.append(SearchMatch(line: line, from: screen, tier: tier))
    if tier < matches[shownMatch].tier { shownMatch = matches.count - 1 }
    self.tier = min(self.tier, tier)
    insert(screen)
    return matches.count - 1
  }

  /// Another screen showing the match at `index`.
  mutating func insert(_ screen: SnapshotMeta, intoMatch index: Int) {
    matches[index].add(screen)
    insert(screen)
  }

  /// Most recently seen first, as they are listed.
  var matchesNewestFirst: [SearchMatch] {
    matches.sorted { $0.latestMs != $1.latestMs ? $0.latestMs > $1.latestMs : $0.id > $1.id }
  }

  /// Where in `screens` the screen a match was read from is.
  func screenIndex(of match: SearchMatch) -> Int {
    screens.firstIndex { $0.id == match.id } ?? 0
  }

  /// When the row was last (or, for `oldest`, first) seen.
  var latestMs: Int64 { screens.first?.startedAtMs ?? item?.lastSeenMs ?? 0 }
  var earliestMs: Int64 { screens.last?.startedAtMs ?? item?.lastSeenMs ?? 0 }

  /// The screen to start the preview on: where the shown line was read, else the newest.
  var startIndex: Int { screens.firstIndex { $0.id == matchedScreenId } ?? 0 }

  /// Adds a screen in time order; one already here is left alone.
  mutating func insert(_ screen: SnapshotMeta) {
    var low = 0, high = screens.count
    while low < high {
      let mid = (low + high) / 2
      if screens[mid].startedAtMs >= screen.startedAtMs { low = mid + 1 } else { high = mid }
    }
    // A screen already here sits among those of its own time, just before `low`.
    var index = low
    while index > 0, screens[index - 1].startedAtMs == screen.startedAtMs {
      index -= 1
      if screens[index].id == screen.id { return }
    }
    screens.insert(screen, at: low)
  }

  /// Newest first.
  var visits: [Visit] {
    var visits: [Visit] = []
    var first = 0
    for index in screens.indices {
      let isLast = index == screens.count - 1
      guard isLast || screens[index].startedAtMs - screens[index + 1].startedAtMs > Self.visitGapMs else { continue }
      visits.append(Visit(startMs: screens[index].startedAtMs, endMs: screens[first].startedAtMs,
                          firstScreen: first, screenCount: index - first + 1))
      first = index + 1
    }
    return visits
  }

  var visitCount: Int {
    guard !screens.isEmpty else { return 0 }
    var count = 1
    for index in 1..<max(1, screens.count)
    where screens[index - 1].startedAtMs - screens[index].startedAtMs > Self.visitGapMs {
      count += 1
    }
    return count
  }
}
