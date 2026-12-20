import Testing
@testable import TimeScroll

struct SearchGroupingTests {
  private typealias F = SearchFixtures

  private func add(_ grouping: inout SearchGrouping, _ id: Int64, _ text: String, item: TimeWarpSearchHit? = nil,
                   app: String = "com.a", tier: Int = 2) {
    grouping.add(F.screen(id, app: app), item: item, line: F.line(text, query: "lisbon"), tier: tier)
  }

  @Test func screensSayingTheSameAreOneRow() {
    var grouping = SearchGrouping()
    for id in 1...5 { add(&grouping, Int64(id), "Flights to Lisbon on Tuesday") }
    add(&grouping, 6, "The Lisbon offsite agenda is shared")
    #expect(grouping.rows.count == 2)
    #expect(grouping.rows[0].screens.map(\.id) == [5, 4, 3, 2, 1])
  }

  @Test func differentAppsOrPagesStayApart() {
    var grouping = SearchGrouping()
    add(&grouping, 1, "Trip to Lisbon")
    add(&grouping, 2, "Trip to Lisbon", app: "com.b")
    add(&grouping, 3, "Trip to Lisbon", item: F.page("https://a.example/x"))
    add(&grouping, 4, "Trip to Lisbon", item: F.page("https://a.example/y"))
    #expect(grouping.rows.count == 4)
  }

  @Test func aPageSayingDifferentThingsIsOneRowWithAMatchForEach() {
    let page = F.page("https://chat.example/eng")
    var grouping = SearchGrouping()
    add(&grouping, 1, "Booked the Lisbon flights for Tuesday", item: page)
    add(&grouping, 2, "Booked the Lisbon flights for Tuesday", item: page)
    add(&grouping, 3, "Is the Lisbon office open on Friday?", item: page)
    add(&grouping, 4, "Lisbon weather looks fine", item: F.page("https://chat.example/random"))
    #expect(grouping.rows.count == 2)
    let row = grouping.rows[0]
    #expect(row.screens.map(\.id) == [3, 2, 1])
    #expect(row.matches.map(\.id) == [1, 3])
    #expect(row.matches.map(\.screenCount) == [2, 1])
    #expect(row.matchesNewestFirst.map(\.id) == [3, 1])
    #expect(row.screenIndex(of: row.matches[0]) == 2)
    // The row is shown by the first found, which is where the preview starts.
    #expect(row.matchedScreenId == 1)
    #expect(grouping.rows[1].matches.count == 1)
  }

  @Test func aRowIsShownByItsBestMatchAndRanksByIt() {
    let page = F.page("https://chat.example/eng")
    var grouping = SearchGrouping()
    add(&grouping, 5, "all the words about Lisbon somewhere", item: page, tier: 2)
    add(&grouping, 4, "the exact Lisbon phrase", item: page, tier: 1)
    add(&grouping, 3, "another exact Lisbon phrase entirely", item: page, tier: 1)
    #expect(grouping.rows.count == 1)
    #expect(grouping.rows[0].tier == 1)
    #expect(grouping.rows[0].matchedScreenId == 4)
    #expect(grouping.rows[0].line?.text == "the exact Lisbon phrase")
  }

  @Test func screensWithNoPageKnownStayOneRowForEachMatch() {
    var grouping = SearchGrouping()
    add(&grouping, 1, "Booked the Lisbon flights for Tuesday")
    add(&grouping, 2, "Is the Lisbon office open on Friday?")
    add(&grouping, 3, "Booked the Lisbon flights for Tuesday")
    #expect(grouping.rows.map(\.screens.count) == [2, 1])
    #expect(grouping.rows.allSatisfy { $0.matches.count == 1 })
  }

  @Test func aScreenWithoutTheWordsDoesNotJoinAPagesMatches() {
    let page = F.page("https://chat.example/eng")
    var grouping = SearchGrouping()
    add(&grouping, 1, "Booked the Lisbon flights", item: page, tier: 3)
    grouping.add(F.screen(2), item: page, line: nil, tier: 3)
    #expect(grouping.rows.count == 2)
    #expect(grouping.rows[1].matches.isEmpty)
    #expect(grouping.rows[1].line == nil)
  }

  @Test func theSamePageInTwoAppsIsTwoRows() {
    let page = F.page("https://chat.example/eng")
    var grouping = SearchGrouping()
    add(&grouping, 1, "Booked the Lisbon flights", item: page)
    add(&grouping, 2, "Is the Lisbon office open?", item: page, app: "com.b")
    #expect(grouping.rows.count == 2)
  }

