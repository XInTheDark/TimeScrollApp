import Foundation

/// What to look for among pages, files and windows. Punctuation is kept, unlike in text search,
/// so "github.com/pull" finds that address.
struct TimeWarpSearchQuery: Equatable, Sendable {
  static let maxTerms = 8

  /// Words and quoted phrases; every one must appear in the address, path or title.
  let terms: [String]
  var appBundleIds: [String] = []
  var startMs: Int64?
  var endMs: Int64?

  init(_ text: String, appBundleIds: [String] = [], startMs: Int64? = nil, endMs: Int64? = nil) {
    terms = Self.terms(in: text)
    self.appBundleIds = appBundleIds
    self.startMs = startMs
    self.endMs = endMs
  }

  static func terms(in text: String) -> [String] {
    var terms: [String] = []
    var current = ""
    var isQuoted = false
    func finish() {
      let term = current.trimmingCharacters(in: .whitespaces)
      if !term.isEmpty { terms.append(term) }
      current = ""
    }
    for character in text {
      if character == "\"" {
        finish()
        isQuoted.toggle()
      } else if character.isWhitespace, !isQuoted {
        finish()
      } else {
        current.append(character)
      }
    }
    finish()
    return Array(terms.prefix(maxTerms))
  }

  /// A `LIKE` pattern matching `term` anywhere, with its own wildcards taken literally.
  static func pattern(_ term: String) -> String {
    let escaped = term.replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: "%", with: "\\%")
      .replacingOccurrences(of: "_", with: "\\_")
    return "%\(escaped)%"
  }
}
