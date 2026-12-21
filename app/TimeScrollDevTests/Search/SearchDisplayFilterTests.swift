import Foundation
import Testing
@testable import TimeScroll

/// A display chosen in the timeline's filters applies to search too, and counts as a filter.
struct SearchDisplayFilterTests {
  private typealias F = SearchFixtures

  private func screen(_ id: Int64, display: String?) -> SnapshotMeta {
    SnapshotMeta(id: id, startedAtMs: id * 1_000, endedAtMs: nil, path: "/m/\(id).heic", appBundleId: "com.a", appName: "A",
                 thumbPath: nil, captureKind: .screen, audioSourceKind: nil, audioAssetId: nil, audioDurationMs: nil,
                 displayKey: display)
  }

  @Test func aDisplayIsAFilterAndIsClearedWithTheOthers() {
    var criteria = SearchCriteria(text: "lisbon")
    #expect(!criteria.isFiltered)
    criteria.displayKeys = ["A"]
    #expect(criteria.isFiltered)
    #expect(criteria.withoutFilters.displayKeys == nil)
    #expect(criteria != SearchCriteria(text: "lisbon"))
    #expect(SearchFilters(displayKeys: ["A"]) != SearchFilters())
  }

  /// A page found by name is on a display only through the screen that shows it.
  @Test func namesAreKeptToTheChosenDisplays() {
    let named: [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)] = [
      (F.page("https://a.example"), screen(1, display: "A")),
      (F.page("https://b.example"), screen(2, display: "B")),
      (F.page("https://old.example"), screen(3, display: nil)),
      (F.page("https://background.example", wasInFront: false), nil),
    ]
    #expect(SearchResultsLoader.onDisplays(nil, named).count == 4)
    #expect(SearchResultsLoader.onDisplays(["A"], named).map(\.hit.value) == ["https://a.example"])
    #expect(SearchResultsLoader.onDisplays(["A", "B"], named).count == 2)
    #expect(SearchResultsLoader.onDisplays(["C"], named).isEmpty)
  }
}
