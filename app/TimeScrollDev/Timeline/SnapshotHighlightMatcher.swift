import CoreGraphics
import Foundation

/// Matches search/find query terms against a snapshot's stored OCR bounding boxes.
/// Shared by single-display (`ZoomableImageView`) and multi-display (`MultiDisplayStageView`) stages.
enum SnapshotHighlightMatcher {
  static func matchingRects(for snapshotId: Int64,
                            query: String,
                            fuzziness: SettingsStore.Fuzziness,
                            intelligentAccuracy: Bool) -> [CGRect] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          let rows = try? DB.shared.boxesWithText(for: snapshotId, matchingContains: nil) else {
      return []
    }
    return matchingRects(in: rows,
                         query: trimmed,
                         fuzziness: fuzziness,
                         intelligentAccuracy: intelligentAccuracy)
  }

  static func matchingRects(in rows: [DB.OCRBoxRow],
                            query: String,
                            fuzziness: SettingsStore.Fuzziness,
                            intelligentAccuracy: Bool) -> [CGRect] {
    let parts = SearchQueryParser.parse(query).parts
    guard !parts.isEmpty else { return [] }

    let tokenNorms = parts.map { normalize($0.text) }.filter { !$0.isEmpty }
    guard !tokenNorms.isEmpty else { return [] }

    var all: [CGRect] = []
    for row in rows {
      let textNorm = normalize(row.text)
      for token in tokenNorms {
        let variants = intelligentAccuracy ? OCRConfusion.expand(token) : [token]
        if variants.contains(where: { matches(token: $0, inText: textNorm, fuzziness: fuzziness) }) {
          all.append(row.rect)
          break
        }
      }
    }

    var seen = Set<String>()
    return all.filter { r in
      let key = String(format: "%.3f_%.3f_%.3f_%.3f", r.origin.x, r.origin.y, r.size.width, r.size.height)
      return seen.insert(key).inserted
    }
  }

  private static func normalize(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
  }

  private static func splitWords(_ s: String) -> [String] {
    var words: [String] = []
    var current = ""
    for scalar in s.unicodeScalars {
      if CharacterSet.alphanumerics.contains(scalar) {
        current.unicodeScalars.append(scalar)
      } else if !current.isEmpty {
        words.append(current)
        current = ""
      }
    }
    if !current.isEmpty { words.append(current) }
    return words
  }

  private static func editDistanceLE(_ a: String, _ b: String, max d: Int) -> Bool {
    if a == b { return true }
    let na = a.count, nb = b.count
    if abs(na - nb) > d { return false }
    var prev = Array(0...nb)
    var cur = Array(repeating: 0, count: nb + 1)
    let xArr = Array(a)
    let yArr = Array(b)
    for i in 1...na {
      cur[0] = i
      let ac = xArr[i - 1]
      var rowMin = cur[0]
      for j in 1...nb {
        let cost = (ac == yArr[j - 1]) ? 0 : 1
        cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
        if cur[j] < rowMin { rowMin = cur[j] }
      }
      if rowMin > d { return false }
      swap(&prev, &cur)
    }
    return prev[nb] <= d
  }

  private static func matches(token t: String, inText boxText: String, fuzziness: SettingsStore.Fuzziness) -> Bool {
    let tn = t.count
    if tn == 0 { return false }
    let words = splitWords(boxText)
    if words.isEmpty { return false }
    let minPrefixLen: (Int) -> Int = { n in
      switch fuzziness {
      case .off: return n
      case .low: return n <= 5 ? n : max(3, n - 1)
      case .medium: return max(3, Int(ceil(Double(n) * 0.70)))
      case .high: return max(3, Int(ceil(Double(n) * 0.60)))
      }
    }
    let maxEdits: Int = {
      switch fuzziness {
      case .off: return 0
      case .low: return tn >= 6 ? 1 : 0
      case .medium: return 1
      case .high: return tn >= 8 ? 2 : 1
      }
    }()
    for w in words {
      let wn = w.count
      if tn <= 2 {
        if w == t { return true }
        continue
      }
      switch fuzziness {
      case .off:
        if w == t { return true }
      case .low:
        if w == t { return true }
        if wn >= tn, w.hasPrefix(t) { return true }
        if maxEdits > 0, editDistanceLE(t, w, max: maxEdits) { return true }
      case .medium, .high:
        let p = minPrefixLen(tn)
        let pref = String(t.prefix(p))
        if wn >= p, w.hasPrefix(pref) { return true }
        if maxEdits > 0, editDistanceLE(t, w, max: maxEdits) { return true }
      }
    }
    return false
  }
}
