import Foundation

/// How a query's words are found in text, following the fuzziness and OCR settings. Highlights,
/// snippets and the choice of which match to show all go through this, so they agree.
struct SearchTermMatcher: Hashable, Sendable {
  private struct Term: Hashable, Sendable {
    /// Quoted text, which must appear as written.
    let phrase: String?
    let word: String
    let prefix: String?
    let maxEdits: Int
    /// Present in any text the term matches without edits.
    var anchor: String { phrase.map { String($0.prefix { $0 != " " }) } ?? prefix ?? word }
  }

  private let terms: [Term]
  private let forgivesOCR: Bool
  /// What rules a line of a screen's text out before it is read as words.
  let lineScreen: SearchLineScreen

  init(_ query: String, fuzziness: SettingsStore.Fuzziness, intelligentAccuracy: Bool) {
    forgivesOCR = intelligentAccuracy
    let canonical = { intelligentAccuracy ? Self.canonical($0) : $0 }
    terms = SearchQueryParser.parse(query).parts.compactMap { part in
      let word = Self.normalized(part.text)
      guard !word.isEmpty else { return nil }
      if part.isPhrase {
        let spaced = Self.words(in: word).map { canonical(String(word[$0])) }.joined(separator: " ")
        return Term(phrase: spaced, word: spaced, prefix: nil, maxEdits: 0)
      }
      let (length, edits) = Self.leniency(word.count, fuzziness)
      let whole = canonical(word)
      // A cut between two letters that read as one ("retur|n") leaves a prefix the whole word
      // doesn't start with; only what both share is one.
      return Term(phrase: nil, word: whole,
                  prefix: length.map { canonical(String(word.prefix($0))).commonPrefix(with: whole) }, maxEdits: edits)
    }
    lineScreen = SearchLineScreen(
      keys: terms.flatMap { Self.screenKeys(for: Array($0.anchor.utf8), forgivesOCR: intelligentAccuracy) },
      fold: intelligentAccuracy ? Self.forgivingFold : Self.lowerFold)
  }

  var isEmpty: Bool { terms.isEmpty }
  var count: Int { terms.count }

  // What `lineScreen` is made of. A line of ASCII text is folded byte for byte: lower case, and
  // the one form of the single characters OCR mixes up. Pairs that read as one letter ("rn" as
  // "m") are left as they are, since merging them is far slower over a whole screen than a table;
  // `screenKeys(for:forgivesOCR:)` allows for that. A line holding none of the keys matches
  // nothing without edits; one that holds some may still not match.

  private static let lowerFold: [UInt8] = (0...255).map { byte in
    byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z") ? byte | 0x20 : byte
  }
  private static let forgivingFold: [UInt8] = lowerFold.map { oneForm($0, then: 0).0 }
  /// For each letter a pair turns into, the pair as the fold leaves it in the text.
  private static let pairsByMerged: [UInt8: [UInt8]] = {
    var pairs: [UInt8: [UInt8]] = [:]
    for first in UInt8(0)..<128 {
      for second in UInt8(0)..<128 where oneForm(first, then: second).1 == 2 {
        pairs[oneForm(first, then: second).0] = [forgivingFold[Int(first)], forgivingFold[Int(second)]]
      }
    }
    return pairs
  }()

  /// A stretch this long that no pair could have produced is telling enough to look for alone.
  static let screenKeyLength = 4
  /// Pair letters spelled out both ways in a key; each one doubles the keys.
  static let screenKeyPairs = 3

