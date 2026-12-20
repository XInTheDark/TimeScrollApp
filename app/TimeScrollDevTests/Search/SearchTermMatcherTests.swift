import Testing
@testable import TimeScroll

struct SearchTermMatcherTests {
  @Test func charactersOCRMixesUpComeToOneForm() {
    #expect(SearchTermMatcher.canonical("modern") == "modem")
    #expect(SearchTermMatcher.canonical("vvvclick10") == "wvdickio")
    #expect(SearchTermMatcher.canonical("corn flakes") == "com fiakes")
    // Accented text takes the slower path to the same result.
    #expect(SearchTermMatcher.normalized("Café AU Lait") == "cafe au lait")
  }

  @Test func wordsMatchWhateverTheirCaseAndAccents() {
    let matcher = SearchFixtures.matcher("cafe LISBON")
    #expect(matcher.matchedTerms(in: "A Café in Lisbon.") == [0, 1])
    #expect(matcher.matchedTerms(in: "nothing here").isEmpty)
    #expect(SearchFixtures.matcher("   ").isEmpty)
    #expect(SearchFixtures.matcher("   ").matchedTerms(in: "anything").isEmpty)
  }

  @Test func quotedTextMustAppearAsWritten() {
    let matcher = SearchFixtures.matcher("\"hotel near alfama\"")
    #expect(matcher.count == 1)
    #expect(matcher.matchedTerms(in: "Lisbon: hotel near Alfama, book it") == [0])
    #expect(matcher.matchedTerms(in: "hotel in Alfama near the river").isEmpty)
  }

  /// "rn" reads as "m": a prefix cut between the two must still match the word it came from.
  @Test func aPrefixCutInsideAConfusedPairStillMatchesTheWord() {
    for fuzziness in [SettingsStore.Fuzziness.medium, .high] {
      for word in ["return", "learn", "modern", "internal"] {
        let matcher = SearchFixtures.matcher(word, fuzziness)
        #expect(matcher.matchedTerms(in: "we \(word) here") == [0], "\(word)")
        #expect(matcher.ranges(in: "we \(word) here").count == 1, "\(word)")
      }
      #expect(SearchFixtures.matcher("return", fuzziness).matchedTerms(in: "returning soon") == [0])
      #expect(SearchFixtures.matcher("return", fuzziness).matchedTerms(in: "they returned") == [0])
    }
  }

  @Test func fuzzinessDecidesHowMuchOfAWordIsEnough() {
    #expect(SearchFixtures.matcher("automation", .off).matchedTerms(in: "automate").isEmpty)
    #expect(SearchFixtures.matcher("automation", .medium).matchedTerms(in: "automate") == [0])
    // Words of two letters are never a prefix of something longer.
    #expect(SearchFixtures.matcher("go", .high).matchedTerms(in: "google").isEmpty)
    #expect(SearchFixtures.matcher("retry", .low).matchedTerms(in: "retryCharge()") == [0])
  }

  @Test func typosAreForgivenOnlyWhenAsked() {
    let matcher = SearchFixtures.matcher("checkout", .low, intelligent: false)
    #expect(matcher.matchedTerms(in: "chekout").isEmpty)
    #expect(matcher.matchedTerms(in: "chekout", allowsEdits: true) == [0])
  }

  @Test func charactersOCRConfusesCountAsEqualWhenEnabled() {
    #expect(SearchFixtures.matcher("lisbon").matchedTerms(in: "1isb0n") == [0])
    #expect(SearchFixtures.matcher("modern").matchedTerms(in: "rnodem") == [0])
    #expect(SearchFixtures.matcher("lisbon", .off, intelligent: false).matchedTerms(in: "1isb0n").isEmpty)
  }

  @Test func rangesCoverTheMatchedWordsOnly() {
    let line = "Q3 sales by region, and regional sales"
    let found = SearchFixtures.matcher("sales region").ranges(in: line).map { String(line[$0]) }
    #expect(found == ["sales", "region", "regional", "sales"])
    let phrase = SearchFixtures.matcher("\"by region\"").ranges(in: line).map { String(line[$0]) }
    #expect(phrase == ["by", "region"])
  }
}
