import AppKit
import Combine
import SwiftUI

/// The Warp Points window. One at a time; presenting again picks the asked-for point.
@MainActor
final class TimeWarpPointsWindowController: NSWindowController {
  static let shared = TimeWarpPointsWindowController()
  private let model = TimeWarpPointsModel()
  private var vaultObservation: AnyCancellable?
  private var changeObservation: AnyCancellable?

  /// `timeMs` selects the point made then.
  func present(timeMs: Int64? = nil) {
    guard TimeWarpSheetModel.vaultIsOpen() else {
      VaultLockedAlert.show(purpose: "see your Warp points") { [weak self] in self?.present(timeMs: timeMs) }
      return
    }
    model.reload(selectTime: timeMs)
    NSApp.setActivationPolicy(.regular)
    showWindow(nil)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  init() {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 540),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable],
                          backing: .buffered, defer: true)
    window.title = "Warp Points"
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 680, height: 440)
    super.init(window: window)
    window.contentViewController = NSHostingController(rootView: TimeWarpPointsView(model: model))
    window.setContentSize(NSSize(width: 780, height: 540))
    window.setFrameAutosaveName("TimeWarpPointsWindow")
    window.center()
    observe()
  }

  required init?(coder: NSCoder) { nil }

  private func observe() {
    changeObservation = NotificationCenter.default.publisher(for: TimeWarpSettings.warpPointsChangedNotification)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] _ in
        guard let self, self.window?.isVisible == true else { return }
        self.model.reload()
      }
    // Locking the vault hides what was loaded from it.
    let vault = VaultManager.shared
    vaultObservation = vault.$isUnlocked.combineLatest(vault.$isVaultEnabled)
      .receive(on: DispatchQueue.main)
      .sink { [weak self] unlocked, enabled in
        guard let self, enabled && !unlocked else { return }
        self.model.lock()
        self.window?.close()
      }
  }
}
