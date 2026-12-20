import Foundation

/// Groups matching screens into rows. Screens of one page, file or window are one row, holding a
/// match for each thing they say differently, so nothing that reads differently is hidden. Screens
/// with no page known are only joined when they say the same.
struct SearchGrouping {
  private struct Key: Hashable {
    let appBundleId: String?
    let itemId: String?
    let captureKind: CaptureKind
    let audioSourceKind: AudioSourceKind?
    let numbers: Set<String>
  }

  /// A page, file or window as one app shows it.
  private struct Place: Hashable {
    let appBundleId: String?
    let itemId: String
    let captureKind: CaptureKind
  }

  private struct MatchRef {
    let row: Int
    let match: Int
  }

  private(set) var rows: [SearchRow] = []
  private var matchesByKey: [Key: [MatchRef]] = [:]
  /// Rows of screens without the words, which are joined by time.
  private var wordlessByKey: [Key: [Int]] = [:]
  private var rowsByPlace: [Place: Int] = [:]
  /// Rows for pages and windows matched by name; they take every screen of theirs.
  private var named: [String: Int] = [:]
  private var next = 0

  /// `screen` is the one shown when it was last in front; nil if it never was.
  mutating func addName(_ hit: TimeWarpSearchHit, screen: SnapshotMeta?) {
    guard named[hit.id] == nil else { return }
    var row = SearchRow(id: "name:\(hit.id)", item: hit, tier: 0, order: next)
    if let screen { row.insert(screen) }
    next += 1
    named[hit.id] = rows.count
    rows.append(row)
  }

  mutating func add(_ screen: SnapshotMeta, item: TimeWarpSearchHit?, line: SearchMatchedLine?, tier: Int) {
    let key = Key(appBundleId: screen.appBundleId, itemId: item?.id, captureKind: screen.captureKind,
                  audioSourceKind: screen.audioSourceKind, numbers: line?.fingerprint.numbers ?? [])
    let namedRow = item.flatMap { named[$0.id] }
    guard let line else {
      if let namedRow { rows[namedRow].insert(screen) } else { addWordless(screen, item: item, tier: tier, key: key) }
      return
    }
    if let ref = matchesByKey[key]?.first(where: { isSame(line, $0, in: namedRow) }) {
      return rows[ref.row].insert(screen, intoMatch: ref.match)
    }
    let place = item.map { Place(appBundleId: screen.appBundleId, itemId: $0.id, captureKind: screen.captureKind) }
    let index = namedRow ?? place.flatMap { rowsByPlace[$0] } ?? newRow(screen, item: item, tier: tier)
    if let place, namedRow == nil { rowsByPlace[place] = index }
    let match = rows[index].addMatch(line, from: screen, tier: tier)
    matchesByKey[key, default: []].append(MatchRef(row: index, match: match))
  }

  /// A row by name only compares with its own matches.
  private func isSame(_ line: SearchMatchedLine, _ ref: MatchRef, in namedRow: Int?) -> Bool {
    if let namedRow, ref.row != namedRow { return false }
    return line.fingerprint.isSame(as: rows[ref.row].matches[ref.match].line.fingerprint)
  }

  private mutating func newRow(_ screen: SnapshotMeta, item: TimeWarpSearchHit?, tier: Int) -> Int {
    rows.append(SearchRow(id: "screen:\(screen.id)", item: item, tier: tier, order: next))
    next += 1
    return rows.count - 1
  }

  /// With no words to compare, screens of the same stretch of time are one row.
  private mutating func addWordless(_ screen: SnapshotMeta, item: TimeWarpSearchHit?, tier: Int, key: Key) {
    let near = wordlessByKey[key]?.first { index in
      screen.startedAtMs >= rows[index].earliestMs - SearchRow.visitGapMs
        && screen.startedAtMs <= rows[index].latestMs + SearchRow.visitGapMs
    }
    let index = near ?? newRow(screen, item: item, tier: tier)
    if near == nil { wordlessByKey[key, default: []].append(index) }
    rows[index].insert(screen)
  }

  /// Rows in the order they are listed.
  func sorted(_ sort: SearchCriteria.Sort, byMeaning: Bool) -> [SearchRow] {
    rows.sorted { a, b in
      switch sort {
      case .newest: return a.latestMs != b.latestMs ? a.latestMs > b.latestMs : a.order < b.order
      case .oldest: return a.earliestMs != b.earliestMs ? a.earliestMs < b.earliestMs : a.order < b.order
      case .best:
        if byMeaning { return a.order < b.order }
        if a.tier != b.tier { return a.tier < b.tier }
        return a.latestMs != b.latestMs ? a.latestMs > b.latestMs : a.order < b.order
      }
    }
  }
}
