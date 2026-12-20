import Foundation

/// What the front window showed at one moment.
struct TimeWarpFrontObservation: Equatable {
  let appBundleId: String
  /// The page, file, folder or titled window in front, if one could be read.
  let item: TimeWarpItem?
  /// Nothing may be recorded: an excluded app, a private window, or a window not classified normal.
  let isBlocked: Bool
}

/// The app whose front window is read.
struct TimeWarpFrontApp: Sendable {
  let pid: pid_t
  let bundleId: String
  var name: String? = nil
  /// A normal app with a Dock icon, as opposed to a system agent or menu bar item.
  var isRegular = true
}

/// Reads the focused window of the front app. Runs on the recorder's queue; every Accessibility call
/// is bounded, so a hung app delays one read by a fraction of a second.
final class TimeWarpFrontReader {
  private let classifier = TimeWarpWindowClassifier()
  private let webAreas = TimeWarpWebAreaLocator()
  /// Finds iTerm2's current folder; set only while Apple Events may be used.
  var iTermFolder: ((pid_t) -> String?)?

  func read(_ app: TimeWarpFrontApp, excluded: Set<String>) -> TimeWarpFrontObservation {
    let bundleId = app.bundleId
    let blocked = TimeWarpFrontObservation(appBundleId: bundleId, item: nil, isBlocked: true)
    guard !excluded.contains(bundleId) else { return blocked }
    guard let window = TimeWarpWindowReader.focusedWindow(pid: app.pid) else {
      return TimeWarpFrontObservation(appBundleId: bundleId, item: nil, isBlocked: false)
    }
    let facts = TimeWarpWindowReader.facts(of: window)
    let browser = TimeWarpBrowserCatalog.browser(forBundleId: bundleId)
    let profile = PrivateBrowsingCatalog.profile(forBundleId: bundleId)

    if browser != nil || profile != nil {
      let verdict = profile.map { classifier.verdict(for: facts, profile: $0) }
      let decision = TimeWarpPrivacyGate.decision(bundleId: bundleId, excluded: excluded, isBrowser: true,
                                                  profile: profile, verdict: verdict)
      guard decision == .allowed, let browser else { return blocked }
      return TimeWarpFrontObservation(appBundleId: bundleId, item: Self.page(facts: facts, browser: browser, webAreas: webAreas), isBlocked: false)
    }

    if bundleId == TimeWarpBrowserCatalog.iTermBundleId, let folder = iTermFolder?(app.pid) {
      return TimeWarpFrontObservation(appBundleId: bundleId, item: Self.fileItem(path: folder), isBlocked: false)
    }
    return TimeWarpFrontObservation(appBundleId: bundleId, item: Self.item(facts: facts, app: app), isBlocked: false)
  }

  func forgetWindows() {
    classifier.forgetAll()
    webAreas.forgetAll()
  }

  /// A window outside browsers: its file or folder, else its title.
  static func item(facts: TimeWarpWindowFacts, app: TimeWarpFrontApp) -> TimeWarpItem? {
    if let file = facts.document.flatMap(TimeWarpDocumentFilter.path(fromDocument:)).flatMap(fileItem(path:)) { return file }
    // Only ordinary windows: dialogs and panels are not places to return to.
    guard app.isRegular, facts.subrole == "AXStandardWindow", TimeWarpWindowTitle.isRecorded(bundleId: app.bundleId),
          let title = TimeWarpWindowTitle.clean(facts.title, appName: app.name) else { return nil }
    return TimeWarpItem(kind: .window, value: title)
  }

  static func page(facts: TimeWarpWindowFacts, browser: TimeWarpBrowser, webAreas: TimeWarpWebAreaLocator) -> TimeWarpItem? {
    var raw = browser.readsDocumentAttribute ? facts.document : nil
    if raw?.isEmpty != false { raw = webAreas.url(in: facts.element) }
    guard let raw, let link = TimeWarpLink.storable(raw) else { return nil }
    return TimeWarpItem(kind: .page, value: link, title: TimeWarpTitleCleaner.pageTitle(facts.title, browser: browser))
  }

  static func fileItem(path: String) -> TimeWarpItem? {
    guard let kind = TimeWarpDocumentFilter.kind(forPath: path) else { return nil }
    return TimeWarpItem(kind: kind, value: path, title: TimeWarpTitleCleaner.fileTitle(path: path))
  }
}
