import AppKit
import ApplicationServices
import Foundation

/// Reads every window as it is now, for a Warp point. Excluded apps are left out, and browser
/// windows are kept only when positively classified normal. Runs on the recorder's queue.
struct TimeWarpWorkspaceReader {
  static let maxWindows = 64
  static let maxItemsPerWindow = 200

  private let appleEvents = TimeWarpAppleEvents()
  private let classifier = TimeWarpWindowClassifier()
  private let webAreas = TimeWarpWebAreaLocator()

  func read(excluded: Set<String>) -> TimeWarpWorkspace {
    let displays = TimeWarpDisplay.current()
    let stacking = TimeWarpWindowStacking.current()
    var found: [(depth: Int, window: TimeWarpWorkspace.Window)] = []
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
      guard let bundleId = app.bundleIdentifier, bundleId != Bundle.main.bundleIdentifier,
            !excluded.contains(bundleId), found.count < Self.maxWindows * 2 else { continue }
      let front = TimeWarpFrontApp(pid: app.processIdentifier, bundleId: bundleId, name: app.localizedName)
      for var window in windows(of: front) {
        window.display = TimeWarpDisplay.containing(window.frame, in: displays)
        found.append((stacking.depth(pid: front.pid, frame: window.frame), window))
      }
    }
    // A stable sort keeps each app's own order among windows that are not on screen.
    let ordered = found.enumerated().sorted { ($0.element.depth, $0.offset) < ($1.element.depth, $1.offset) }
    let kept = ordered.prefix(Self.maxWindows).enumerated().map { index, entry in
      var window = entry.element.window
      window.id = index
      return window
    }
    return TimeWarpWorkspace(windows: kept, displays: displays)
  }

  private func windows(of app: TimeWarpFrontApp) -> [TimeWarpWorkspace.Window] {
    let browser = TimeWarpBrowserCatalog.browser(forBundleId: app.bundleId)
    let profile = PrivateBrowsingCatalog.profile(forBundleId: app.bundleId)
    if browser != nil || profile != nil {
      guard let browser, let profile, profile.verification == .liveTested else { return [] }
      return browserWindows(app, browser: browser, profile: profile)
    }
    let scripted = scriptedWindows(app, browser: nil)
    var taken = Set<Int>()
    return axWindows(app).map { element, frame in
      let facts = TimeWarpWindowReader.facts(of: element)
      var items = documentItems(facts: facts)
      if let index = TimeWarpWorkspaceScripts.match(frame: frame, title: facts.title, in: scripted, taken: taken) {
        taken.insert(index)
        items = scripted[index].urls.compactMap { url in
          url.flatMap(TimeWarpDocumentFilter.path(fromDocument:)).flatMap(TimeWarpFrontReader.fileItem(path:)).map(Self.item)
        }
      }
      let title = TimeWarpWindowTitle.isRecorded(bundleId: app.bundleId)
        ? TimeWarpWindowTitle.clean(facts.title, appName: app.name) : nil
      return window(app, title: title, items: items, activeIndex: 0, frame: frame, element: element)
    }
  }

  private func browserWindows(_ app: TimeWarpFrontApp, browser: TimeWarpBrowser,
                              profile: PrivateBrowsingProfile) -> [TimeWarpWorkspace.Window] {
    let scripted = TimeWarpWorkspaceScripts.excluding(windowsAt: privateFrames(app, profile: profile),
                                                      from: scriptedWindows(app, browser: browser))
    var taken = Set<Int>()
    return axWindows(app).compactMap { element, frame in
      let facts = TimeWarpWindowReader.facts(of: element)
      guard classifier.verdict(for: facts, profile: profile) == .normal else { return nil }
      let title = TimeWarpTitleCleaner.pageTitle(facts.title, browser: browser)
      var items: [TimeWarpWorkspace.Item] = []
      var active = 0
      if let index = TimeWarpWorkspaceScripts.match(frame: frame, title: facts.title, in: scripted, taken: taken) {
        taken.insert(index)
        (items, active) = tabItems(scripted[index], browser: browser)
      }
      // Without Apple Events (or a match): the page the window shows.
      if items.isEmpty, let page = TimeWarpFrontReader.page(facts: facts, browser: browser, webAreas: webAreas) {
        items = [Self.item(page)]
      }
      return window(app, title: title, items: items, activeIndex: active, frame: frame, element: element)
    }
  }

  /// Where the app's windows not known to be normal are, minimized ones included; nil for one whose
  /// place can't be read. Apple Events list these windows too, with their tabs.
  private func privateFrames(_ app: TimeWarpFrontApp, profile: PrivateBrowsingProfile) -> [CGRect?] {
    TimeWarpWindowReader.windows(pid: app.pid).compactMap { element -> CGRect?? in
      guard TimeWarpAXWindow.isStandard(element),
            classifier.verdict(for: TimeWarpWindowReader.facts(of: element), profile: profile) != .normal else { return nil }
      return .some(TimeWarpAXWindow.frame(element))
    }
  }

  private func tabItems(_ scripted: TimeWarpScriptedWindow, browser: TimeWarpBrowser) -> ([TimeWarpWorkspace.Item], Int) {
    var items: [TimeWarpWorkspace.Item] = []
    var active = 0
    for (index, url) in scripted.urls.enumerated().prefix(Self.maxItemsPerWindow) {
      guard let url, let link = TimeWarpLink.storable(url) else { continue }
      if index == scripted.activeIndex { active = items.count }
      let title = index < scripted.titles.count ? scripted.titles[index] : nil
      items.append(TimeWarpWorkspace.Item(kind: .page, value: link, title: TimeWarpTitleCleaner.pageTitle(title, browser: browser)))
    }
    return (items, active)
  }

  private func scriptedWindows(_ app: TimeWarpFrontApp, browser: TimeWarpBrowser?) -> [TimeWarpScriptedWindow] {
    let script: String
    switch browser?.family {
    case .chromium: script = TimeWarpWorkspaceScripts.chromium
    case .safari: script = TimeWarpWorkspaceScripts.safari
    case .firefox: return []
    case nil:
      guard app.bundleId == TimeWarpBrowserCatalog.finderBundleId else { return [] }
      script = TimeWarpWorkspaceScripts.finder
    }
    guard TimeWarpAppleEvents.supportedBundleIds.contains(app.bundleId),
          let result = appleEvents.run(bundleId: app.bundleId, body: script) else { return [] }
    return TimeWarpWorkspaceScripts.parse(result)
  }

  private func axWindows(_ app: TimeWarpFrontApp) -> [(AXUIElement, CGRect)] {
    TimeWarpWindowReader.windows(pid: app.pid).compactMap { element in
      guard TimeWarpAXWindow.isStandard(element), !TimeWarpAXWindow.isMinimized(element),
            let frame = TimeWarpAXWindow.frame(element) else { return nil }
      return (element, frame)
    }
  }

  private func documentItems(facts: TimeWarpWindowFacts) -> [TimeWarpWorkspace.Item] {
    let file = facts.document.flatMap(TimeWarpDocumentFilter.path(fromDocument:)).flatMap(TimeWarpFrontReader.fileItem(path:))
    return file.map { [Self.item($0)] } ?? []
  }

  private func window(_ app: TimeWarpFrontApp, title: String?, items: [TimeWarpWorkspace.Item], activeIndex: Int,
                      frame: CGRect, element: AXUIElement) -> TimeWarpWorkspace.Window {
    TimeWarpWorkspace.Window(id: 0, appBundleId: app.bundleId, appName: app.name, title: title, items: items,
                             activeIndex: activeIndex, frame: frame, isFullScreen: TimeWarpAXWindow.isFullScreen(element))
  }

  private static func item(_ item: TimeWarpItem) -> TimeWarpWorkspace.Item {
    TimeWarpWorkspace.Item(kind: item.kind, value: item.value, title: item.title)
  }
}
