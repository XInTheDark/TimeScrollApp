import Foundation
@testable import TimeScroll

/// Minimal screens, pages and loaders for the search tests.
enum SearchFixtures {
  static func screen(_ id: Int64, at ms: Int64? = nil, app: String = "com.a", kind: CaptureKind = .screen) -> SnapshotMeta {
    SnapshotMeta(id: id, startedAtMs: ms ?? id * 1_000, endedAtMs: nil, path: "/media/\(id).heic", appBundleId: app,
                 appName: app, thumbPath: nil, captureKind: kind, audioSourceKind: kind == .audio ? .microphone : nil,
                 audioAssetId: nil, audioDurationMs: nil)
  }

  static func page(_ value: String, title: String? = nil, app: String = "com.a", lastSeen: Int64 = 0,
                   wasInFront: Bool = true) -> TimeWarpSearchHit {
    TimeWarpSearchHit(kind: .page, value: value, title: title, appBundleId: app, lastSeenMs: lastSeen, wasInFront: wasInFront)
  }

  static func matcher(_ query: String, _ fuzziness: SettingsStore.Fuzziness = .low,
                      intelligent: Bool = true) -> SearchTermMatcher {
    SearchTermMatcher(query, fuzziness: fuzziness, intelligentAccuracy: intelligent)
  }

  static func line(_ text: String, query: String) -> SearchMatchedLine? {
    SearchMatchedLine.find(in: text, matcher: matcher(query))
  }

  /// A loader over in-memory screens: `texts` by id, a screen matching when its text holds the words.
  static func loader(_ criteria: SearchCriteria, screens: [SnapshotMeta], texts: [Int64: String],
                     items: [Int64: TimeWarpSearchHit] = [:],
                     names: [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)] = []) -> SearchResultsLoader {
    SearchResultsLoader(criteria: criteria, dependencies: SearchResultsLoader.Dependencies(
      screens: { query, limit, offset in
        let matcher = SearchTermMatcher(query ?? "", fuzziness: criteria.fuzziness,
                                        intelligentAccuracy: criteria.intelligentAccuracy)
        let found = screens.filter { screen in
          if let apps = criteria.appBundleIds, !apps.contains(screen.appBundleId ?? "") { return false }
          guard query != nil, !criteria.ranksByMeaning else { return true }
          return matcher.matchedTerms(in: texts[screen.id] ?? "").count == matcher.count
        }
        return Array(found.dropFirst(offset).prefix(limit))
      },
      texts: { metas in Dictionary(uniqueKeysWithValues: metas.map { ($0.id, texts[$0.id] ?? "") }) },
      item: { items[$0.id] },
      names: { names }))
  }
}
