import AppKit

/// What a key does while a search is open.
enum SearchKeyCommand: Equatable {
  case previousResult, nextResult
  case newerScreen, olderScreen
  case zoom, activate, openItem, copyText
  /// Out one level: leave the zoom, return to the results, or close the search.
  case back

  private enum Key {
    static let enter: UInt16 = 76, returnKey: UInt16 = 36, escape: UInt16 = 53, space: UInt16 = 49
    static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    static let c: UInt16 = 8, g: UInt16 = 5, o: UInt16 = 31
  }

  /// With the results showing. `isTyping` is true while a text field has the keyboard, which then
  /// keeps everything but moving through the results and closing them. Return there searches
  /// again, unless these results already are for what is typed (`showsTypedSearch`): then it
  /// opens the selected one, so Return twice goes from a query to its first result.
  static func inResults(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isTyping: Bool,
                        showsTypedSearch: Bool = false) -> SearchKeyCommand? {
    let held = modifiers.intersection([.command, .option, .control, .shift])
    if held == .command, !isTyping {
      return keyCode == Key.o ? .openItem : keyCode == Key.c ? .copyText : nil
    }
    guard held.isEmpty else { return nil }
    switch keyCode {
    case Key.up: return .previousResult
    case Key.down: return .nextResult
    case Key.escape: return .back
    case Key.left where !isTyping: return .newerScreen
    case Key.right where !isTyping: return .olderScreen
    case Key.space where !isTyping: return .zoom
    case Key.returnKey where !isTyping || showsTypedSearch, Key.enter where !isTyping || showsTypedSearch: return .activate
    default: return nil
    }
  }

  /// With one result open on the timeline, whose own keys keep working.
  static func inTimeline(keyCode: UInt16, modifiers: NSEvent.ModifierFlags, isTyping: Bool) -> SearchKeyCommand? {
    let held = modifiers.intersection([.command, .option, .control, .shift])
    if keyCode == Key.g {
      if held == .command { return .nextResult }
      if held == [.command, .shift] { return .previousResult }
    }
    return keyCode == Key.escape && held.isEmpty && !isTyping ? .back : nil
  }
}
