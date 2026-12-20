import Foundation

/// Warp points: the point is stored at once, then every window as it is then.
extension TimeWarpRecorder {
  /// Records a Warp point at `atMs`. `recorded` gets its id as soon as it is stored, or nil when
  /// recording had stopped; `saved` gets the windows once they have been read.
  func addWarpPoint(atMs: Int64, appBundleId: String?,
                    recorded: @escaping @Sendable (Int64?) -> Void,
                    saved: @escaping @Sendable (TimeWarpWorkspace) -> Void) {
    queue.async {
      guard self.running else { return recorded(nil) }
      let item = TimeWarpItem(kind: .warpPoint, value: "")
      let start = TimeWarpSpanStart(item: item, source: .event, appBundleId: appBundleId, startMs: atMs)
      let id = self.store.timeWarpApply([.record(start, endMs: atMs, id: 0)]).first ?? nil
      recorded(id)
      guard let id else { return }
      let workspace = TimeWarpWorkspaceReader().read(excluded: TimeWarpSettings.excludedBundleIds())
      if let data = try? JSONEncoder().encode(workspace) {
        _ = self.store.timeWarpApply([.workspace(id: id, windows: workspace.windows.count, items: workspace.itemCount, data: data)])
      }
      saved(workspace)
      Self.postWarpPointsChanged()
    }
  }

  func renameWarpPoint(id: Int64, name: String) {
    let trimmed = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500))
    queue.async {
      _ = self.store.timeWarpApply([.rename(id: id, note: trimmed)])
      Self.postWarpPointsChanged()
    }
  }

  func deleteWarpPoint(id: Int64) {
    queue.async {
      _ = self.store.timeWarpApply([.delete(id: id)])
      Self.postWarpPointsChanged()
    }
  }

  private static func postWarpPointsChanged() {
    DispatchQueue.main.async { NotificationCenter.default.post(name: TimeWarpSettings.warpPointsChangedNotification, object: nil) }
  }
}
