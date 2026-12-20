import Foundation

/// The line of a screen's text that best shows a query: the one with most of the words, in the
/// content before the address and title bars, which only repeat the row's title.
struct SearchMatchedLine: Equatable, Sendable {
  /// Cut to a readable length around the first match.
  let text: String
  /// Every word of the query is somewhere on the screen.
  let hasEveryWord: Bool
  let fingerprint: SearchLineFingerprint

  static let maxLength = 140
  /// A line this short says too little on its own to tell two screens apart.
  static let shortLine = 24
  /// Screens of text past this are not read further for a better line.
  static let maxLines = 600

  /// Lines that only repeat the page's address or title are a last resort.
  static func find(in content: String, matcher: SearchTermMatcher, chrome: SearchChrome = .none) -> SearchMatchedLine? {
    guard !matcher.isEmpty else { return nil }
    if let scan = SearchLineScan(content, limit: maxLines, screen: matcher.lineScreen) {
      return find(count: scan.lines.count, matcher: matcher, chrome: chrome,
                  couldMatch: { scan.couldMatch[$0] }, line: { SearchLineScan.line(scan.lines[$0], of: content) })
    }
    let lines = content.split(whereSeparator: \.isNewline).prefix(maxLines).map(String.init)
    return find(count: lines.count, matcher: matcher, chrome: chrome, couldMatch: { _ in true }, line: { lines[$0] })
  }

  /// `couldMatch` rules lines out before they are made into strings; `line` gives the text of one.
  private static func find(count: Int, matcher: SearchTermMatcher, chrome: SearchChrome,
                           couldMatch: (Int) -> Bool, line: (Int) -> String) -> SearchMatchedLine? {
    var found = Set<Int>()
    var best: (index: Int, text: String, score: Int)?
    for index in 0..<count where couldMatch(index) {
      let text = line(index)
      let terms = matcher.matchedTerms(in: text)
      guard !terms.isEmpty else { continue }
      found.formUnion(terms)
      let score = terms.count * 2 + (repeats(text, chrome) ? 0 : 1)
      if score > (best?.score ?? 0) { best = (index, text, score) }
      if found.count == matcher.count, score == matcher.count * 2 + 1 { break }
    }
    guard let best else { return nil }
    // Only a short line is told apart by its neighbours, so only then are they made into strings.
    let reach = SearchLineFingerprint.readsNeighbours(of: best.text) ? 1 : 0
    let around = max(0, best.index - reach)...min(count - 1, best.index + reach)
    let near = around.map { $0 == best.index ? best.text : line($0) }
    return SearchMatchedLine(text: cut(best.text, matcher: matcher),
                             hasEveryWord: found.count == matcher.count,
                             fingerprint: SearchLineFingerprint(lines: near, at: best.index - around.lowerBound))
  }

  private static func repeats(_ line: String, _ chrome: SearchChrome) -> Bool {
    let text = SearchTermMatcher.normalized(line.trimmingCharacters(in: .whitespaces))
    return chrome.isAddress(text) || chrome.isTitle(text)
  }

  /// At most `maxLength` characters, starting a little before the first match.
  static func cut(_ line: String, matcher: SearchTermMatcher) -> String {
    let text = line.trimmingCharacters(in: .whitespaces)
    guard text.count > maxLength else { return text }
    let first = matcher.ranges(in: text).first?.lowerBound ?? text.startIndex
    let lead = max(0, text.distance(from: text.startIndex, to: first) - 30)
    let from = text.index(text.startIndex, offsetBy: min(lead, text.count - maxLength))
    let to = text.index(from, offsetBy: maxLength)
    return (from > text.startIndex ? "… " : "") + text[from..<to] + (to < text.endIndex ? " …" : "")
  }
}
