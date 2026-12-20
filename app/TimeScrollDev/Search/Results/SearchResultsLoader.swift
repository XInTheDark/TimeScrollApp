import Foundation

/// Reads a search's matches a chunk at a time and groups them into rows, off the main thread.
actor SearchResultsLoader {
  struct Dependencies: Sendable {
    var screens: SearchHitSource.Fetch
    var texts: @Sendable ([SnapshotMeta]) -> [Int64: String]
    /// The page, file or window in front when a screen was captured.
    var item: @Sendable (SnapshotMeta) -> TimeWarpSearchHit?
    /// Pages and windows whose name matches, with the screen from when each was last in front.
    var names: @Sendable () -> [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)]
  }

  struct Page: Sendable {
    let rows: [SearchRow]
    /// Screens read so far.
    let processed: Int
    let isExhausted: Bool
  }

  static let chunkSize = 128

  private let criteria: SearchCriteria
  private let matcher: SearchTermMatcher
  private let dependencies: Dependencies
  private var source: SearchHitSource
  private var grouping = SearchGrouping()
  private var processed = 0
  private var isExhausted = false
  private var hasNames = false

  init(criteria: SearchCriteria, dependencies: Dependencies) {
    self.criteria = criteria
    self.dependencies = dependencies
    matcher = criteria.matcher
    source = SearchHitSource(criteria: criteria, fetch: dependencies.screens)
  }

  func nextChunk(_ size: Int = SearchResultsLoader.chunkSize) -> Page {
    addNames()
    let hits = isExhausted ? [] : source.next(size)
    isExhausted = hits.isEmpty || source.isDone
    let texts = hits.isEmpty ? [:] : dependencies.texts(hits.map(\.meta))
    for hit in hits { add(hit, text: texts[hit.meta.id] ?? "") }
    processed += hits.count
    return Page(rows: grouping.sorted(criteria.effectiveSort, byMeaning: criteria.ranksByMeaning),
                processed: processed, isExhausted: isExhausted)
  }

  private func addNames() {
    guard !hasNames else { return }
    hasNames = true
    for name in dependencies.names() { grouping.addName(name.hit, screen: name.screen) }
  }

  private func add(_ hit: SearchHitSource.Hit, text: String) {
    let item = dependencies.item(hit.meta)
    let line = SearchMatchedLine.find(in: text, matcher: matcher, chrome: SearchChrome(item))
    grouping.add(hit.meta, item: item, line: line, tier: hit.tier)
  }
}
