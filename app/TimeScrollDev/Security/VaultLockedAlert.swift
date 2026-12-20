import AppKit

/// Shown when something needs the vault open: says so and offers to unlock, then carries on.
@MainActor
enum VaultLockedAlert {
  /// `purpose` finishes "Unlock it to …".
  static func show(purpose: String, then proceed: @escaping @MainActor () -> Void) {
    let alert = NSAlert()
    alert.messageText = "The vault is locked"
    alert.informativeText = "Unlock it to \(purpose)."
    alert.addButton(withTitle: "Unlock…")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate(ignoringOtherApps: true)
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    Task { @MainActor in
      await VaultManager.shared.unlock(presentingWindow: NSApp.keyWindow)
      if VaultManager.shared.isUnlocked { proceed() }
    }
  }
}
