import AppKit

/// Tells the user that something they asked for did not happen, on the window they are in.
@MainActor
enum ActionFailureAlert {
  static func show(_ message: String, detail: String = "", on window: NSWindow? = nil) {
    let window = window ?? NSApp.keyWindow
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = message
    alert.informativeText = detail
    alert.addButton(withTitle: "OK")
    if let window, window.isVisible {
      alert.beginSheetModal(for: window)
    } else {
      alert.runModal()
    }
  }
}
