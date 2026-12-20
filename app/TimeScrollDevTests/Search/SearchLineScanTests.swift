import Foundation
import Testing
@testable import TimeScroll

struct SearchLineScanTests {
  private typealias F = SearchFixtures

  private func scan(_ text: String, _ matcher: SearchTermMatcher, limit: Int = 600) -> SearchLineScan? {
    SearchLineScan(text, limit: limit, screen: matcher.lineScreen)
  }

  @Test func linesAreTheOnesSplittingAtLineBreaksGives() throws {
    let text = "first line\r\nSecond LINE\n\n\n third\u{0B}fourth\u{0C}fifth\rsixth\n"
    let found = try #require(scan(text, F.matcher("line")))
    let expected = text.split(whereSeparator: \.isNewline).map(String.init)
    #expect(found.lines.map { SearchLineScan.line($0, of: text) } == expected)
    #expect(found.couldMatch == [true, true, false, false, false, false])
    #expect(scan("", F.matcher("line"))?.lines.isEmpty == true)
    #expect(scan("\n\r\n", F.matcher("line"))?.lines.isEmpty == true)
  }

  @Test func textThatIsNotAsciiIsLeftToTheStringPath() {
    #expect(scan("plain\ncafé au lait", F.matcher("plain")) == nil)
    #expect(scan("one\u{2028}two", F.matcher("one")) == nil)
    // Past the lines read, it doesn't matter.
    #expect(scan("one\ntwo\ncafé", F.matcher("one"), limit: 2)?.lines.count == 2)
  }

  @Test func onlyTheFirstLinesAreRead() throws {
    let text = (0..<50).map { "line \($0)" }.joined(separator: "\n")
    let found = try #require(scan(text, F.matcher("line"), limit: 7))
    #expect(found.lines.count == 7)
    #expect(SearchLineScan.line(found.lines[6], of: text) == "line 6")
  }

  @Test func noLineThatMatchesIsRuledOutAndMostThatDoNotAre() throws {
    let words = ["Return", "retum", "MODERN", "modem", "rnodern", "vvave", "wave", "clock", "dock", "c1ock", "l0ve", "love",
                 "1ist", "list", "Quarterly", "report", "r", "n", "rn", "c", "l", "v", "0", "x-ray", "a.b", "sales", "REGION",
                 "by", "window", "vvinclovv", "summer", "surnrner", "middle", "miclcile"]
    var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
    func next(_ bound: Int) -> Int {
      seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return Int((seed >> 33) % UInt64(bound))
    }
    let queries = ["return", "modern wave", "\"sales by region\"", "clock list", "love", "r", "quarterly rep", "window",
                   "summer", "middle", "dock", "m", "mmmm"]
    var matching = 0, ruledOut = 0, kept = 0
    for query in queries {
      for fuzziness in [SettingsStore.Fuzziness.off, .low, .high] {
        for intelligent in [true, false] {
          let matcher = F.matcher(query, fuzziness, intelligent: intelligent)
          for _ in 0..<4 {
            let text = (0..<40).map { _ in
              (0..<next(7)).map { _ in words[next(words.count)] }.joined(separator: [" ", "  ", "\t", ", ", ""][next(5)])
            }.joined(separator: ["\n", "\r\n", "\n\n"][next(3)])
            let found = try #require(scan(text, matcher))
            let lines = text.split(whereSeparator: \.isNewline).map(String.init)
            #expect(found.lines.count == lines.count)
            for (index, line) in lines.enumerated() {
              let matches = !matcher.matchedTerms(in: line).isEmpty
              if matches {
                matching += 1
                #expect(found.couldMatch[index], "\(query) in \(line)")
              } else if found.couldMatch[index] {
                kept += 1
              } else {
                ruledOut += 1
              }
            }
          }
        }
      }
    }
    #expect(matching > 500)
    // It is there to save reading lines: most that don't match must go.
    #expect(ruledOut > kept * 3)
  }

  @Test func aLetterAPairCouldHaveMadeIsLookedForBothWays() {
    let keys = { (word: String) in
      Set(SearchTermMatcher.screenKeys(for: Array(word.utf8), forgivesOCR: true).map { String(decoding: $0, as: UTF8.self) })
    }
    // Long enough without such a letter: that stretch alone.
    #expect(keys("report") == ["report"])
    #expect(keys("someplace") == ["eplace"])
    // "m" may be "rn" on screen, and "d" may be "cl", which is folded to "ci".
    #expect(keys("iamp") == ["iamp", "iarnp"])
    #expect(keys("dog") == ["dog", "ciog"])
    #expect(keys("mow") == ["mow", "rnow", "movv", "rnovv"])
    // More such letters than are spelled out: the longest stretch with few enough.
    #expect(keys("mmmm").allSatisfy { $0.contains("m") || $0.contains("rn") })
    #expect(keys("mmmm").count == 8)
    #expect(keys("") == [""])
    // Without OCR matching, the word as it is.
    #expect(SearchTermMatcher.screenKeys(for: Array("modem".utf8), forgivesOCR: false) == [Array("modem".utf8)])
  }

  @Test func aSearchThatRulesNothingOutKeepsEveryLine() throws {
    let found = try #require(SearchLineScan("one\ntwo", limit: 10, screen: SearchLineScreen(keys: [[]], fold: Array(0...255))))
    #expect(found.couldMatch == [true, true])
    let none = try #require(SearchLineScan("one\ntwo", limit: 10, screen: SearchLineScreen(keys: [], fold: Array(0...255))))
    #expect(none.couldMatch == [false, false])
  }

  @Test func keysAreFoundWhereverTheyAreAndOnlyWithinALine() throws {
    let screen = SearchLineScreen(keys: [Array("ab".utf8), Array("abc".utf8), Array("zed".utf8), Array("ab".utf8)],
                                  fold: Array(0...255))
    let text = "xxab\nze\nd zed\nabx\nzea\nb\nxxze"
    let found = try #require(SearchLineScan(text, limit: 10, screen: screen))
    #expect(found.couldMatch == [true, false, true, true, false, false, false])
  }

  @Test func theLineFoundIsTheSameEitherWay() {
    let lines = ["Inbox  Sent  Drafts", "Quarterly report for the modern region", "ok", "Totals", "sales by region 2026",
                 "retum to the 1ist", "ok", "footer"]
    for query in ["report", "sales region", "\"sales by region\"", "return list", "ok", "totals", "nothing here"] {
      for intelligent in [true, false] {
        let matcher = F.matcher(query, intelligent: intelligent)
        let text = lines.joined(separator: "\r\n")
        // A last line that is not ASCII sends the same text down the string path.
        let slow = SearchMatchedLine.find(in: text + "\n\n\nfin\né", matcher: matcher)
        #expect(SearchMatchedLine.find(in: text + "\n\n\nfin\ne", matcher: matcher) == slow, "\(query)")
      }
    }
  }
}
