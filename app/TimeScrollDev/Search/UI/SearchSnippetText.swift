import SwiftUI

/// A line with the searched words marked.
enum SearchSnippetText {
  static func attributed(_ line: String, matcher: SearchTermMatcher) -> AttributedString {
    var text = AttributedString(line)
    for range in matcher.ranges(in: line) {
      guard let marked = Range(range, in: text) else { continue }
      text[marked].inlinePresentationIntent = .stronglyEmphasized
      text[marked].backgroundColor = Color.yellow.opacity(0.3)
    }
    return text
  }
}
