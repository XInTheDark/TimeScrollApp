import AppKit
import ApplicationServices
import Foundation

/// Finds the window a saved one should become: one still showing the same thing, a new one after
/// reopening what it showed, or, with nothing to reopen, any other window of its app.
enum TimeWarpRestoreTarget {
  private static let pollInterval: UInt64 = 200_000_000
  private static let pollAttempts = 25

  /// For a saved window that no open window matches exactly.
  static func replacement(for saved: TimeWarpWorkspace.Window, claimed: [AXUIElement]) async -> AXUIElement? {
    let before = windows(bundleId: saved.appBundleId)
    // A chat or notes window retitles itself, and a terminal has no title kept: with no page or
    // file to tell, another of the app's windows takes the place.
    if openableURLs(saved).isEmpty, let spare = before.first(where: { !contains(claimed, $0) }) { return spare }
    guard await reopen(saved) else { return nil }
    for _ in 0..<pollAttempts {
      try? await Task.sleep(nanoseconds: pollInterval)
      if let new = windows(bundleId: saved.appBundleId).first(where: { !contains(before + claimed, $0) }) { return new }
    }
    // It may have opened as a tab of a window that was already there.
    return existing(saved, claimed: claimed)
  }

  /// An open, unclaimed window showing the same page or file, else with the same title.
  static func existing(_ saved: TimeWarpWorkspace.Window, claimed: [AXUIElement]) -> AXUIElement? {
    let candidates = windows(bundleId: saved.appBundleId).filter { !contains(claimed, $0) }
    guard !candidates.isEmpty else { return nil }
    let facts = candidates.map { (element: $0, facts: TimeWarpWindowReader.facts(of: $0)) }
    if let item = saved.activeItem, let match = facts.first(where: { shows($0.facts, item) }) { return match.element }
    let browser = TimeWarpBrowserCatalog.browser(forBundleId: saved.appBundleId)
    guard let title = saved.title else { return nil }
    return facts.first { cleanTitle($0.facts.title, browser: browser, appName: saved.appName) == title }?.element
  }

  private static func shows(_ facts: TimeWarpWindowFacts, _ item: TimeWarpWorkspace.Item) -> Bool {
    guard let document = facts.document else { return false }
    switch item.kind {
    case .page: return TimeWarpLink.storable(document) == item.value
    case .document, .folder: return TimeWarpDocumentFilter.path(fromDocument: document) == item.value
    default: return false
    }
  }

  private static func cleanTitle(_ title: String?, browser: TimeWarpBrowser?, appName: String?) -> String? {
    browser == nil ? TimeWarpWindowTitle.clean(title, appName: appName) : TimeWarpTitleCleaner.pageTitle(title, browser: browser)
  }

  static func windows(bundleId: String) -> [AXUIElement] {
    NSRunningApplication.runningApplications(withBundleIdentifier: bundleId)
      .flatMap { TimeWarpWindowReader.windows(pid: $0.processIdentifier) }
      .filter(TimeWarpAXWindow.isStandard)
  }

  private static func contains(_ elements: [AXUIElement], _ element: AXUIElement) -> Bool {
    elements.contains { CFEqual($0, element) }
  }

  // MARK: Reopening

  /// Opens the app, and the saved tabs or file in it. False when there is nothing to open it with.
  private static func reopen(_ saved: TimeWarpWorkspace.Window) async -> Bool {
    guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: saved.appBundleId) else { return false }
    let running = !NSRunningApplication.runningApplications(withBundleIdentifier: saved.appBundleId).isEmpty
    let urls = openableURLs(saved)
    if urls.isEmpty {
      // Only reached when every window of a running app is already spoken for.
      // A running app can't be asked for a particular window it has closed.
      return running ? false : await launch(app)
    }
    if TimeWarpBrowserCatalog.browser(forBundleId: saved.appBundleId)?.listsTabsOverAppleEvents == true {
      if !running, !(await launch(app)) { return false }
      if await TimeWarpLauncher.openInNewWindow(urls, bundleId: saved.appBundleId, activeIndex: saved.activeIndex) { return true }
    }
    let configuration = NSWorkspace.OpenConfiguration()
    return (try? await NSWorkspace.shared.open(urls, withApplicationAt: app, configuration: configuration)) != nil
  }

  /// The saved items that may still be opened, under the same checks as any Time Warp.
  static func openableURLs(_ saved: TimeWarpWorkspace.Window,
                           check: (TimeWarpPlanItem) -> TimeWarpOpenSafety.Verdict = { TimeWarpOpenSafety.check($0) }) -> [URL] {
    saved.items.compactMap { item in
      switch check(TimeWarpPlanItem(item, appBundleId: saved.appBundleId)) {
      case let .web(url), let .folder(url): return url
      case let .file(url, _): return url
      case .app, .window, .missing, .refused: return nil
      }
    }
  }

  private static func launch(_ app: URL) async -> Bool {
    (try? await NSWorkspace.shared.openApplication(at: app, configuration: NSWorkspace.OpenConfiguration())) != nil
  }
}

extension TimeWarpPlanItem {
  /// A saved item as a Time Warp item, so it is opened and checked the same way.
  init(_ item: TimeWarpWorkspace.Item, appBundleId: String) {
    self.init(kind: item.kind, value: item.value, title: item.title, appBundleId: appBundleId,
              frontMs: 0, visits: 1, lastSeenMs: 0, wasOpenAtEnd: false)
  }
}
