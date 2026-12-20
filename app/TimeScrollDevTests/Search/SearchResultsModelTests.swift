import Foundation
import Testing
@testable import TimeScroll

@MainActor
struct SearchResultsModelTests {
  private typealias F = SearchFixtures

  private func model(screens: [SnapshotMeta], texts: [Int64: String],
                     names: [(hit: TimeWarpSearchHit, screen: SnapshotMeta?)] = []) -> SearchResultsModel {
    SearchResultsModel { criteria in F.loader(criteria, screens: screens, texts: texts, names: names) }
  }

  private func settle(_ model: SearchResultsModel) async {
    for _ in 0..<2_000 where model.isLoading { try? await Task.sleep(nanoseconds: 1_000_000) }
    #expect(!model.isLoading)
  }

  private static let screens = [F.screen(30), F.screen(20), F.screen(10, app: "com.b")]
  private static let texts: [Int64: String] = [30: "flights to Lisbon", 20: "flights to Lisbon", 10: "Lisbon hotel list"]

  @Test func theFirstResultIsSelectedAndStepsStayInRange() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon"))
    await settle(model)
    #expect(model.rows.count == 2)
    #expect(model.selectedScreen?.id == 30)
    #expect(model.appCounts.map(\.count) == [1, 1])
    #expect(model.timelineMarks.count == 2)

    model.stepScreen(by: 1)
    #expect(model.selectedScreen?.id == 20)
    model.stepScreen(by: 5)
    #expect(model.selectedScreen?.id == 20)
    model.stepScreen(by: -9)
    #expect(model.selectedScreen?.id == 30)

