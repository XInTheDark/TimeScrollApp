import CoreGraphics

/// Finds a query's words among a screen's text boxes. Boxes are in 0...1 with the origin at the
/// bottom left, as Vision reports them.
enum SearchBoxMatcher {
  /// Boxes starting this high are the menu bar.
  static let menuBarTop: CGFloat = 0.965
  /// Boxes starting this high may be a window's title bar or tabs.
  static let titleBarTop: CGFloat = 0.88

  /// Every box holding one of the words, for highlighting.
  static func matches(in boxes: [DB.OCRBoxRow], matcher: SearchTermMatcher) -> [CGRect] {
    guard !matcher.isEmpty else { return [] }
    var seen = Set<Key>()
    return boxes.compactMap { box in
      guard !matcher.matchedTerms(in: box.text, allowsEdits: true).isEmpty, seen.insert(Key(box.rect)).inserted else { return nil }
      return box.rect
    }
  }

  /// The box to show: most words together, in the content rather than the menu, address or title
  /// bar.
  static func best(in boxes: [DB.OCRBoxRow], matcher: SearchTermMatcher, chrome: SearchChrome = .none) -> CGRect? {
    guard !matcher.isEmpty else { return nil }
    var best: (rect: CGRect, score: Int)?
    for box in boxes {
      let terms = matcher.matchedTerms(in: box.text, allowsEdits: true).count
      guard terms > 0 else { continue }
      let text = SearchTermMatcher.normalized(box.text)
      let isBar = box.rect.minY >= menuBarTop || chrome.isAddress(text)
        || (box.rect.minY >= titleBarTop && chrome.isTitleBar(text))
      let score = terms * 2 + (isBar ? 0 : 1)
      if score > (best?.score ?? 0) { best = (box.rect, score) }
    }
    return best?.rect
  }

  /// Both OCR and Accessibility can report the same line; positions are compared to a thousandth.
  private struct Key: Hashable {
    let x, y, width, height: Int

    init(_ rect: CGRect) {
      x = Int((rect.minX * 1000).rounded())
      y = Int((rect.minY * 1000).rounded())
      width = Int((rect.width * 1000).rounded())
      height = Int((rect.height * 1000).rounded())
    }
  }
}
