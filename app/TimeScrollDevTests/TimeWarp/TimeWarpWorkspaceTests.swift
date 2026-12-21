import CoreGraphics
import Foundation
import Testing
@testable import TimeScroll

struct TimeWarpWorkspaceTests {
  private func window(_ id: Int, items: [String] = [], title: String? = "t", active: Int = 0) -> TimeWarpWorkspace.Window {
    TimeWarpWorkspace.Window(id: id, appBundleId: "com.a", appName: "A", title: title,
                             items: items.map { TimeWarpWorkspace.Item(kind: .page, value: $0, title: nil) },
                             activeIndex: active, frame: CGRect(x: 10, y: 10, width: 400, height: 300))
  }

  // MARK: Storage

  private func addPoint(_ database: TimeWarpTestDatabase, at ms: Int64, name: String = "") throws -> Int64 {
    let id = database.add(name, kind: .warpPoint, source: .event, app: nil, start: ms, end: ms)
    let workspace = TimeWarpWorkspace(windows: [window(0, items: ["https://a.com/"])])
    var ids: [Int64: Int64] = [:]
    _ = try DB.timeWarpApply([.workspace(id: id, windows: 1, items: 1, data: JSONEncoder().encode(workspace))],
                             resolving: &ids, db: database.db, cache: database.cache)
    return id
  }

  private func apply(_ writes: [TimeWarpWrite], _ database: TimeWarpTestDatabase) throws {
    var ids: [Int64: Int64] = [:]
    _ = try DB.timeWarpApply(writes, resolving: &ids, db: database.db, cache: database.cache)
  }

  @Test func savedWindowsComeBackAsStored() throws {
    let database = try TimeWarpTestDatabase()
    let id = try addPoint(database, at: 1_000)
    #expect(DB.timeWarpWorkspace(pointId: id, db: database.db)?.windows.first?.items.first?.value == "https://a.com/")
    #expect(DB.timeWarpPoints(fromMs: 0, toMs: 2_000, db: database.db).first?.hasWorkspace == true)
  }

