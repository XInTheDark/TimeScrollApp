import Testing
@testable import TimeScroll

struct SearchHitSourceTests {
  /// `answers` by query ("" for latest); records what was asked.
  private final class Store: @unchecked Sendable {
    var answers: [String: [SnapshotMeta]] = [:]
    var asked: [String] = []

    var fetch: SearchHitSource.Fetch {
      { query, limit, offset in
        self.asked.append("\(query ?? "")@\(offset)")
        return Array((self.answers[query ?? ""] ?? []).dropFirst(offset).prefix(limit))
      }
    }
  }

  private func drain(_ source: inout SearchHitSource, limit: Int) -> [SearchHitSource.Hit] {
    var all: [SearchHitSource.Hit] = []
    while true {
      let hits = source.next(limit)
      if hits.isEmpty { return all }
      all += hits
    }
  }

  private func criteria(_ text: String, ai: Bool = false, sort: SearchCriteria.Sort = .best) -> SearchCriteria {
    SearchCriteria(text: text, usesAI: ai, sort: sort)
  }

  @Test func theExactPhraseComesFirstAndNothingTwice() {
    let store = Store()
    store.answers["\"red fox\""] = [SearchFixtures.screen(5)]
    store.answers["red fox"] = [9, 5, 3].map { SearchFixtures.screen($0) }
    var source = SearchHitSource(criteria: criteria("red fox"), fetch: store.fetch)
    let hits = drain(&source, limit: 2)
    #expect(hits.map(\.meta.id) == [5, 9, 3])
    #expect(hits.map(\.tier) == [1, 2, 2])
    #expect(source.isDone)
  }

  @Test func chunksComeFromOneLargeRead() {
    let store = Store()
    store.answers["fox"] = (1...300).reversed().map { SearchFixtures.screen(Int64($0)) }
    var source = SearchHitSource(criteria: criteria("fox"), fetch: store.fetch)
    let chunks = [source.next(100), source.next(100), source.next(100)]
    #expect(chunks.flatMap { $0 }.map(\.meta.id) == (1...300).reversed().map { Int64($0) })
    #expect(store.asked == ["fox@0"])
    #expect(source.isDone)
    #expect(source.next(100).isEmpty)
  }

  @Test func pastOneReadTheNextStartsWhereItEnded() {
    let store = Store()
    let count = SearchHitSource.readAhead + 76
    store.answers["fox"] = (1...count).reversed().map { SearchFixtures.screen(Int64($0)) }
    var source = SearchHitSource(criteria: criteria("fox"), fetch: store.fetch)
    let hits = drain(&source, limit: 128)
    #expect(hits.map(\.meta.id) == (1...count).reversed().map { Int64($0) })
    #expect(store.asked == ["fox@0", "fox@\(SearchHitSource.readAhead)"])
    #expect(source.isDone)
  }

  @Test func aSearchByMeaningRanksOnce() {
    let store = Store()
    store.answers["fox"] = (1...300).map { SearchFixtures.screen(Int64($0)) }
    var source = SearchHitSource(criteria: criteria("fox", ai: true), fetch: store.fetch)
    let chunks = [source.next(100), source.next(100), source.next(100)]
    #expect(chunks.flatMap { $0 }.map(\.meta.id) == (1...300).map { Int64($0) })
    #expect(store.asked == ["fox@0"])
  }

  @Test func oneWordOrQuotesOrOtherSortsNeedNoPhrasePass() {
    for criteria in [criteria("fox"), criteria("\"red fox\""), criteria("red fox", sort: .newest)] {
      let store = Store()
      var source = SearchHitSource(criteria: criteria, fetch: store.fetch)
      #expect(source.next(10).isEmpty)
      #expect(store.asked.count == 1)
    }
  }

  @Test func emptySearchReadsTheLatest() {
    let store = Store()
    store.answers[""] = [2, 1].map { SearchFixtures.screen($0) }
    var source = SearchHitSource(criteria: criteria("  "), fetch: store.fetch)
    #expect(drain(&source, limit: 10).map(\.meta.id) == [2, 1])
  }

  @Test func resultsByMeaningCanBePutInDateOrder() {
    let store = Store()
    store.answers["fox"] = [3, 9, 1].map { SearchFixtures.screen($0) }
    var source = SearchHitSource(criteria: criteria("fox", ai: true, sort: .oldest), fetch: store.fetch)
    let hits = drain(&source, limit: 2)
    #expect(hits.map(\.meta.id) == [1, 3, 9])
    #expect(hits.allSatisfy { $0.tier == 3 })
    #expect(store.asked == ["fox@0"])
  }

  @Test func quotesMakeAnAISearchATextSearch() {
    #expect(!criteria("\"red fox\"", ai: true).ranksByMeaning)
    #expect(criteria("red fox", ai: true).ranksByMeaning)
    #expect(!criteria("", ai: true).ranksByMeaning)
  }
}
