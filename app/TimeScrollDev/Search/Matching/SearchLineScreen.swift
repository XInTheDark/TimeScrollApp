import Foundation

/// What `SearchLineScan` looks for in a screen's text, worked out once for a search: how each
/// byte is folded, and the keys, arranged so that the keys a byte could start are found at once.
struct SearchLineScreen: Hashable, Sendable {
  /// What each byte is folded to before it is compared.
  let fold: [UInt8]
  /// Whether a byte starts any key.
  let starts: [Bool]
  /// True when a key is empty, which every line holds.
  let rulesNothingOut: Bool

  /// The keys end to end, those with the same first byte together.
  private let bytes: [UInt8]
  /// Where each key is in `bytes`.
  private let spans: [Range<Int>]
  /// For each first byte, which of `spans` start with it: `groups[byte]..<groups[byte + 1]`.
  private let groups: [Int]

  /// A line could match when it holds any of `keys` once folded.
  init(keys: [[UInt8]], fold: [UInt8]) {
    self.fold = fold
    rulesNothingOut = keys.contains(where: \.isEmpty)
    let sorted = Set(keys.filter { !$0.isEmpty }).sorted { $0.lexicographicallyPrecedes($1) }
    var bytes: [UInt8] = [], spans: [Range<Int>] = []
    var groups = [Int](repeating: 0, count: 257), starts = [Bool](repeating: false, count: 256)
    for key in sorted {
      spans.append(bytes.count..<bytes.count + key.count)
      bytes += key
      groups[Int(key[0]) + 1] += 1
      starts[Int(key[0])] = true
    }
    for byte in 1...256 { groups[byte] += groups[byte - 1] }
    (self.bytes, self.spans, self.groups, self.starts) = (bytes, spans, groups, starts)
  }

  /// Whether a key is at `index` of `folded`. Only worth asking where `starts` says so.
  func holdsKey(at index: Int, in folded: UnsafeBufferPointer<UInt8>) -> Bool {
    let first = Int(folded[index])
    for span in spans[groups[first]..<groups[first + 1]] where index + span.count <= folded.count {
      var offset = 1
      while offset < span.count, folded[index + offset] == bytes[span.lowerBound + offset] { offset += 1 }
      if offset == span.count { return true }
    }
    return false
  }
}