  @Test func renamingAndDeletingLeaveNoStringsBehind() throws {
    let database = try TimeWarpTestDatabase()
    let id = try addPoint(database, at: 1_000, name: "one")
    try apply([.rename(id: id, note: "two")], database)
    #expect(DB.timeWarpSavedPoints(limit: 5, db: database.db).map(\.name) == ["two"])
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_value WHERE value = 'one';") == 0)
    try apply([.delete(id: id)], database)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_span;") == 0)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_workspace;") == 0)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_value;") == 0)
  }

  @Test func deleteOnlyRemovesWarpPoints() throws {
    let database = try TimeWarpTestDatabase()
    let page = database.add("https://a.com/", start: 0, end: 10)
    try apply([.delete(id: page)], database)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_span;") == 1)
  }

  @Test func rangeDeletionAndRetentionTakeSavedWindows() throws {
    let database = try TimeWarpTestDatabase()
    _ = try addPoint(database, at: 1_000)
    _ = try addPoint(database, at: 90_000_000)
    try database.delete(500, 1_500)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_workspace;") == 1)
    try DB.purgeTimeWarpRecords(olderThan: 100_000_000, db: database.db)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_workspace;") == 0)
  }

  @Test func retitlingDropsTheOldTitleOnlyWhenNothingElseUsesIt() throws {
    let database = try TimeWarpTestDatabase()
    let first = database.add("https://a.com/", title: "Loading", start: 0, end: 10)
    let second = database.add("https://b.com/", title: "Loading", start: 10, end: 20)
    try apply([.retitle(id: first, title: "A")], database)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_value WHERE value = 'Loading';") == 1)
    try apply([.retitle(id: second, title: "B")], database)
    #expect(database.count("SELECT COUNT(*) FROM ts_tw_value WHERE value = 'Loading';") == 0)
    #expect(database.spans().map(\.title) == ["A", "B"])
  }

  // MARK: Choosing what comes back

  @Test func everythingStartsCheckedAndUncheckingNarrowsTheWindow() {
    let workspace = TimeWarpWorkspace(windows: [window(0, items: ["https://a.com/", "https://b.com/", "https://c.com/"], active: 2),
                                                window(1)])
    var selection = TimeWarpWorkspaceSelection()
    #expect(selection.windows(workspace).count == 2)
    #expect(selection.openItems(workspace).map(\.kind) == [.page, .page, .page, .window])
    selection.set(.init(window: 0, item: 0), checked: false)
    selection.set(.init(window: 1, item: -1), checked: false)
    let kept = selection.windows(workspace)
    #expect(kept.count == 1)
    #expect(kept[0].items.map(\.value) == ["https://b.com/", "https://c.com/"])
    #expect(kept[0].activeItem?.value == "https://c.com/")
  }

  @Test func aWindowWithoutItemsOrTitleOpensItsApp() {
    let workspace = TimeWarpWorkspace(windows: [window(0, title: nil)])
    #expect(TimeWarpWorkspaceSelection().openItems(workspace).map(\.kind) == [.app])
  }

  @Test func sameItemInTwoWindowsOpensOnce() {
    let workspace = TimeWarpWorkspace(windows: [window(0, items: ["https://a.com/"]), window(1, items: ["https://a.com/"])])
    #expect(TimeWarpWorkspaceSelection().openItems(workspace).count == 1)
  }

  // MARK: Placement and matching

  private let main = TimeWarpDisplay(uuid: "main", frame: CGRect(x: 0, y: 0, width: 1000, height: 800))
  private let side = TimeWarpDisplay(uuid: "side", frame: CGRect(x: 1000, y: 0, width: 2000, height: 1000))

  @Test func aWindowFollowsItsDisplayWhenTheArrangementMoves() {
    let moved = TimeWarpDisplay(uuid: "side", frame: CGRect(x: -2000, y: 100, width: 2000, height: 1000))
    let placed = TimeWarpWindowGeometry.placement(saved: CGRect(x: 1100, y: 50, width: 500, height: 400),
                                                  savedDisplay: side, displays: [main, moved])
    #expect(placed == CGRect(x: -1900, y: 150, width: 500, height: 400))
  }

  @Test func aWindowFromAMissingDisplayIsScaledOntoTheMainOne() {
    let placed = TimeWarpWindowGeometry.placement(saved: CGRect(x: 2000, y: 500, width: 1500, height: 900),
                                                  savedDisplay: side, displays: [main])
    #expect(placed == CGRect(x: 0, y: 0, width: 1000, height: 800))
    #expect(main.frame.contains(placed))
  }

  /// Scaled from another display, a window near its top would land under the menu bar.
  @Test func aPlacedWindowStaysClearOfTheMenuBarAndDock() {
    let usable = ["main": CGRect(x: 0, y: 25, width: 1000, height: 705)]
    let placed = TimeWarpWindowGeometry.placement(saved: CGRect(x: 1200, y: 0, width: 400, height: 300),
                                                  savedDisplay: side, displays: [main], usable: usable)
    #expect(placed == CGRect(x: 100, y: 25, width: 400, height: 300))
    // Taller than the room there is: shrunk to fit it, not the whole display.
    let tall = TimeWarpWindowGeometry.placement(saved: CGRect(x: 1000, y: 0, width: 400, height: 1000),
                                                savedDisplay: side, displays: [main], usable: usable)
    #expect(tall == CGRect(x: 0, y: 25, width: 400, height: 705))
    // A display with no known usable area is used whole.
    #expect(TimeWarpWindowGeometry.placement(saved: CGRect(x: 1200, y: 0, width: 400, height: 300),
                                             savedDisplay: side, displays: [main], usable: ["other": .zero]).minY == 0)
  }

  @Test func screenAreasAreFlippedToTheTopLeftOrigin() {
    // A 1000×800 primary display with a 25-point menu bar and a 70-point Dock.
    #expect(TimeWarpUsableFrames.topLeft(CGRect(x: 0, y: 70, width: 1000, height: 705), primaryHeight: 800)
      == CGRect(x: 0, y: 25, width: 1000, height: 705))
    // A display above the primary one has positive AppKit y and negative top-left y.
    #expect(TimeWarpUsableFrames.topLeft(CGRect(x: 0, y: 800, width: 1000, height: 600), primaryHeight: 800)
      == CGRect(x: 0, y: -600, width: 1000, height: 600))
  }

  /// The sheet draws the displays connected now and each window where the restore will put it.
  @Test func theRestoreLayoutIsOnTheDisplaysConnectedNow() {
    func window(_ id: Int, _ frame: CGRect, on display: TimeWarpDisplay, fullScreen: Bool = false) -> TimeWarpWorkspace.Window {
      TimeWarpWorkspace.Window(id: id, appBundleId: "com.a", appName: "A", title: nil, items: [], frame: frame,
                               display: display, isFullScreen: fullScreen)
    }
    let saved = [window(0, CGRect(x: 100, y: 100, width: 400, height: 300), on: main),
                 window(1, CGRect(x: 2000, y: 500, width: 1000, height: 500), on: side),
                 window(2, side.frame, on: side, fullScreen: true)]
    // The side display is gone.
    let layout = TimeWarpRestoreLayout(windows: saved, displays: [main])
    #expect(layout.bounds == main.frame)
    #expect(layout.windows.map(\.id) == [0, 1, 2])
    #expect(layout.windows[0].frame == CGRect(x: 100, y: 100, width: 400, height: 300))
    #expect(layout.windows[1].frame == CGRect(x: 0, y: 300, width: 1000, height: 500))
    #expect(layout.windows[2].frame == main.frame)
    #expect(layout.windows.allSatisfy { main.frame.contains($0.frame) })

    // Still connected: a full-screen window fills its own display.
    #expect(TimeWarpRestoreLayout(windows: saved, displays: [main, side]).windows[2].frame == side.frame)
    // No displays known: the windows as saved bound the drawing.
    #expect(TimeWarpRestoreLayout(windows: Array(saved.prefix(1)), displays: []).bounds == saved[0].frame)
  }

  @Test func scriptedWindowsMatchByPlaceThenName() {
    let frame = CGRect(x: 0, y: 25, width: 800, height: 600)
    let scripted = ["One", "Two"].map { TimeWarpScriptedWindow(frame: frame, name: $0, activeIndex: 0, urls: [], titles: []) }
    #expect(TimeWarpWorkspaceScripts.match(frame: frame, title: "Two - Brave", in: scripted, taken: []) == 1)
    #expect(TimeWarpWorkspaceScripts.match(frame: frame, title: "Other", in: scripted, taken: []) == nil)
    #expect(TimeWarpWorkspaceScripts.match(frame: frame, title: "Other", in: scripted, taken: [0]) == 1)
    #expect(TimeWarpWorkspaceScripts.match(frame: frame.offsetBy(dx: 50, dy: 0), title: nil, in: scripted, taken: []) == nil)
  }

  @Test func scriptResultsParseBoundsAsEdges() {
    func list(_ values: [NSAppleEventDescriptor]) -> NSAppleEventDescriptor {
      let list = NSAppleEventDescriptor.list()
      for (index, value) in values.enumerated() { list.insert(value, at: index + 1) }
      return list
    }
    let number = { (value: Int32) in NSAppleEventDescriptor(int32: value) }
    let text = { (value: String) in NSAppleEventDescriptor(string: value) }
    let result = list([list([number(10), number(20), number(810), number(620), number(2), text("Tab"),
                             list([text("https://a.com/"), text("https://b.com/")]), list([text("A"), text("B")])])])
    let parsed = TimeWarpWorkspaceScripts.parse(result)
    #expect(parsed.first?.frame == CGRect(x: 10, y: 20, width: 800, height: 600))
    #expect(parsed.first?.activeIndex == 1)
    #expect(parsed.first?.urls == ["https://a.com/", "https://b.com/"])
  }

  // MARK: Naming

  @MainActor private func naming(_ log: Log) -> TimeWarpPointNaming {
    TimeWarpPointNaming(rename: { log.entries.append("rename \($0) \($1)") }, discard: { log.entries.append("discard \($0)") })
  }

  private final class Log { var entries: [String] = [] }

  @Test @MainActor func aNameGivenBeforeTheIdArrivesIsStillApplied() {
    let log = Log()
    let naming = naming(log)
    naming.decide(.keep(name: "lunch"))
    #expect(log.entries.isEmpty)
    naming.recorded(id: 4)
    #expect(log.entries == ["rename 4 lunch"])
  }

  @Test @MainActor func theFirstDecisionCounts() {
    let log = Log()
    let naming = naming(log)
    naming.recorded(id: 4)
    naming.decide(.discard)
    naming.decide(.keep(name: "lunch")) // the panel also loses focus as it closes
    #expect(log.entries == ["discard 4"])
  }

  @Test @MainActor func keepingWithoutANameWritesNothing() {
    let log = Log()
    let naming = naming(log)
    naming.recorded(id: 4)
    naming.decide(.keep(name: ""))
    #expect(log.entries.isEmpty)
  }

  @Test func summariesReadNaturally() {
    #expect(TimeWarpPointText.summary(windows: 0, items: 0) == "No windows saved")
    #expect(TimeWarpPointText.summary(windows: 1, items: 0) == "1 window")
    #expect(TimeWarpPointText.summary(windows: 3, items: 1) == "3 windows · 1 item")
    #expect(TimeWarpPointText.restoreResult(.init(restored: 4, notRestored: 1)) == "Restored 4 of 5 windows")
  }

  /// Without Accessibility no open window can be seen, so every saved one would be opened again.
  @Test func restoringWithoutAccessibilityTriesNothingAndSaysWhy() async {
    let result = await TimeWarpWorkspaceRestorer.restore([window(0, items: ["https://a.example"]), window(1)],
                                                         isTrusted: { false })
    #expect(result == .init(restored: 0, notRestored: 2, needsAccessibility: true))
    #expect(TimeWarpPointText.restoreResult(result) == "Restoring windows needs Accessibility access")
  }

  /// Safari's Apple Events list private windows too. One at a normal window's place is left out
  /// with it, so its tabs are never saved under the normal window.
  @Test func scriptedWindowsAtAPrivateWindowsPlaceAreLeftOut() {
    let shared = CGRect(x: 0, y: 25, width: 1440, height: 875)
    let apart = CGRect(x: 100, y: 100, width: 800, height: 600)
    let scripted = [("Start Page", shared), ("Start Page", shared), ("News", apart)].map {
      TimeWarpScriptedWindow(frame: $0.1, name: $0.0, activeIndex: 0, urls: [], titles: [])
    }
    #expect(TimeWarpWorkspaceScripts.excluding(windowsAt: [], from: scripted) == scripted)
    #expect(TimeWarpWorkspaceScripts.excluding(windowsAt: [shared], from: scripted).map(\.name) == ["News"])
    // A private window that can't be placed could be any of them.
    #expect(TimeWarpWorkspaceScripts.excluding(windowsAt: [nil], from: scripted).isEmpty)
  }
}
