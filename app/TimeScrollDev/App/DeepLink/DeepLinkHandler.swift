import AppKit
import Combine

/// Opens `timescroll://` links: shows the main window on the screen capture nearest the link's
/// time. It never unlocks the vault. A link that arrives before the app has launched or while
/// the vault is locked waits, in memory only, and a newer link replaces it.
@MainActor
final class DeepLinkHandler {
  static let shared: DeepLinkHandler = {
    let handler = DeepLinkHandler(
      isDatabaseAvailable: { !VaultManager.shared.isVaultEnabled || VaultManager.shared.isUnlocked },
      find: { timeMs in
        guard let id = (try? DB.shared.screenCaptureNearest(toMs: timeMs))?.id else { return nil }
        return try? DB.shared.snapshotMetaById(id)
      },
      show: { TimelineJumpRequest.shared.show($0) },
      showWindow: { (NSApp.delegate as? AppDelegate)?.showMainWindow() })
    handler.unlockObservation = VaultManager.shared.$isUnlocked.removeDuplicates().filter { $0 }.sink { [weak handler] _ in
      Task { @MainActor in await handler?.databaseBecameAvailable() }
    }
    return handler
  }()

  private(set) var pendingTimeMs: Int64?
  private var isAppReady = false
  private var lookup: UInt64 = 0
  private var unlockObservation: AnyCancellable?

  private let isDatabaseAvailable: () -> Bool
  private let find: @Sendable (Int64) async -> SnapshotMeta?
  private let show: (SnapshotMeta) -> Void
  private let showWindow: () -> Void
  private let nowMs: () -> Int64

  init(isDatabaseAvailable: @escaping () -> Bool,
       find: @escaping @Sendable (Int64) async -> SnapshotMeta?,
       show: @escaping (SnapshotMeta) -> Void,
       showWindow: @escaping () -> Void,
       nowMs: @escaping () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
    self.isDatabaseAvailable = isDatabaseAvailable
    self.find = find
    self.show = show
    self.showWindow = showWindow
    self.nowMs = nowMs
  }

  /// Anything that is not a valid link is ignored.
  func open(_ url: URL) async {
    guard case let .moment(timeMs) = TimeScrollLink(url: url, nowMs: nowMs()) else { return }
    pendingTimeMs = timeMs
    guard isAppReady else { return }
    await present()
  }

  /// Launch has finished: the main window and the vault state can be used.
  func appBecameReady() async {
    isAppReady = true
    guard pendingTimeMs != nil else { return }
    await present()
  }

  func databaseBecameAvailable() async {
    guard isAppReady else { return }
    await resolve()
  }

  /// With the vault locked this shows the locked view; the moment follows after an unlock.
  private func present() async {
    showWindow()
    await resolve()
  }

  private func resolve() async {
    guard let timeMs = pendingTimeMs, isDatabaseAvailable() else { return }
    lookup &+= 1
    let mine = lookup
    let snapshot = await find(timeMs)
    // A newer link, or the same one resolved by another path, has taken over.
    guard mine == lookup, pendingTimeMs == timeMs else { return }
    pendingTimeMs = nil
    if let snapshot { show(snapshot) }
  }
}
