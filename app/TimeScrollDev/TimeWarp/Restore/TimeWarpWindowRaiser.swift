import AppKit
import ApplicationServices

/// Brings an app forward with the window that has a recorded title. If no window has it any more,
/// the app is still opened.
enum TimeWarpWindowRaiser {
  static func raise(app url: URL, bundleId: String, title: String) async -> Bool {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = true
    guard let app = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration) else { return false }
    let pid = app.processIdentifier
    let name = app.localizedName
    await Task.detached(priority: .userInitiated) {
      let match = TimeWarpWindowReader.windows(pid: pid).first { window in
        TimeWarpWindowTitle.clean(TimeWarpWindowReader.facts(of: window).title, appName: name) == title
      }
      if let match { AXUIElementPerformAction(match, kAXRaiseAction as CFString) }
    }.value
    return true
  }
}
