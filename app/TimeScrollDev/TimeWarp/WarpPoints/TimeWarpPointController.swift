import AppKit
import Foundation

/// Adds Warp points from the shortcut and the menu bar, and keeps the shortcut registered only
/// while Time Warp and the shortcut setting are on.
@MainActor
final class TimeWarpPointController: ObservableObject {
  static let shared = TimeWarpPointController()

  /// The shortcut is wanted, but another app has it.
  @Published private(set) var isShortcutTaken = false

  private lazy var hotKey = TimeWarpHotKey { [weak self] in self?.addWarpPoint() }
  private var panel: TimeWarpPointPanel?
  private var settingsToken: NSObjectProtocol?
  private var changesToken: NSObjectProtocol?

  func start() {
    guard settingsToken == nil else { return }
    settingsToken = NotificationCenter.default.addObserver(forName: TimeWarpSettings.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.updateHotKey() }
    }
    changesToken = NotificationCenter.default.addObserver(forName: TimeWarpSettings.warpPointsChangedNotification, object: nil, queue: .main) { _ in
      MainActor.assumeIsolated { TimeWarpPointMenu.shared.refresh() }
    }
    updateHotKey()
    TimeWarpPointMenu.shared.refresh()
  }

  /// Stores a point for this moment with every window, then asks for a name.
  func addWarpPoint() {
    let recorder = TimeWarpRecorder.shared
    let panel = panel ?? TimeWarpPointPanel()
    self.panel = panel
    guard recorder.isRecording else {
      panel.present(problem: "Warp points need TimeScroll to be recording the screen.")
      return
    }
    let atMs = TimeWarpRecorder.nowMs()
    let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let naming = TimeWarpPointNaming(rename: recorder.renameWarpPoint, discard: recorder.deleteWarpPoint)
    panel.present(naming)
    recorder.addWarpPoint(atMs: atMs, appBundleId: front, recorded: { id in
      Task { @MainActor in
        if let id {
          naming.recorded(id: id)
        } else {
          panel.present(problem: "This Warp point couldn’t be saved.")
        }
      }
    }, saved: { workspace in
      Task { @MainActor in
        panel.show(summary: TimeWarpPointText.summary(windows: workspace.windows.count, items: workspace.itemCount))
      }
    })
  }

  private func updateHotKey() {
    guard TimeWarpSettings.isEnabled() && TimeWarpSettings.warpPointShortcutEnabled() else {
      hotKey.unregister()
      isShortcutTaken = false
      return
    }
    isShortcutTaken = !hotKey.register()
  }
}