  @Test func screensWithoutWordsJoinWhileTheyAreCloseInTime() {
    var grouping = SearchGrouping()
    for time: Int64 in [0, 60_000, 200_000, 10_000_000] {
      grouping.add(F.screen(time + 1, at: time), item: nil, line: nil, tier: 3)
    }
    #expect(grouping.rows.map(\.screens.count) == [3, 1])
  }

  @Test func aNameMatchStartsOnItsOwnScreenWhenThatHasTheWords() {
    let page = F.page("https://a.example/lisbon")
    var grouping = SearchGrouping()
    grouping.addName(page, screen: F.screen(9))
    add(&grouping, 9, "Lisbon hotels", item: page)
    add(&grouping, 8, "Lisbon hotels", item: page)
    #expect(grouping.rows[0].matchedScreenId == 9)
    #expect(grouping.rows[0].startIndex == 0)
  }

  @Test func aNameMatchTakesEveryScreenOfItsPage() {
    let page = F.page("https://a.example/lisbon", title: "Lisbon")
    var grouping = SearchGrouping()
    grouping.addName(page, screen: F.screen(9))
    add(&grouping, 1, "Lisbon hotels", item: page)
    add(&grouping, 2, "Lisbon flights from Copenhagen", item: page)
    add(&grouping, 9, "Lisbon hotels", item: page)
    #expect(grouping.rows.count == 1)
    #expect(grouping.rows[0].screens.map(\.id) == [9, 2, 1])
    #expect(grouping.rows[0].tier == 0)
    #expect(grouping.rows[0].line != nil)
    #expect(grouping.rows[0].matches.map(\.id) == [1, 2])
    // The words were first read from the newest screen with them, so the preview starts there.
    #expect(grouping.rows[0].matchedScreenId == 1)
  }

  @Test func aTabNeverInFrontIsARowWithoutScreens() {
    var grouping = SearchGrouping()
    grouping.addName(F.page("https://maps.example/lisbon", lastSeen: 5_000, wasInFront: false), screen: nil)
    #expect(grouping.rows[0].screens.isEmpty)
    #expect(grouping.rows[0].latestMs == 5_000)
    #expect(grouping.rows[0].visits.isEmpty)
    #expect(grouping.rows[0].visitCount == 0)
  }

  @Test func bestMatchOrdersByTierThenTime() {
    var grouping = SearchGrouping()
    add(&grouping, 3, "newer words in Lisbon", tier: 2)
    add(&grouping, 1, "the older exact Lisbon phrase here", tier: 1)
    grouping.addName(F.page("https://a.example/lisbon", lastSeen: 0), screen: F.screen(2))
    #expect(grouping.sorted(.best, byMeaning: false).map { $0.screens[0].id } == [2, 1, 3])
    #expect(grouping.sorted(.newest, byMeaning: false).map { $0.screens[0].id } == [3, 2, 1])
    #expect(grouping.sorted(.oldest, byMeaning: false).map { $0.screens[0].id } == [1, 2, 3])
    // Ranked by meaning, "best" is the order they came in.
    #expect(grouping.sorted(.best, byMeaning: true).map { $0.screens[0].id } == [3, 1, 2])
  }

  @Test func visitsSplitAtLongBreaksNewestFirst() {
    var row = SearchRow(id: "r", tier: 2, order: 0)
    for time: Int64 in [0, 60_000, 4_000_000, 4_200_000, 90_000_000] { row.insert(F.screen(time + 1, at: time)) }
    #expect(row.visitCount == 3)
    #expect(row.visits.map(\.firstScreen) == [0, 1, 3])
    #expect(row.visits.map(\.screenCount) == [1, 2, 2])
    #expect(row.visits[1].startMs == 4_000_000)
    #expect(row.visits[1].endMs == 4_200_000)
  }

  @Test func aScreenIsHeldOnceHoweverOftenItIsInserted() {
    var row = SearchRow(id: "r", tier: 2, order: 0)
    // Two displays captured in the same millisecond are different screens.
    for (id, time) in [(1, 0), (2, 5_000), (3, 5_000), (2, 5_000), (4, 9_000), (1, 0), (3, 5_000)] as [(Int64, Int64)] {
      row.insert(F.screen(id, at: time))
    }
    #expect(row.screens.map(\.id).sorted() == [1, 2, 3, 4])
    #expect(row.screens.map(\.startedAtMs) == [9_000, 5_000, 5_000, 0])
  }
}
