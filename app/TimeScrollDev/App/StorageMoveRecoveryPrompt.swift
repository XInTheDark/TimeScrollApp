import AppKit
import SwiftUI

/// Asks what to do about a storage move that was cut short (see `StorageMoveRecovery`), carries
/// the answer out, and says so if it could not.
@MainActor
final class StorageMoveRecoveryPrompt {
  static let shared = StorageMoveRecoveryPrompt()
  private init() {}

  /// What launch held back until storage is usable again; run once, when it is.
  var whenResolved: (@MainActor () -> Void)?
  private var progressPanel: NSPanel?
  private var isFinishing = false

  /// `completion` runs after the prompt and anything it started are over, whatever the outcome.
  func present(completion: (@MainActor () -> Void)? = nil) {
    guard !isFinishing else { return }
    guard let move = StorageMoveRecovery.interruptedMove else {
      resolved()
      completion?()
      return
    }
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Moving your data didn’t finish"
    alert.informativeText = """
    TimeScroll was closed while moving your data to:
    \(Self.shown(move.newRoot))

    Part of it is there, and part is still in:
    \(Self.shown(move.oldRoot))

    Recording and your history stay off until the move is finished.
    """
    alert.addButton(withTitle: "Finish Moving")
    // Escape leaves things as they are.
    alert.addButton(withTitle: "Not Now").keyEquivalent = "\u{1b}"
    alert.addButton(withTitle: "Stay in the Old Folder…")
    switch alert.runModal() {
    case .alertFirstButtonReturn:
      finish(completion: completion)
    case .alertThirdButtonReturn:
      if confirmStaying() {
        StorageMigrationManager.shared.abandonInterruptedMove()
        resolved()
      }
      completion?()
    default:
      completion?()
    }
  }

  private func finish(completion: (@MainActor () -> Void)?) {
    isFinishing = true
    showProgress()
    Task { @MainActor in
      let problem = await StorageMigrationManager.shared.finishInterruptedMove()
      hideProgress()
      isFinishing = false
      if let problem {
        ActionFailureAlert.show("The move couldn’t be finished", detail: problem)
      } else {
        resolved()
      }
      completion?()
    }
  }

  private func confirmStaying() -> Bool {
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = "Stay in the old folder?"
    alert.informativeText = "What was already moved stays in the new folder and won’t appear in TimeScroll. If the database is among it, TimeScroll starts with an empty history here."
    alert.addButton(withTitle: "Cancel")
    alert.addButton(withTitle: "Stay in the Old Folder").hasDestructiveAction = true
    return alert.runModal() == .alertSecondButtonReturn
  }

  private func resolved() {
    let pending = whenResolved
    whenResolved = nil
    pending?()
  }

  private static func shown(_ path: String) -> String {
    (path as NSString).abbreviatingWithTildeInPath
  }

  // MARK: Progress

  private func showProgress() {
    let content = HStack(spacing: 10) {
      ProgressView().controlSize(.small)
      Text("Moving your data to its new folder…")
    }
    .padding(20)
    .frame(width: 340, alignment: .leading)
    let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 340, height: 64), styleMask: [.titled],
                        backing: .buffered, defer: false)
    panel.title = "TimeScroll"
    panel.isReleasedWhenClosed = false
    panel.contentView = NSHostingView(rootView: content)
    panel.center()
    panel.makeKeyAndOrderFront(nil)
    progressPanel = panel
  }

  private func hideProgress() {
    progressPanel?.orderOut(nil)
    progressPanel = nil
  }
}
