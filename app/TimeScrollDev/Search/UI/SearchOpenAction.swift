import AppKit

/// Opening and copying what a result points at.
@MainActor
enum SearchOpenAction {
  static func title(_ item: TimeWarpSearchHit, isOnlyAction: Bool) -> String {
    let verb: String
    switch item.kind {
    case .page: verb = "Open Page"
    case .document: verb = "Open File"
    case .folder: verb = "Open Folder"
    case .window, .app, .warpPoint: verb = "Show Window"
    }
    return isOnlyAction ? "\(verb) ↩" : "\(verb) ⌘O"
  }

  static func open(_ item: TimeWarpSearchHit) {
    Task {
      let result = await TimeWarpLauncher.open([item.planItem], inNewWindow: false)
      if result.opened == 0, result.alreadyOpen == 0 { ActionFailureAlert.show("It couldn’t be opened") }
    }
  }

  static func copy(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
  }

  static func copyImage(_ screen: SnapshotMeta) {
    Task {
      let image = await Task.detached(priority: .userInitiated) {
        FrameBox(image: SnapshotFrameImage.load(path: screen.path, startedAtMs: screen.startedAtMs))
      }.value.image
      guard let image else { return ActionFailureAlert.show(SnapshotActions.imageUnavailable) }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.writeObjects([image])
    }
  }

  private struct FrameBox: @unchecked Sendable {
    let image: NSImage?
  }
}