    model.moveSelection(by: 1)
    #expect(model.selectedScreen?.id == 10)
    model.moveSelection(by: 1)
    #expect(model.selectedPosition == 1)
    model.moveSelection(by: -5)
    #expect(model.selectedPosition == 0)
  }

  @Test func narrowingToAnAppKeepsTheListOfApps() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon"))
    await settle(model)
    model.run(SearchCriteria(text: "lisbon", appBundleIds: ["com.b"]))
    await settle(model)
    #expect(model.rows.count == 1)
    #expect(model.appCounts.map(\.bundleId) == ["com.a", "com.b"])
  }

  @Test func emptyBecauseOfAFilterSaysHowManyThereAreWithoutIt() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon", appBundleIds: ["com.none"]))
    await settle(model)
    #expect(model.rows.isEmpty)
    #expect(model.selected == nil)
    #expect(model.countWithoutFilters == "2")
  }

  @Test func aiResultsWithoutTheWordsPointToTheExactOnes() async {
    let screens = [F.screen(2), F.screen(1)]
    let model = model(screens: screens, texts: [2: "func retryCharge", 1: "checkout retry bug"])
    model.run(SearchCriteria(text: "retry bug", usesAI: true))
    await settle(model)
    #expect(model.rows.count == 2)
    #expect(model.exactWordCount == "1")
    model.run(SearchCriteria(text: "retry bug"))
    await settle(model)
    #expect(model.exactWordCount == nil)
  }

  @Test func resumingTheSameSearchKeepsThePlaceAndAChangedOneSearchesAgain() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon"))
    await settle(model)
    model.moveSelection(by: 1)

    model.resume(SearchCriteria(text: "lisbon"))
    #expect(!model.isLoading)
    #expect(model.selectedPosition == 1)

    // A filter changed while a result was open on the timeline.
    model.resume(SearchCriteria(text: "lisbon", appBundleIds: ["com.a"]))
    await settle(model)
    #expect(model.criteria?.appBundleIds == ["com.a"])
    #expect(model.rows.count == 1)
    #expect(model.selectedScreen?.id == 30)
  }

  /// One chat page saying three things over four screens, then a note.
  private func chatModel() -> SearchResultsModel {
    let page = F.page("https://chat.example/eng")
    let screens = [F.screen(50, app: "com.b"), F.screen(40), F.screen(30), F.screen(20), F.screen(10)]
    let texts: [Int64: String] = [50: "Lisbon packing list", 40: "Is the Lisbon office open on Friday?",
                                  30: "Booked the Lisbon flights for Tuesday", 20: "Booked the Lisbon flights for Tuesday",
                                  10: "Lisbon weather looks fine this week"]
    return SearchResultsModel { criteria in
      F.loader(criteria, screens: screens, texts: texts, items: [40: page, 30: page, 20: page, 10: page])
    }
  }

  @Test func arrowsGoThroughAResultsMatchesOnlyWhileTheyAreListed() async {
    let model = chatModel()
    model.run(SearchCriteria(text: "lisbon", sort: .newest))
    await settle(model)
    #expect(model.rows.map(\.matches.count) == [1, 3])

    // Closed, a result is one stop.
    model.moveSelection(by: 1)
    #expect(model.selectedPosition == 1)
    model.moveSelection(by: -1)
    #expect(model.selectedPosition == 0)

    model.toggleMatches(of: model.rows[1].id)
    model.moveSelection(by: 1)
    #expect(model.selectedScreen?.id == 40)
    #expect(model.selectedMatchID == 40)
    model.moveSelection(by: 1)
    #expect(model.selectedScreen?.id == 30)
    model.moveSelection(by: 1)
    #expect(model.selectedScreen?.id == 10)
    model.moveSelection(by: 1)
    #expect(model.selectedScreen?.id == 10)
    // Stepping through the screens moves the match on show with them.
    model.stepScreen(by: -1)
    #expect(model.selectedScreen?.id == 20)
    #expect(model.selectedMatchID == 30)
    model.moveSelection(by: -1)
    #expect(model.selectedMatchID == 40)
    model.moveSelection(by: -1)
    #expect(model.selectedPosition == 0)
    // Entered from above, the list is gone through from its start.
    model.moveSelection(by: 1)
    #expect(model.selectedMatchID == 40)

    model.toggleMatches(of: model.rows[1].id)
    model.moveSelection(by: -1)
    #expect(model.selectedPosition == 0)
  }

  @Test func pickingAMatchShowsItsScreenAndANewSearchClosesTheLists() async {
    let model = chatModel()
    model.run(SearchCriteria(text: "lisbon", sort: .newest))
    await settle(model)
    let row = model.rows[1]
    model.toggleMatches(of: row.id)
    model.showMatch(10, of: row.id)
    #expect(model.selectedID == row.id)
    #expect(model.selectedScreen?.id == 10)
    model.showMatch(999, of: row.id)
    #expect(model.selectedScreen?.id == 10)

    model.run(SearchCriteria(text: "lisbon flights"))
    await settle(model)
    #expect(model.expandedIDs.isEmpty)
    model.toggleMatches(of: "gone")
    model.clear()
    #expect(model.expandedIDs.isEmpty)
  }

  @Test func aNewerSearchReplacesOneStillRunning() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon"))
    model.run(SearchCriteria(text: "hotel"))
    await settle(model)
    #expect(model.rows.count == 1)
    #expect(model.criteria?.text == "hotel")
  }

  @Test func clearingForgetsEverything() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria(text: "lisbon"))
    model.clear()
    await Task.yield()
    #expect(model.rows.isEmpty)
    #expect(model.criteria == nil)
    #expect(model.timelineMarks.isEmpty)
    #expect(!model.isLoading)
    model.loadMore()
    #expect(!model.isLoading)
  }

  @Test func theLatestScreensAreNotMarkedOnTheTimeline() async {
    let model = model(screens: Self.screens, texts: Self.texts)
    model.run(SearchCriteria())
    await settle(model)
    #expect(!model.rows.isEmpty)
    #expect(model.timelineMarks.isEmpty)
  }

  @Test func downAtTheLastResultReadsOn() async {
    // Every screen says the same, so however many are read there is one result, and it is the last.
    let many = (1...2_600).reversed().map { F.screen(Int64($0), at: Int64($0) * 1_000) }
    let texts = Dictionary(uniqueKeysWithValues: many.map { ($0.id, "the same note") })
    let model = model(screens: many, texts: texts)
    model.run(SearchCriteria(text: "note"))
    await settle(model)
    #expect(model.rows.count == 1)
    #expect(model.rows[0].screens.count == SearchResultsModel.screensPerStep)
    #expect(!model.isExhausted)
    model.moveSelection(by: 1)
    await settle(model)
    #expect(model.rows[0].screens.count == 2 * SearchResultsModel.screensPerStep)
    #expect(model.selectedPosition == 0)
  }

  @Test func loadingContinuesInSteps() async {
    let many = (1...2_600).reversed().map { F.screen(Int64($0), at: Int64($0) * 600_000) }
    let texts = Dictionary(uniqueKeysWithValues: many.map { ($0.id, "note number \($0.id)") })
    let model = model(screens: many, texts: texts)
    model.run(SearchCriteria(text: "note"))
    await settle(model)
    #expect(model.rows.count == SearchResultsModel.screensPerStep)
    #expect(!model.isExhausted)
    model.loadMore()
    await settle(model)
    #expect(model.rows.count == 2 * SearchResultsModel.screensPerStep)
    model.loadMore()
    await settle(model)
    #expect(model.rows.count == 2_600)
    #expect(model.isExhausted)
  }
}
