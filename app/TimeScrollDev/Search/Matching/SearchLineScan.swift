import Foundation

/// A screen's text split into lines, with the ones that could hold a searched word marked, without
/// making a string for each line. Reading through search results looks at every line of every
/// matching screen, and nearly all of them hold none of the words.
struct SearchLineScan {
  /// Byte ranges in the text of its non-empty lines, in order.
  let lines: [Range<Int>]
  /// For each line, whether it could hold a word. A line marked false holds none; one marked true
  /// has to be read to know.
  let couldMatch: [Bool]

  /// Nil for text that isn't plain ASCII in its first `limit` lines, or not stored contiguously;
  /// that is read line by line as strings instead.
  init?(_ text: String, limit: Int, screen: SearchLineScreen) {
    let scanned = text.utf8.withContiguousStorageIfAvailable { bytes -> ([Range<Int>], [Bool])? in
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: max(1, bytes.count)) { folded in
        Self.scan(bytes, into: folded, limit: limit, screen: screen)
      }
    }
    guard let found = scanned ?? nil else { return nil }
    (lines, couldMatch) = found
  }

  /// The line at `range` as a string.
  static func line(_ range: Range<Int>, of text: String) -> String {
    text.utf8.withContiguousStorageIfAvailable { String(decoding: $0[range], as: UTF8.self) } ?? ""
  }

  /// Folds the text byte for byte, so places in the folded copy are places in the text, and notes
  /// where the lines are on the way. Then each key is looked for through all of it: a key has no
  /// line break in it, so wherever it is found lies within one line.
  private static func scan(_ bytes: UnsafeBufferPointer<UInt8>, into folded: UnsafeMutableBufferPointer<UInt8>,
                           limit: Int, screen: SearchLineScreen) -> ([Range<Int>], [Bool])? {
    var lines: [Range<Int>] = []
    lines.reserveCapacity(64)
    var lineStart = 0, read = 0, every: UInt8 = 0
    screen.fold.withUnsafeBufferPointer { fold in
      while read < bytes.count, lines.count < limit {
        let byte = bytes[read]
        folded[read] = fold[Int(byte)]
        every |= byte
        // Line feed, vertical tab, form feed and carriage return are the ASCII line breaks.
        if byte &- 0x0A < 4 {
          if read > lineStart { lines.append(lineStart..<read) }
          lineStart = read + 1
        }
        read += 1
      }
    }
    // What follows the lines read is not looked at, whatever it holds.
    guard every < 0x80 else { return nil }
    if read > lineStart, lines.count < limit { lines.append(lineStart..<read) }
    var couldMatch = [Bool](repeating: false, count: lines.count)
    guard !lines.isEmpty else { return (lines, couldMatch) }
    guard !screen.rulesNothingOut else { return (lines, [Bool](repeating: true, count: lines.count)) }
    mark(&couldMatch, linesHolding: screen, in: UnsafeBufferPointer(rebasing: folded[..<read]), lines: lines)
    return (lines, couldMatch)
  }

  /// One pass for all the keys: most bytes start none of them, which a table tells at once.
  private static func mark(_ couldMatch: inout [Bool], linesHolding screen: SearchLineScreen,
                           in folded: UnsafeBufferPointer<UInt8>, lines: [Range<Int>]) {
    screen.starts.withUnsafeBufferPointer { starts in
      var index = 0, line = 0
      while index < folded.count {
        guard starts[Int(folded[index])], screen.holdsKey(at: index, in: folded) else {
          index += 1
          continue
        }
        while lines[line].upperBound <= index { line += 1 }
        couldMatch[line] = true
        // The rest of this line can only say the same.
        index = lines[line].upperBound
      }
    }
  }
}