  /// What to look for in folded text in place of a folded word. A letter of the word that a pair
  /// could have produced ("m" from "rn") may be either in the text, so the keys spell out both.
  /// Every other byte of the word stands for exactly one byte of the text, so text that holds the
  /// word holds one of the keys as written.
  static func screenKeys(for anchor: [UInt8], forgivesOCR: Bool) -> [[UInt8]] {
    guard forgivesOCR else { return [anchor] }
    let plain = anchor.split(omittingEmptySubsequences: false) { pairsByMerged[$0] != nil }.max { $0.count < $1.count } ?? []
    if plain.count >= screenKeyLength || plain.count == anchor.count { return [Array(plain)] }
    // The longest stretch with few enough pair letters to spell out.
    var best = 0..<0, from = 0, pairs = 0
    for to in anchor.indices {
      if pairsByMerged[anchor[to]] != nil { pairs += 1 }
      while pairs > screenKeyPairs {
        if pairsByMerged[anchor[from]] != nil { pairs -= 1 }
        from += 1
      }
      if to + 1 - from > best.count { best = from..<to + 1 }
    }
    return anchor[best].reduce(into: [[]]) { keys, byte in
      let spelled = keys.map { $0 + [byte] }
      keys = pairsByMerged[byte].map { pair in spelled + keys.map { $0 + pair } } ?? spelled
    }
  }

  /// Which terms (by index) appear in `text`. `allowsEdits` also accepts near misses; it is much
  /// slower, so it is for the few lines on screen, not for reading through results.
  func matchedTerms(in text: String, allowsEdits: Bool = false) -> Set<Int> {
    guard !terms.isEmpty else { return [] }
    // The look-alikes OCR mixes up are letters and digits, so folding the whole text to their one
    // form leaves its words where they were.
    let folded = canonical(Self.normalized(text))
    // Most lines hold none of the words, which this tells far sooner than splitting them does.
    if !allowsEdits {
      guard terms.contains(where: { Self.holds(folded, $0.anchor) }) else { return [] }
    }
    let words = Self.words(in: folded).map { folded[$0] }
    guard !words.isEmpty else { return [] }
    var joined: String?
    var found = Set<Int>()
    for (index, term) in terms.enumerated() {
      if let phrase = term.phrase {
        let spaced = joined ?? " " + words.joined(separator: " ") + " "
        joined = spaced
        if spaced.contains(" \(phrase) ") { found.insert(index) }
      } else if words.contains(where: { matches($0, term, allowsEdits: allowsEdits) }) {
        found.insert(index)
      }
    }
    return found
  }

  /// The words of `text` to emphasise.
  func ranges(in text: String) -> [Range<String.Index>] {
    let spans = Self.words(in: text)
    let words = spans.map { canonical(Self.normalized(String(text[$0]))) }
    var hit = [Bool](repeating: false, count: words.count)
    for term in terms {
      if let phrase = term.phrase {
        let parts = phrase.split(separator: " ").map(String.init)
        guard !parts.isEmpty, words.count >= parts.count else { continue }
        for start in 0...(words.count - parts.count) where Array(words[start..<start + parts.count]) == parts {
          for offset in 0..<parts.count { hit[start + offset] = true }
        }
      } else {
        for (index, word) in words.enumerated() where matches(word, term, allowsEdits: false) { hit[index] = true }
      }
    }
    return zip(spans, hit).filter(\.1).map(\.0)
  }

  private func canonical(_ word: String) -> String {
    forgivesOCR ? Self.canonical(word) : word
  }

  private func matches(_ word: some StringProtocol, _ term: Term, allowsEdits: Bool) -> Bool {
    if word == term.word { return true }
    if let prefix = term.prefix, word.hasPrefix(prefix) { return true }
    return allowsEdits && term.maxEdits > 0 && Self.isWithin(term.maxEdits, term.word, String(word))
  }

  /// The prefix length that is enough, and the typos forgiven, for a word of `length`.
  private static func leniency(_ length: Int, _ fuzziness: SettingsStore.Fuzziness) -> (Int?, Int) {
    guard length > 2, fuzziness != .off else { return (nil, 0) }
    switch fuzziness {
    case .off: return (nil, 0)
    case .low: return (length, length >= 6 ? 1 : 0)
    case .medium: return (max(3, Int((Double(length) * 0.70).rounded(.up))), 1)
    case .high: return (max(3, Int((Double(length) * 0.60).rounded(.up))), length >= 8 ? 2 : 1)
    }
  }

