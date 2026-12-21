import AppKit
import ApplicationServices
import Foundation

/// Puts a Warp point's windows back where they were, reopening what has been closed. Windows that
/// are not part of it stay where they are. Runs off the main thread.
enum TimeWarpWorkspaceRestorer {
  struct Result: Equatable, Sendable {
    var restored = 0
    var notRestored = 0
    /// Nothing was tried: windows can't be found or moved without Accessibility access.
    var needsAccessibility = false
  }

  static func restore(_ windows: [TimeWarpWorkspace.Window],
                      isTrusted: () -> Bool = { AXIsProcessTrusted() }) async -> Result {
    // Without Accessibility no open window can be seen, so every saved one would look closed and
    // be opened again, and none of them could be moved.
    guard isTrusted() else {
      return Result(restored: 0, notRestored: windows.count, needsAccessibility: true)
    }
    let displays = TimeWarpDisplay.current()
    let usable = await MainActor.run { TimeWarpUsableFrames.current() }
    var claimed: [AXUIElement] = []
    var result = Result()
    // Windows still showing what they did are matched first, so no other saved window takes them.
    var matched: [Int: AXUIElement] = [:]
    for window in windows {
      guard let element = TimeWarpRestoreTarget.existing(window, claimed: claimed) else { continue }
      matched[window.id] = element
      claimed.append(element)
    }
    // Back to front, so raising each in turn leaves the saved stacking.
    for window in windows.sorted(by: { $0.id > $1.id }) {
      var element = matched[window.id]
      if element == nil {
        element = await TimeWarpRestoreTarget.replacement(for: window, claimed: claimed)
        element.map { claimed.append($0) }
      }
      guard let element else {
        result.notRestored += 1
        continue
      }
      // Full-screen windows have their own Space; moving them would only fight it.
      if !window.isFullScreen, !TimeWarpAXWindow.isFullScreen(element) {
        TimeWarpAXWindow.move(element, to: TimeWarpRestoreLayout.frame(for: window, displays: displays, usable: usable))
      }
      TimeWarpAXWindow.raise(element)
      await activate(element)
      result.restored += 1
    }
    return result
  }

  @MainActor
  private static func activate(_ window: AXUIElement) {
    var pid: pid_t = 0
    guard AXUIElementGetPid(window, &pid) == .success, let app = NSRunningApplication(processIdentifier: pid) else { return }
    NSApp.yieldActivation(to: app)
    app.activate(from: .current)
  }
}
