import Testing
@testable import TimeScroll

struct SearchMatchedLineTests {
  @Test func theLineWithMostWordsIsShown() {
    let text = "Sales team\nQ3 sales by region\nA region map"
    let line = SearchFixtures.line(text, query: "sales region")
    #expect(line?.text == "Q3 sales by region")
    #expect(line?.hasEveryWord == true)
  }

  @Test func addressAndTitleLinesAreALastResort() {
    let matcher = SearchFixtures.matcher("lisbon")
    let chrome = SearchChrome(address: "https://skylane.example/flights/lisbon", title: "Copenhagen to Lisbon – Skylane")
    let text = "skylane.example/flights/lisbon\nFares to Lisbon from 121"
    #expect(SearchMatchedLine.find(in: text, matcher: matcher, chrome: chrome)?.text == "Fares to Lisbon from 121")
    let only = "skylane.example/flights/lisbon\nCheap fares"
    #expect(SearchMatchedLine.find(in: only, matcher: matcher, chrome: chrome)?.text == "skylane.example/flights/lisbon")
    // A heading that repeats most of the title is still content.
    let heading = "skylane.example/flights/lisbon\nCopenhagen to Lisbon"
    #expect(SearchMatchedLine.find(in: heading, matcher: matcher, chrome: chrome)?.text == "Copenhagen to Lisbon")
  }

  @Test func wordsOnDifferentLinesStillCountAsAllFound() {
    let line = SearchFixtures.line("alpha\nbeta", query: "alpha beta")
    #expect(line?.hasEveryWord == true)
    #expect(SearchFixtures.line("alpha\ngamma", query: "alpha beta")?.hasEveryWord == false)
    #expect(SearchFixtures.line("gamma", query: "alpha") == nil)
    #expect(SearchFixtures.line("", query: "alpha") == nil)
  }

  @Test func longLinesAreCutAroundTheMatch() {
    let text = String(repeating: "filler words ", count: 40) + "needle" + String(repeating: " more words", count: 40)
    let line = SearchFixtures.line(text, query: "needle")!
    #expect(line.text.contains("needle"))
    #expect(line.text.hasPrefix("… "))
    #expect(line.text.hasSuffix(" …"))
    #expect(line.text.count <= SearchMatchedLine.maxLength + 4)
  }

  @Test func wobblyReadingsAreTheSameMatchButNumbersAreNot() {
    let words = { (text: String) in SearchLineFingerprint(lines: [text], at: 0) }
    let long = "we moved the spring launch to april eight so the printed catalog arrives before"
    #expect(words(long).isSame(as: words(long + "d")))
    #expect(!words("Q2 sales by region for the whole company group").isSame(as: words("Q3 sales by region for the whole company group")))
    #expect(!words("flights to Lisbon went up this morning").isSame(as: words("the Lisbon offsite agenda is in the doc")))
  }

  @Test func shortLinesAreReadWithTheirNeighbours() {
    let first = SearchLineFingerprint(lines: ["Invoice March", "Total", "412"], at: 1)
    let second = SearchLineFingerprint(lines: ["Invoice April", "Total", "977"], at: 1)
    #expect(!first.isSame(as: second))
  }
}
