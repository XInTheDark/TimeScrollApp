import AppKit

/// Asks before something that cannot be undone, as a sheet on the window it concerns.
@MainActor
enum ConfirmationAlert {
  /// With no window given, the sheet goes on the key window.
  static func askToDelete(_ message: String, detail: String, on window: NSWindow? = nil,
                          delete: @escaping @MainActor () -> Void) {
    let window = window ?? NSApp.keyWindow
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = message
    alert.informativeText = detail
    alert.addButton(withTitle: "Delete").hasDestructiveAction = true
    alert.addButton(withTitle: "Cancel")
    guard let window, window.isVisible else {
      if alert.runModal() == .alertFirstButtonReturn { delete() }
      return
    }
    alert.beginSheetModal(for: window) { response in
      MainActor.assumeIsolated { if response == .alertFirstButtonReturn { delete() } }
    }
  }

  static func askToDeleteSnapshot(on window: NSWindow? = nil, delete: @escaping @MainActor () -> Void) {
    askToDelete("Delete Snapshot?",
                detail: "This will permanently delete the selected snapshot from disk and remove it from the timeline.",
                on: window, delete: delete)
  }
}
