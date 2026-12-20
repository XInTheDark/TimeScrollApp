import AppKit

extension AppDelegate {
  func application(_ application: NSApplication, open urls: [URL]) {
    guard !TestHostEnvironment.isRunningUnitTests else { return }
    for url in urls {
      Task { await DeepLinkHandler.shared.open(url) }
    }
  }
}
