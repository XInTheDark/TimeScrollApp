import Foundation

/// What a matched line says, for telling whether two screens show the same match. Text read from
/// the screen wobbles between frames, so long lines may differ by a word; numbers must agree.
struct SearchLineFingerprint: Equatable, Sendable {
  let words: Set<String>

  init(words: Set<String>) {
    self.words = words
  }

  /// A line this short says too little on its own, so it is read together with its neighbours.
  static func readsNeighbours(of line: String) -> Bool {
    line.trimmingCharacters(in: .whitespaces).count < SearchMatchedLine.shortLine
  }

  init(lines: [String], at index: Int) {
    let range = Self.readsNeighbours(of: lines[index]) ? max(0, index - 1)...min(lines.count - 1, index + 1) : index...index
    var words = Set<String>()
    for line in lines[range] {
      let folded = SearchTermMatcher.normalized(line)
      for span in SearchTermMatcher.words(in: folded) { words.insert(String(folded[span])) }
    }
    self.words = words
  }

  /// The words holding digits, which two screens of one match must share.
  var numbers: Set<String> { words.filter { $0.contains(where: \.isNumber) } }

  func isSame(as other: SearchLineFingerprint) -> Bool {
    if words == other.words { return true }
    let (few, many) = words.count <= other.words.count ? (words, other.words) : (other.words, words)
    // The words in common must be 85% of all the words, so lengths far apart settle it at once.
    guard few.count * 100 >= many.count * 85 else { return false }
    var shared = few.count
    for word in few where !many.contains(word) {
      shared -= 1
      guard !word.contains(where: \.isNumber), shared * 100 >= many.count * 85 else { return false }
    }
    guard shared * 100 >= (few.count + many.count - shared) * 85 else { return false }
    return many.allSatisfy { few.contains($0) || !$0.contains(where: \.isNumber) }
  }
}