  /// Lower case without accents.
  static func normalized(_ text: String) -> String {
    // Nearly all screen text is ASCII, where lower-casing is all there is to do and far cheaper.
    if text.utf8.allSatisfy({ $0 < 0x80 }) { return text.lowercased() }
    var folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    folded.makeContiguousUTF8()
    return folded
  }

  /// One form for the characters OCR mixes up (the pairs `OCRConfusion` expands).
  static func canonical(_ word: String) -> String {
    var word = word
    // Over bytes: every character replaced is ASCII, and the result is never longer.
    return word.withUTF8 { bytes in
      String(unsafeUninitializedCapacity: bytes.count) { out in
        var read = 0, written = 0
        while read < bytes.count {
          let (byte, used) = oneForm(bytes[read], then: read + 1 < bytes.count ? bytes[read + 1] : 0)
          out[written] = byte
          written += 1
          read += used
        }
        return written
      }
    }
  }

  /// The byte that stands for `first`, or for the pair it makes with `second`, and how many
  /// bytes that takes up.
  private static func oneForm(_ first: UInt8, then second: UInt8) -> (UInt8, Int) {
    switch first {
    case UInt8(ascii: "r") where second == UInt8(ascii: "n"): return (UInt8(ascii: "m"), 2)
    case UInt8(ascii: "v") where second == UInt8(ascii: "v"): return (UInt8(ascii: "w"), 2)
    case UInt8(ascii: "c") where second == UInt8(ascii: "l"): return (UInt8(ascii: "d"), 2)
    case UInt8(ascii: "l"), UInt8(ascii: "1"): return (UInt8(ascii: "i"), 1)
    case UInt8(ascii: "0"): return (UInt8(ascii: "o"), 1)
    default: return (first, 1)
    }
  }

  private static func holds(_ text: String, _ part: String) -> Bool {
    var text = text, part = part
    return text.withUTF8 { whole in
      part.withUTF8 { sought in memmem(whole.baseAddress, whole.count, sought.baseAddress, sought.count) != nil }
    }
  }

  /// Runs of letters and digits.
  static func words(in text: String) -> [Range<String.Index>] {
    if let spans = asciiWords(in: text) { return spans }
    var spans: [Range<String.Index>] = []
    var start: String.Index?
    var index = text.startIndex
    while index < text.endIndex {
      let isPart = text[index].isLetter || text[index].isNumber
      if isPart, start == nil { start = index }
      if !isPart, let from = start {
        spans.append(from..<index)
        start = nil
      }
      index = text.index(after: index)
    }
    if let start { spans.append(start..<text.endIndex) }
    return spans
  }

  /// The same over bytes, for text that is all ASCII, where a letter or digit is one byte and
  /// telling them needs no Unicode tables. Nil for any other text.
  private static func asciiWords(in text: String) -> [Range<String.Index>]? {
    let bytes = text.utf8
    var spans: [Range<String.Index>] = []
    var start: String.Index?
    var index = bytes.startIndex
    while index < bytes.endIndex {
      let byte = bytes[index]
      guard byte < 0x80 else { return nil }
      let letter = byte | 0x20
      let isPart = (byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")) || (letter >= UInt8(ascii: "a") && letter <= UInt8(ascii: "z"))
      if isPart, start == nil { start = index }
      if !isPart, let from = start {
        spans.append(from..<index)
        start = nil
      }
      bytes.formIndex(after: &index)
    }
    if let start { spans.append(start..<text.endIndex) }
    return spans
  }

  /// Whether `a` becomes `b` in at most `limit` single-character edits.
  private static func isWithin(_ limit: Int, _ a: String, _ b: String) -> Bool {
    let x = Array(a), y = Array(b)
    guard !x.isEmpty, abs(x.count - y.count) <= limit else { return false }
    var previous = Array(0...y.count)
    var current = previous
    for i in 1...x.count {
      current[0] = i
      var smallest = i
      for j in stride(from: 1, through: y.count, by: 1) {
        current[j] = min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
        smallest = min(smallest, current[j])
      }
      if smallest > limit { return false }
      swap(&previous, &current)
    }
    return previous[y.count] <= limit
  }
}
