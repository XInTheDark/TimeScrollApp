import AppKit
import Foundation

/// State of the Warp Points window: the points, the selected one's windows, and bringing them back.
@MainActor
final class TimeWarpPointsModel: ObservableObject {
  /// Reads and actions, replaced in tests and previews.
  struct Dependencies: Sendable {
    var points: @Sendable () -> [TimeWarpSavedPoint] = { (try? DB.shared.timeWarpSavedPoints()) ?? [] }
    var workspace: @Sendable (Int64) -> TimeWarpWorkspace? = { (try? DB.shared.timeWarpWorkspace(pointId: $0)) ?? nil }
    var snapshot: @Sendable (Int64) -> SnapshotMeta? = { TimeWarpPointSnapshot.at($0) }
    var open: @Sendable ([TimeWarpPlanItem]) async -> TimeWarpLauncher.Result = { await TimeWarpPointOpener.open($0) }
    var restore: @Sendable ([TimeWarpWorkspace.Window]) async -> TimeWarpWorkspaceRestorer.Result = {
      await TimeWarpWorkspaceRestorer.restore($0)
    }
    var rename: @Sendable (Int64, String) -> Void = { TimeWarpRecorder.shared.renameWarpPoint(id: $0, name: $1) }
    var delete: @Sendable (Int64) -> Void = { TimeWarpRecorder.shared.deleteWarpPoint(id: $0) }
  }

  @Published private(set) var points: [TimeWarpSavedPoint] = []
  @Published var selectedId: Int64? {
    didSet { if selectedId != oldValue { loadDetail() } }
  }
  @Published private(set) var workspace: TimeWarpWorkspace?
  @Published private(set) var snapshot: SnapshotMeta?
  @Published var selection = TimeWarpWorkspaceSelection()
  @Published private(set) var status: String?
  @Published private(set) var isWorking = false
  @Published private(set) var isLoadingDetail = false

  private let dependencies: Dependencies
  private var listTask: Task<Void, Never>?
  private var detailTask: Task<Void, Never>?

  init(dependencies: Dependencies = Dependencies()) {
    self.dependencies = dependencies
  }

  var selected: TimeWarpSavedPoint? { points.first { $0.id == selectedId } }
  var loadSnapshot: @Sendable (Int64) -> SnapshotMeta? { dependencies.snapshot }
  var openItems: [TimeWarpPlanItem] { workspace.map(selection.openItems) ?? [] }
  var restoreWindows: [TimeWarpWorkspace.Window] { workspace.map(selection.windows) ?? [] }

  /// Reads the list again; `selectTime` picks the point made then, else the newest if none is picked.
  func reload(selectTime: Int64? = nil) {
    listTask?.cancel()
    let load = dependencies.points
    listTask = Task { [weak self] in
      let points = await Task.detached(priority: .userInitiated) { load() }.value
      guard !Task.isCancelled, let self else { return }
      self.points = points
      if let time = selectTime, let match = points.first(where: { $0.timeMs == time }) {
        self.selectedId = match.id
      } else if self.selected == nil {
        self.selectedId = points.first?.id
      }
    }
  }

  func rename(_ point: TimeWarpSavedPoint, to name: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed != point.name, let index = points.firstIndex(where: { $0.id == point.id }) else { return }
    points[index].name = trimmed
    dependencies.rename(point.id, trimmed)
  }

  func delete(_ point: TimeWarpSavedPoint) {
    guard let index = points.firstIndex(where: { $0.id == point.id }) else { return }
    points.remove(at: index)
    if selectedId == point.id { selectedId = points.indices.contains(index) ? points[index].id : points.last?.id }
    dependencies.delete(point.id)
  }

  /// The vault locked: forget everything shown and any load in flight.
  func lock() {
    listTask?.cancel()
    detailTask?.cancel()
    points = []
    selectedId = nil
    workspace = nil
    snapshot = nil
    status = nil
  }

  private func loadDetail() {
    detailTask?.cancel()
    workspace = nil
    snapshot = nil
    status = nil
    selection = TimeWarpWorkspaceSelection()
    guard let point = selected else { return }
    isLoadingDetail = true
    let dependencies = dependencies
    detailTask = Task { [weak self] in
      let loaded = await Task.detached(priority: .userInitiated) {
        (dependencies.workspace(point.id), dependencies.snapshot(point.timeMs))
      }.value
      guard !Task.isCancelled, let self, self.selectedId == point.id else { return }
      (self.workspace, self.snapshot) = loaded
      self.isLoadingDetail = false
    }
  }

  func open() async {
    let items = openItems
    guard !items.isEmpty, !isWorking else { return }
    isWorking = true
    let result = await dependencies.open(items)
    isWorking = false
    status = TimeWarpPointText.openResult(result)
  }

  func restore() async {
    let windows = restoreWindows
    guard !windows.isEmpty, !isWorking else { return }
    isWorking = true
    let result = await dependencies.restore(windows)
    isWorking = false
    status = TimeWarpPointText.restoreResult(result)
  }
}
