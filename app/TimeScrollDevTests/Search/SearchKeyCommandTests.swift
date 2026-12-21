import AppKit
import Testing
@testable import TimeScroll

struct SearchKeyCommandTests {
  private func results(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = [], typing: Bool = false) -> SearchKeyCommand? {
    // Arrow keys arrive with the function and number pad flags set.
    SearchKeyCommand.inResults(keyCode: keyCode, modifiers: modifiers.union(.numericPad), isTyping: typing)
  }

  @Test func keysMoveThroughResultsAndScreens() {
    #expect(results(125) == .nextResult)
    #expect(results(126) == .previousResult)
    #expect(results(123) == .newerScreen)
    #expect(results(124) == .olderScreen)
    #expect(results(49) == .zoom)
    #expect(results(36) == .activate)
    #expect(results(53) == .back)
    #expect(results(31, .command) == .openItem)
    #expect(results(8, .command) == .copyText)
    #expect(results(51) == nil)
    #expect(results(125, .option) == nil)
  }

  /// Return searches for what is typed; once the results are for exactly that, it opens the
  /// selected one instead of running the same search again.
  @Test func returnOpensTheSelectedResultOnceTheTypedSearchIsShowing() {
    func typed(_ keyCode: UInt16, _ modifiers: NSEvent.ModifierFlags = []) -> SearchKeyCommand? {
      SearchKeyCommand.inResults(keyCode: keyCode, modifiers: modifiers, isTyping: true, showsTypedSearch: true)
    }
    #expect(typed(36) == .activate)
    #expect(typed(76) == .activate)
    // The other keys still belong to the text field.
    for key: UInt16 in [123, 124, 49] { #expect(typed(key) == nil) }
    #expect(typed(36, .command) == nil)
    #expect(typed(8, .command) == nil)
  }

  @Test func typingKeepsEverythingButUpDownAndEscape() {
    #expect(results(125, typing: true) == .nextResult)
    #expect(results(53, typing: true) == .back)
    for key: UInt16 in [123, 124, 49, 36] { #expect(results(key, typing: true) == nil) }
    #expect(results(8, .command, typing: true) == nil)
  }

  @Test func onTheTimelineOnlyReturningAndNextResultAreTaken() {
    #expect(SearchKeyCommand.inTimeline(keyCode: 5, modifiers: .command, isTyping: false) == .nextResult)
    #expect(SearchKeyCommand.inTimeline(keyCode: 5, modifiers: [.command, .shift], isTyping: true) == .previousResult)
    #expect(SearchKeyCommand.inTimeline(keyCode: 53, modifiers: [], isTyping: false) == .back)
    #expect(SearchKeyCommand.inTimeline(keyCode: 53, modifiers: [], isTyping: true) == nil)
    #expect(SearchKeyCommand.inTimeline(keyCode: 123, modifiers: [], isTyping: false) == nil)
  }
}
