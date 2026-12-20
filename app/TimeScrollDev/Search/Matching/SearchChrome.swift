/// A page's address and title, which the bars around its content repeat. A match there says
/// nothing the row's own title doesn't.
struct SearchChrome: Equatable, Sendable {
  /// Normalized, without the scheme.
  private let address: String
  private let title: String

  static let none = SearchChrome(address: "", title: "")

  init(address: String, title: String) {
    var shown = SearchTermMatcher.normalized(address)
    for prefix in ["https://", "http://", "file://", "www."] where shown.hasPrefix(prefix) {
      shown.removeFirst(prefix.count)
    }
    self.address = shown
    self.title = SearchTermMatcher.normalized(title)
  }

  init(_ item: TimeWarpSearchHit?) {
    guard let item else { self = .none; return }
    // A window item's value is its title.
    let hasAddress = item.kind != .window
    self.init(address: hasAddress ? item.value : "", title: item.title ?? (hasAddress ? "" : item.value))
  }

  /// `text` (normalized) is the address bar, or the path written out.
  func isAddress(_ text: String) -> Bool {
    guard !address.isEmpty, !text.isEmpty else { return false }
    return text.contains(address) || (address.contains(text) && text.count * 2 >= address.count)
  }

  /// `text` is exactly the title.
  func isTitle(_ text: String) -> Bool {
    !title.isEmpty && text == title
  }

  /// `text` could be a title bar or tab: the title, in part or with more around it. Only meaningful
  /// at the top of a window; further down, a heading that repeats the title is content.
  func isTitleBar(_ text: String) -> Bool {
    guard !title.isEmpty, !text.isEmpty else { return false }
    return title.contains(text) || text.contains(title)
  }
}
