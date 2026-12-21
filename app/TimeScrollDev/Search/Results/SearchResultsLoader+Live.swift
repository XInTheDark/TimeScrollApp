import Foundation

/// The loader reading from the database.
extension SearchResultsLoader {
  static func live(_ criteria: SearchCriteria) -> SearchResultsLoader {
    SearchResultsLoader(criteria: criteria, dependencies: liveDependencies(criteria))
  }

  /// The database reads of one search.
  static func liveDependencies(_ criteria: SearchCriteria) -> Dependencies {
    // Read once per search: titles, name matches and Open follow the same setting.
    let showsItems = TimeWarpSettings.isSearchable()
    let frontItems = SearchFrontItems { (try? DB.shared.timeWarpFrontItems(fromMs: $0, toMs: $1)) ?? [] }
    return Dependencies(
      screens: { screens(criteria, query: $0, limit: $1, offset: $2) },
      texts: { texts(of: $0) },
      item: { showsItems ? item(shownOn: $0, among: frontItems) : nil },
      names: { showsItems ? names(criteria) : [] })
  }

  private static func screens(_ criteria: SearchCriteria, query: String?, limit: Int, offset: Int) -> [SnapshotMeta] {
    let service = SearchService()
    guard let query else {
      return service.latestMetas(limit: limit, offset: offset, appBundleIds: criteria.appBundleIds,
                                 startMs: criteria.startMs, endMs: criteria.endMs,
                                 captureKinds: criteria.captureKinds, audioSourceKinds: criteria.audioSourceKinds,
                                 displayKeys: criteria.displayKeys)
    }
    if criteria.ranksByMeaning {
      return service.searchAIMetas(query, appBundleIds: criteria.appBundleIds, startMs: criteria.startMs,
                                   endMs: criteria.endMs, captureKinds: criteria.captureKinds,
                                   audioSourceKinds: criteria.audioSourceKinds, displayKeys: criteria.displayKeys,
                                   limit: limit, offset: offset)
    }
    return service.searchMetas(query, fuzziness: criteria.fuzziness, intelligentAccuracy: criteria.intelligentAccuracy,
                               appBundleIds: criteria.appBundleIds, startMs: criteria.startMs, endMs: criteria.endMs,
                               captureKinds: criteria.captureKinds, audioSourceKinds: criteria.audioSourceKinds,
                               displayKeys: criteria.displayKeys, newestFirst: criteria.sort != .oldest, limit: limit, offset: offset)
  }

  private static func texts(of metas: [SnapshotMeta]) -> [Int64: String] {
    let rows = (try? DB.shared.hydrateSearchResultContents(metas.map(SearchResult.init(meta:)))) ?? []
    return Dictionary(rows.map { ($0.id, $0.content) }, uniquingKeysWith: { first, _ in first })
  }

  private static func item(shownOn meta: SnapshotMeta, among frontItems: SearchFrontItems) -> TimeWarpSearchHit? {
    guard meta.captureKind == .screen, let app = meta.appBundleId,
          let record = frontItems.item(atMs: meta.startedAtMs, appBundleId: app),
          record.kind != .warpPoint else { return nil }
    return TimeWarpSearchHit(kind: record.kind, value: record.value, title: record.title,
                             appBundleId: app, lastSeenMs: record.startMs, wasInFront: true)
  }

  private static func names(_ criteria: SearchCriteria) -> [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)] {
    // Meaning is about what was on screen; names are text.
    guard !criteria.ranksByMeaning, criteria.includesScreen else { return [] }
    let query = TimeWarpSearchQuery(criteria.trimmed, appBundleIds: criteria.appBundleIds ?? [],
                                    startMs: criteria.startMs, endMs: criteria.endMs)
    guard !query.terms.isEmpty else { return [] }
    let named = ((try? DB.shared.timeWarpSearch(query)) ?? []).map { hit in
      (hit: hit, screen: hit.wasInFront ? SearchScreenLookup.screen(for: hit) : nil)
    }
    return onDisplays(criteria.displayKeys, named)
  }

  /// A page or window found by name is on a display only through the screen that shows it; one
  /// never captured in front is on none, so a display filter leaves it out.
  static func onDisplays(_ displayKeys: [String]?,
                         _ named: [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)]) -> [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)] {
    guard let displayKeys else { return named }
    return named.filter { entry in entry.screen?.displayKey.map(displayKeys.contains) ?? false }
  }
}
